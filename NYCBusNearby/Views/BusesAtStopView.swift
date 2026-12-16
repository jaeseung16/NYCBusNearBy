//
//  BusesAtStopView.swift
//  NYCBusNearby
//
//  Created by Jae Seung Lee on 1/15/23.
//

import SwiftUI
import MapKit
import MTAFeed

struct BusesAtStopView: View {
    @EnvironmentObject private var viewModel: ViewModel
    
    var stop: MTABusStop
    var buses: [MTABus]
    /// Whether the last feed download worked. When it didn't, an empty `buses` means "unknown", not "none".
    var feedAvailable = true
    /// The time window in the settings, in seconds.
    var maxComing: TimeInterval = 30 * 60
    @Binding var selectedBus: MTABus?
    
    private var alerts: [MTAAlert] {
        viewModel.activeAlerts(routeIds: Set(buses.compactMap { $0.routeId }.filter { !$0.isEmpty }))
    }
    
    private var favorite: FavoriteStop? {
        viewModel.favorite(forStopId: stop.id)
    }
    
    private var isFavorite: Bool {
        favorite != nil
    }
    
    private var region : Binding<MKCoordinateRegion> {
        Binding {
            viewModel.region ?? MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 40.712778, longitude: -74.006111),
                                                   latitudinalMeters: viewModel.regionSpan,
                                                   longitudinalMeters: viewModel.regionSpan)
        } set: { region in
            DispatchQueue.main.async {
                viewModel.region = region
            }
        }
    }
    
    var body: some View {
        GeometryReader { geometry in
            VStack {
                if let nickname = favorite?.nickname {
                    Text(nickname)
                        .font(.title3)
                        .bold()
                    Text(stop.name)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(stop.name)
                        .font(.title3)
                        .bold()
                }
                
                ServiceAlertsButton(alerts: alerts)
                
                if #available(iOS 17.0, *) {
                    MapReader { proxy in
                        Map(initialPosition: MapCameraPosition.region(viewModel.mapRegion(showing: stop.getCLLocationCoordinate2D())), interactionModes: .all) {
                            UserAnnotation()
                            Marker("", coordinate: stop.getCLLocationCoordinate2D())
                        }
                        .onMapCameraChange { context in
                            let region = context.region
                            DispatchQueue.main.async {
                                viewModel.region = region
                            }
                        }
                    }
                    .aspectRatio(CGSize(width: 1.0, height: 1.0), contentMode: .fit)
                    .frame(width: 0.95 * geometry.size.width)
                    // initialPosition is read only once, so start the camera again for another stop.
                    .id(stop.id)
                } else {
                    Map(coordinateRegion: region, interactionModes: .zoom, showsUserLocation: true, annotationItems: [stop]) { place in
                        MapMarker(coordinate: place.getCLLocationCoordinate2D())
                    }
                    .aspectRatio(CGSize(width: 1.0, height: 1.0), contentMode: .fit)
                    .frame(width: 0.95 * geometry.size.width)
                }
                
                if buses.isEmpty && !feedAvailable {
                    ContentUnavailableView("Can't Load Live Data", systemImage: "wifi.exclamationmark",
                                           description: Text("Check your internet connection, then tap Refresh."))
                } else if buses.isEmpty {
                    ContentUnavailableView("No Buses", systemImage: "bus",
                                           description: Text("No buses are expected in the next \(Int(maxComing / 60)) minutes. You can show a longer time in Settings."))
                } else {
                    List(buses, selection: $selectedBus) { bus in
                        if bus.trip != nil, let eventTime = bus.eventTime, viewModel.isValid(eventTime) {
                            NavigationLink(value: bus) {
                                BusAtStopView(bus: bus, arrivalTime: eventTime,
                                              hasAlert: viewModel.alertedRouteIds.contains(bus.routeId ?? ""))
                            }
                        }
                    }
                }
                
                Spacer()
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    viewModel.toggleFavorite(stop)
                } label: {
                    Label(isFavorite ? "Remove from Favorites" : "Add to Favorites",
                          systemImage: isFavorite ? "star.fill" : "star")
                }
                .tint(.yellow)
                .sensoryFeedback(.selection, trigger: isFavorite)
            }
        }
    }
}

