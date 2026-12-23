//
//  ViewModel.swift
//  NYCBusNearby
//
//  Created by Jae Seung Lee on 1/13/23.
//

import Foundation
import os
import CoreLocation
import MapKit
import CodableCSV
import CoreData
import Persistence
import MTAFeed

@MainActor
class ViewModel: NSObject, ObservableObject {
    nonisolated private static let logger = Logger()
    
    var mtaStops = [MTABusStop]()
    
    nonisolated private static func read<T>(from resource: String, type: T.Type) -> [T] where T: Decodable {
        guard let stopsURL = Bundle.main.url(forResource: resource, withExtension: "txt") else {
            ViewModel.logger.error("No file named \(resource).txt")
            return [T]()
        }
        
        guard let contents = try? String(contentsOf: stopsURL, encoding: .utf8) else {
            ViewModel.logger.error("The file doesn't contain anything")
            return [T]()
        }
        
        let decoder = CSVDecoder { $0.headerStrategy = .firstLine }
        
        guard let result = try? decoder.decode([T].self, from: contents) else {
            ViewModel.logger.error("Cannot decode \(stopsURL) to Stop")
            return [T]()
        }
        
        return result
    }
    
    var stopsById = [String: MTABusStop]()
    
    /// Keyed by `MTABusRouteHeadsign.key(routeId:directionId:)`.
    var headsignByRouteDirection = [String: String]()
    
    var feedDownloader = MTAFeedDownloader<BusFeedURL>(apiKey: MTAFeedConstant.apiKey)
    
    /// Whether the last feed download got the trip updates. Set only by `getAllDataAsync()`.
    @Published private(set) var feedAvailable = true

    var alerts = [MTAAlert]()
    /// Routes named by at least one alert that is active as of the last download.
    var alertedRouteIds = Set<String>()
    var vehiclesByStopId = [String: [MTAVehicle]]()
    var tripUpdatesByTripId = [String: [MTATripUpdate]]()

    let locationHelper = LocationHelper()
    var userLocality: String = "Unknown"
    @Published var userLocalityUpdated = false
    @Published var locationUpdated = false
    var location: CLLocation?
    /// `.denied` also when Location Services are off for the whole device.
    @Published private(set) var locationAuthorization = CLAuthorizationStatus.notDetermined
    var isLocationDenied: Bool {
        locationAuthorization == .denied || locationAuthorization == .restricted
    }
    var region: MKCoordinateRegion?
    private var rangeFactor = 2.0
    
    var maxAgo: TimeInterval = -1 * 60
    var maxComing: TimeInterval = 30 * 60
    
    var maxDistance = 1000.0 {
        didSet {
            if let coordinate = self.location?.coordinate {
                region = MKCoordinateRegion(center: coordinate,
                                            latitudinalMeters: CLLocationDistance(maxDistance * rangeFactor),
                                            longitudinalMeters: CLLocationDistance(maxDistance * rangeFactor))
            }
        }
    }
    
    var regionSpan: CLLocationDistance {
        return CLLocationDistance(maxDistance * rangeFactor)
    }
    
    func lookUpCurrentLocation() async {
        self.userLocality = await locationHelper.lookUpCurrentLocation()
        self.userLocalityUpdated.toggle()
    }
    
    private static let stopsDataVersionKey = "stopsDataVersion"
    
    /// Identifies the bundled `stops.txt`. Written by `scripts/update_gtfs.py`.
    private nonisolated static var bundledStopsDataVersion: String? {
        guard let url = Bundle.main.url(forResource: "gtfs_version", withExtension: "txt"),
              let version = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        return version.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    
    private let persistenceContainer: NSPersistentContainer = {
        let container = NSPersistentContainer(name: "NYCBusNearby")
        container.loadPersistentStores { storeDescription, error in
            if let error = error as NSError? {
                fatalError("Unresolved error \(error), \(error.userInfo)")
            }
        }
        ViewModel.logger.log("container=\(container.persistentStoreDescriptions.first?.url?.absoluteString ?? "")")
        return container
    }()
    
    /// Toggled when `mtaStops` has been loaded.
    @Published var stopsLoaded = false

    let favoritesStore = FavoriteStopsStore()
    /// Syncs `favoriteStops` through iCloud key-value storage.
    private(set) lazy var favoritesSync = FavoritesCloudSync(local: favoritesStore)
    /// The user's favorite stops, in the user's order. Change them only through `updateFavorites(origin:_:)`.
    @Published private(set) var favoriteStops = [FavoriteStop]()
    /// Favorites whose stop isn't in the current stop data. Valid after the stops load.
    private(set) var missingFavoriteIds = Set<String>()
    
    /// A stop an App Intent asked to show. `ContentView` selects it, then sets this back to `nil`.
    @Published var requestedStopId: String?
    /// A sidebar list an App Intent asked to show: `true` for the favorites, `false` for the stops nearby.
    /// `ContentView` sets the filter, clears the selection, then sets this back to `nil`.
    @Published var requestedFavoritesOnly: Bool?
    
    /// The first `populateBusStops()`, so App Intents can wait for it.
    private var stopsLoadTask: Task<Void, Never>?
    /// The feed download in progress. Callers that arrive during a download share it.
    private var feedDownloadTask: Task<Bool, Never>?
    /// When the last successful feed download finished. A failed download doesn't change it.
    private(set) var lastSuccessfulFeedDownload: Date?

    override init() {
        super.init()
        
        locationHelper.delegate = self
        locationAuthorization = locationHelper.locationManager.authorizationStatus
        
        if let _ = UserDefaults.standard.object(forKey: "maxDistance") {
            self.maxDistance = UserDefaults.standard.double(forKey: "maxDistance")
        }
        
        if let _ = UserDefaults.standard.object(forKey: "maxComing") {
            self.maxComing = UserDefaults.standard.double(forKey: "maxComing")
        }
        
        // Replaced by `stopsDataVersion`.
        UserDefaults.standard.removeObject(forKey: "launchedBefore")
        
        populateHeadsigns()

        favoriteStops = favoritesStore.load()
        ViewModel.logger.log("Loaded \(self.favoriteStops.count) favorite stops")
        favoritesSync.start { [weak self] in
            self?.mergeFavoritesFromCloud()
        }
        mergeFavoritesFromCloud()

        stopsLoadTask = Task {
            await populateBusStops()
        }
        
        Task {
            await getAllDataAsync()
        }
    }
    
    /// Loads stops from Core Data, first re-importing the bundled `stops.txt` if it changed since the last import.
    func populateBusStops() async {
        let bundledVersion = ViewModel.bundledStopsDataVersion
        let importedVersion = UserDefaults.standard.string(forKey: ViewModel.stopsDataVersionKey)
        
        if bundledVersion == nil || bundledVersion != importedVersion {
            do {
                let count = try await ViewModel.importBundledStops(into: persistenceContainer)
                ViewModel.logger.log("Imported \(count) stops, version=\(bundledVersion ?? "nil", privacy: .public)")
                if let bundledVersion {
                    UserDefaults.standard.set(bundledVersion, forKey: ViewModel.stopsDataVersionKey)
                }
            } catch {
                ViewModel.logger.error("Failed to import stops: \(error.localizedDescription, privacy: .public)")
            }
        }
        
        let fetchRequest = NSFetchRequest<MTABusStopEntity>(entityName: "MTABusStopEntity")
        do {
            mtaStops = getMTABusStops(from: try persistenceContainer.viewContext.fetch(fetchRequest))
        } catch {
            ViewModel.logger.error("Failed to fetch: \(error.localizedDescription)")
        }
        
        if mtaStops.isEmpty {
            // The store is unusable; fall back to the bundled file so the app still works.
            mtaStops = ViewModel.read(from: "stops", type: MTABusStop.self)
        }
        
        stopsById = Dictionary(mtaStops.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        ViewModel.logger.log("# of stops = \(self.mtaStops.count)")
        refreshFavoriteSnapshots()
        stopsLoaded.toggle()
    }
    
    /// Replaces every stop in the store with the bundled `stops.txt`, in one background batch delete and one batch insert.
    private nonisolated static func importBundledStops(into container: NSPersistentContainer) async throws -> Int {
        try await container.performBackgroundTask { context in
            let stops = ViewModel.read(from: "stops", type: MTABusStop.self)
            guard !stops.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            
            let delete = NSBatchDeleteRequest(fetchRequest: NSFetchRequest<NSFetchRequestResult>(entityName: "MTABusStopEntity"))
            try context.execute(delete)
            
            let objects: [[String: Any]] = stops.map {
                ["stop_id": $0.id, "name": $0.name, "desc": $0.desc, "latitude": $0.latitude, "longitude": $0.longitude]
            }
            let insert = NSBatchInsertRequest(entityName: "MTABusStopEntity", objects: objects)
            insert.resultType = .count
            let result = try context.execute(insert) as? NSBatchInsertResult
            return result?.result as? Int ?? stops.count
        }
    }
    
    func getMTABusStops(from entities: [MTABusStopEntity]) -> [MTABusStop] {
        let mtaBusStops = entities.compactMap { entity -> MTABusStop? in
            guard let id = entity.stop_id else { return nil }
            return MTABusStop(id: id,
                              name: entity.name ?? "",
                              desc: entity.desc ?? "",
                              latitude: entity.latitude,
                              longitude: entity.longitude)
        }
        ViewModel.logger.log("Loaded \(mtaBusStops.count) entities")
        return mtaBusStops
    }
    
    func populateHeadsigns() -> Void {
        let headsigns = ViewModel.read(from: "route_headsigns", type: MTABusRouteHeadsign.self)
        headsignByRouteDirection = Dictionary(headsigns.map { ($0.key, $0.headsign) },
                                              uniquingKeysWith: { first, _ in first })
        ViewModel.logger.log("Loaded \(self.headsignByRouteDirection.count) route headsigns")
    }
    
    /// The trip's headsign: the most common one for its route and direction,
    /// or the name of the last stop in its trip update if the route or direction is unknown.
    func headsign(for tripUpdate: MTATripUpdate) -> String? {
        if let routeId = tripUpdate.trip?.routeId, let directionId = tripUpdate.trip?.directionId,
           let headsign = headsignByRouteDirection[MTABusRouteHeadsign.key(routeId: routeId, directionId: String(directionId))] {
            return headsign
        }
        if let lastStopId = tripUpdate.stopTimeUpdates.last?.stopId {
            return stopsById[lastStopId]?.name
        }
        return nil
    }
    
    /// Downloads every feed and sets `feedAvailable`. Returns whether the trip updates arrived.
    /// A call made while a download is running waits for that download instead of starting another one.
    @discardableResult
    func getAllDataAsync() async -> Bool {
        if let feedDownloadTask {
            return await feedDownloadTask.value
        }

        let task = Task {
            await downloadFromMTAInfo()
        }
        feedDownloadTask = task
        let success = await task.value
        feedDownloadTask = nil
        if success {
            lastSuccessfulFeedDownload = Date()
        }
        feedAvailable = success
        return success
    }

    /// Downloads the feeds in parallel. Arrivals come from the trip updates, so they decide success:
    /// without them, every property keeps the last good data. With them, the trip updates are replaced,
    /// and the vehicles and alerts are replaced if their own feeds arrived.
    private func downloadFromMTAInfo() async -> Bool {
        let start = Date()

        // Keyed by `BusFeedURL.rawValue`. A feed is missing when its download failed.
        let wrappers = await withTaskGroup(of: (String, MTAFeedWrapper?).self) { group in
            for busFeedURL in BusFeedURL.allCases {
                group.addTask {
                    do {
                        guard let wrapper = try await self.feedDownloader.download(from: busFeedURL) else {
                            ViewModel.logger.error("Can't make a request for the \(busFeedURL.rawValue, privacy: .public) feed")
                            return (busFeedURL.rawValue, nil)
                        }
                        return (busFeedURL.rawValue, wrapper)
                    } catch {
                        ViewModel.logger.error("Failed to download the \(busFeedURL.rawValue, privacy: .public) feed: \(String(describing: error), privacy: .public)")
                        return (busFeedURL.rawValue, nil)
                    }
                }
            }

            var wrappers = [String: MTAFeedWrapper]()
            for await (feed, wrapper) in group {
                wrappers[feed] = wrapper
            }
            return wrappers
        }

        ViewModel.logger.log("It took \(DateInterval(start: start, end: Date()).duration) sec to finish all feed downloads")

        // An empty but well-formed feed is what a rejected key or a server problem can look like.
        guard let tripUpdates = wrappers[BusFeedURL.tripUpdates.rawValue]?.tripUpdatesByTripId, !tripUpdates.isEmpty else {
            ViewModel.logger.error("No trip updates; keeping the data from the last good download")
            return false
        }
        tripUpdatesByTripId = tripUpdates

        if let vehicles = wrappers[BusFeedURL.vehiclePositions.rawValue] {
            vehiclesByStopId = vehicles.vehiclesByStopId
        } else {
            ViewModel.logger.warning("No vehicle positions; keeping the previous ones")
        }

        if let alertsWrapper = wrappers[BusFeedURL.alerts.rawValue] {
            alerts = alertsWrapper.alerts
        } else {
            ViewModel.logger.warning("No alerts; keeping the previous ones")
        }
        alertedRouteIds = Set(alerts.filter { $0.isActive() }.flatMap { $0.routeIds })

        ViewModel.logger.log("Downloaded \(tripUpdates.count) trips, \(self.alerts.count) alerts")
        return true
    }
    
    func updateRegion(center coordinate: CLLocationCoordinate2D) -> Void {
        region = MKCoordinateRegion(center: coordinate,
                                    latitudinalMeters: CLLocationDistance(maxDistance * rangeFactor),
                                    longitudinalMeters: CLLocationDistance(maxDistance * rangeFactor))
    }
    
    /// Where a map showing `coordinate` should start: the current region if it contains the coordinate,
    /// otherwise a region of the same span centered on it, so a far-away favorite isn't off screen.
    func mapRegion(showing coordinate: CLLocationCoordinate2D) -> MKCoordinateRegion {
        if let region, region.contains(coordinate) {
            return region
        }
        if let region {
            return MKCoordinateRegion(center: coordinate, span: region.span)
        }
        return MKCoordinateRegion(center: coordinate, latitudinalMeters: regionSpan, longitudinalMeters: regionSpan)
    }
    
    func stops(within distance: Double, from center: CLLocationCoordinate2D) -> [MTABusStop] {
        let location = CLLocation(latitude: center.latitude, longitude: center.longitude)
        let radius = CLLocationDistance(distance)
        let circularRegion = CLCircularRegion(center: center, radius: radius, identifier: "\(center)")
        
        return mtaStops.filter { mtaStop in
            circularRegion.contains(CLLocationCoordinate2D(latitude: mtaStop.latitude, longitude: mtaStop.longitude))
        }.sorted { mtaStop1, mtaStop2 in
            let location1 = CLLocation(latitude: mtaStop1.latitude, longitude: mtaStop1.longitude)
            let location2 = CLLocation(latitude: mtaStop2.latitude, longitude: mtaStop2.longitude)
            
            return location1.distance(from: location) < location2.distance(from: location)
        }
    }
    
    func buses(within distance: Double, from center: CLLocationCoordinate2D) -> [MTABusStop: [MTABus]] {
        buses(at: stops(within: distance, from: center))
    }
    
    /// Upcoming buses at each of `stops`, wherever they are. Stops without buses are left out.
    func buses(at stops: [MTABusStop]) -> [MTABusStop: [MTABus]] {
        var buses = [MTABusStop: [MTABus]]()
        
        let stopIds = Set(stops.map { $0.id })
        guard !stopIds.isEmpty else { return buses }
        
        for (tripId, tripUpdates) in tripUpdatesByTripId {
            for tripUpdate in tripUpdates {
                for stopTimeUpdate in tripUpdate.stopTimeUpdates {
                    // Feed stop IDs may carry a direction suffix (N/S); stop_ids in stops.txt don't.
                    guard let stopId = stopTimeUpdate.stopId else { continue }
                    let stopIdWithoutDirection = if let last = stopId.last, last == "N" || last == "S" {
                        String(stopId.dropLast())
                    } else {
                        stopId
                    }
                    
                    guard stopIds.contains(stopIdWithoutDirection) else { continue }
                    
                    guard let stop = stopsById[stopIdWithoutDirection] else {
                        ViewModel.logger.info("Can't find a stop with stopId=\(stopId, privacy: .public)")
                        continue
                    }
                    
                    let vehiclesAtStop = vehiclesByStopId[stopId]?.first(where: { tripId == $0.trip?.tripId })
                    
                    let mtaBus = MTABus(trip: tripUpdate.trip,
                                        status: vehiclesAtStop?.status,
                                        stopId: stopId,
                                        arrivalTime: stopTimeUpdate.arrivalTime,
                                        departureTime: stopTimeUpdate.departureTime,
                                        headsign: headsign(for: tripUpdate))
                    
                    buses[stop, default: []].append(mtaBus)
                }
            }
        }
        
        return buses
    }
    
    /// Active alerts that name any of `routeIds`, or the trip `tripId`.
    func activeAlerts(routeIds: Set<String>, tripId: String? = nil, at date: Date = Date()) -> [MTAAlert] {
        alerts.filter { alert in
            guard alert.isActive(at: date) else { return false }
            if !alert.routeIds.isDisjoint(with: routeIds) {
                return true
            }
            if let tripId, alert.tripIds.contains(tripId) {
                return true
            }
            return false
        }
    }
    
    func getTripUpdateByTripId(from buses: [MTABus]) -> [String: MTABusTripUpdate] {
        var result = [String: MTABusTripUpdate]()
        for bus in buses {
            if let trip = bus.trip, let tripId = trip.tripId, let tripUpdates = tripUpdatesByTripId[tripId], !tripUpdates.isEmpty {
                let stopTimeUpdates = tripUpdates[0].stopTimeUpdates.filter { $0.stopId != nil }
                    .map {
                        MTABusStopTimeUpdate(stopId: $0.stopId, eventTime: $0.eventTime)
                    }
                result[tripId] = MTABusTripUpdate(tripId: tripId, stopTimeUpdates: stopTimeUpdates)
            }
        }
        return result
    }
    
    func isValid(_ eventTime: Date) -> Bool {
        return eventTime.timeIntervalSinceNow > maxAgo && eventTime.timeIntervalSinceNow < maxComing
    }
}

// MARK: - Favorites
// In this file because `favoriteStops` has a `private(set)` setter.

extension ViewModel {
    /// Favorites whose stop is in the current stop data, in the user's order.
    var favoriteMTABusStops: [MTABusStop] {
        favoriteStops.compactMap { stopsById[$0.id] }
    }

    func isFavorite(_ stop: MTABusStop) -> Bool {
        favoriteStops.contains { $0.id == stop.id }
    }

    func favorite(forStopId stopId: String) -> FavoriteStop? {
        favoriteStops.first { $0.id == stopId }
    }

    func addFavorite(_ stop: MTABusStop) {
        updateFavorites { favorites in
            guard !favorites.contains(where: { $0.id == stop.id }) else { return }
            favorites.append(FavoriteStop(stop: stop))
        }
    }

    func removeFavorite(id: String) {
        updateFavorites { favorites in
            favorites.removeAll { $0.id == id }
        }
        missingFavoriteIds.remove(id)
    }

    func toggleFavorite(_ stop: MTABusStop) {
        if isFavorite(stop) {
            removeFavorite(id: stop.id)
        } else {
            addFavorite(stop)
        }
    }

    /// Reorders favorites, with the same arguments as `List`'s `onMove`.
    func moveFavorites(fromOffsets source: IndexSet, toOffset destination: Int) {
        updateFavorites { favorites in
            let moving = source.filter { favorites.indices.contains($0) }.map { favorites[$0] }
            let insertAt = destination - source.filter { $0 < destination }.count
            for index in source.sorted(by: >) where favorites.indices.contains(index) {
                favorites.remove(at: index)
            }
            favorites.insert(contentsOf: moving, at: min(max(insertAt, 0), favorites.endIndex))
        }
    }

    /// Sets or clears (`nil` or blank) a favorite's nickname.
    func renameFavorite(id: String, nickname: String?) {
        updateFavorites { favorites in
            guard let index = favorites.firstIndex(where: { $0.id == id }) else { return }
            favorites[index].nickname = FavoriteStop.normalizedNickname(nickname)
        }
    }

    /// Updates favorites' names and coordinates from the loaded stops, and finds favorites whose stop is gone.
    func refreshFavoriteSnapshots() {
        guard !stopsById.isEmpty else { return }

        missingFavoriteIds = Set(favoriteStops.map(\.id).filter { stopsById[$0] == nil })
        if !missingFavoriteIds.isEmpty {
            ViewModel.logger.log("Favorite stops not in the stop data: \(self.missingFavoriteIds.sorted(), privacy: .public)")
        }

        updateFavorites { favorites in
            for index in favorites.indices {
                if let stop = stopsById[favorites[index].id] {
                    _ = favorites[index].refresh(from: stop)
                }
            }
        }
    }

    /// Where a change to the favorites came from. Only local changes are uploaded to iCloud.
    enum FavoritesChangeOrigin {
        case local, cloud
    }

    /// Merges the favorites in iCloud into the local ones. Runs at launch, when iCloud reports a
    /// change, and when the app becomes active.
    func mergeFavoritesFromCloud() {
        let merged = favoritesSync.merge(local: favoriteStops)
        updateFavorites(origin: .cloud) { $0 = merged }
        // Finds the missing stops again after remote changes, and corrects the snapshots of
        // favorites added on another device.
        refreshFavoriteSnapshots()
    }

    /// Asks iCloud for fresh values, then merges.
    func syncFavorites() {
        favoritesSync.synchronize()
        mergeFavoritesFromCloud()
    }

    /// The only place favorites change: applies `change`, then saves if anything changed, and
    /// uploads a local change to iCloud.
    private func updateFavorites(origin: FavoritesChangeOrigin = .local, _ change: (inout [FavoriteStop]) -> Void) {
        let old = favoriteStops
        var favorites = old
        change(&favorites)
        guard favorites != old else { return }

        favoriteStops = favorites
        favoritesStore.save(favorites)
        if origin == .local {
            favoritesSync.upload(old: old, new: favorites)
        }
        favoritesDidChange()
    }

    private func favoritesDidChange() {
        // Favorites are the suggested stops for the Siri phrases with a stop in them.
        NYCBusShortcuts.updateAppShortcutParameters()
    }
}

// MARK: - App Intents

extension ViewModel {
    /// Waits until the stops have loaded, for an intent that runs right after a cold launch.
    func ensureStopsLoaded() async {
        await stopsLoadTask?.value
    }
    
    /// Downloads the feeds unless the last successful download is newer than `maxAge` seconds,
    /// or waits for the download in progress.
    func ensureFreshFeed(maxAge: TimeInterval) async {
        if feedDownloadTask == nil, let lastSuccessfulFeedDownload,
           lastSuccessfulFeedDownload.timeIntervalSinceNow > -maxAge {
            return
        }
        await getAllDataAsync()
    }
    
    /// Buses arriving at `stop` within the time window in the settings, soonest first.
    func upcomingBuses(at stop: MTABusStop) -> [MTABus] {
        (buses(at: [stop])[stop] ?? [])
            .filter { bus in bus.eventTime.map(isValid) ?? false }
            .sorted { $0.eventTime! < $1.eventTime! }
    }
}

extension ViewModel: @MainActor CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }

        self.location = location
        self.locationUpdated.toggle()
        
        if let location = self.location {
            Task {
                await lookUpCurrentLocation()
                updateRegion(center: location.coordinate)
            }
        }
    }
    
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Often temporary, such as "location unknown" right after launch, so keep the last location.
        // `locationManagerDidChangeAuthorization` clears it when access is denied.
        ViewModel.logger.log("didFailWithError: error = \(error.localizedDescription, privacy: .public)")
    }
    
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        ViewModel.logger.log("Location authorization=\(manager.authorizationStatus.rawValue, privacy: .public)")
        locationAuthorization = manager.authorizationStatus
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            // Updates stop after a denial, so start them again.
            manager.startUpdatingLocation()
        case .denied, .restricted:
            location = nil
            userLocality = "Unknown"
            userLocalityUpdated.toggle()
            locationUpdated.toggle()
        default:
            break
        }
    }
}

extension MKCoordinateRegion {
    func contains(_ coordinate: CLLocationCoordinate2D) -> Bool {
        abs(coordinate.latitude - center.latitude) <= span.latitudeDelta / 2
            && abs(coordinate.longitude - center.longitude) <= span.longitudeDelta / 2
    }
}
