//
//  FavoritesCloudSync.swift
//  NYCBusNearby
//

import Foundation
import os

/// Syncs the favorite stops through iCloud key-value storage.
///
/// Each favorite is its own key, `favorite.<stopId>`, holding the same JSON as `FavoriteStopsStore`,
/// and `favoriteOrder` holds the stop IDs in order. One key per favorite lets iCloud merge
/// independent additions, removals, and renames made on different devices.
///
/// Only the ID, nickname, and order are synced. The name and coordinate snapshot comes from each
/// device's own stop data, so two devices on different GTFS versions don't keep rewriting each other.
/// The design is in `docs/plans/icloud-sync.md`.
@MainActor
final class FavoritesCloudSync {
    private static let logger = Logger()

    private static let favoriteKeyPrefix = "favorite."
    private static let orderKey = "favoriteOrder"

    private let store: NSUbiquitousKeyValueStore
    private let local: FavoriteStopsStore
    private var onExternalChange: (@MainActor () -> Void)?
    /// The notification observer. Kept for the lifetime of the app, like the view model that owns this.
    private var observer: (any NSObjectProtocol)?

    init(store: NSUbiquitousKeyValueStore = .default, local: FavoriteStopsStore) {
        self.store = store
        self.local = local
    }

    /// Observes changes from iCloud, then asks iCloud for fresh values.
    /// `onExternalChange` should merge, by calling `merge(local:)`.
    func start(onExternalChange: @escaping @MainActor () -> Void) {
        self.onExternalChange = onExternalChange

        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
                                                          object: store,
                                                          queue: .main) { [weak self] notification in
            // `Notification` isn't `Sendable`, so take out the values before switching to the main actor.
            let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            let changedKeys = notification.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String] ?? []
            MainActor.assumeIsolated {
                self?.handleExternalChange(reason: reason, changedKeys: changedKeys)
            }
        }

        synchronize()
    }

    /// Asks iCloud for fresh values. `false` means there's no entitlement (for example, an unsigned
    /// build) or no access; favorites still work locally.
    func synchronize() {
        if !store.synchronize() {
            FavoritesCloudSync.logger.error("iCloud key-value storage didn't synchronize; favorites stay on this device")
        }
    }

    /// Merges the favorites in iCloud into `favorites`, uploads the local favorites that never
    /// reached iCloud, and returns the merged list.
    func merge(local favorites: [FavoriteStop]) -> [FavoriteStop] {
        let cloud = cloudFavorites()
        let cloudOrder = cloudOrder()
        let syncedIds = local.loadSyncedIds()

        // 1. Local favorites: keep, drop (removed on another device), or keep and upload.
        var kept = [FavoriteStop]()
        var toUpload = [FavoriteStop]()
        var removedRemotely = [String]()
        for var favorite in favorites {
            if let cloudFavorite = cloud[favorite.id] {
                // Keep the local snapshot; take only the nickname.
                favorite.nickname = FavoriteStop.normalizedNickname(cloudFavorite.nickname)
                kept.append(favorite)
            } else if syncedIds.contains(favorite.id) {
                removedRemotely.append(favorite.id)
            } else {
                kept.append(favorite)
                toUpload.append(favorite)
            }
        }

        // 2. Favorites added on another device, with the cloud snapshot.
        let localIds = Set(favorites.map(\.id))
        let addedRemotely = cloud.values
            .filter { !localIds.contains($0.id) }
            .sorted { ($0.addedAt, $0.id) < ($1.addedAt, $1.id) }
            .map { favorite in
                var favorite = favorite
                favorite.nickname = FavoriteStop.normalizedNickname(favorite.nickname)
                return favorite
            }

        // 3. The cloud order first, then the rest: local order, then the new cloud favorites.
        let unordered = kept + addedRemotely
        let byId = Dictionary(unordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var merged = [FavoriteStop]()
        for id in cloudOrder ?? [] {
            if let favorite = byId[id], seen.insert(id).inserted {
                merged.append(favorite)
            }
        }
        for favorite in unordered where seen.insert(favorite.id).inserted {
            merged.append(favorite)
        }

        // 4. Upload.
        for favorite in toUpload {
            set(favorite)
        }
        let mergedIds = merged.map(\.id)
        if mergedIds != (cloudOrder ?? []) {
            store.set(mergedIds, forKey: FavoritesCloudSync.orderKey)
        }

        // 5. Remember what's in iCloud now.
        local.saveSyncedIds(Set(mergedIds))

        FavoritesCloudSync.logger.log("Merged favorites from iCloud: kept=\(kept.count - toUpload.count), removedRemotely=\(removedRemotely, privacy: .public), addedRemotely=\(addedRemotely.map(\.id), privacy: .public), uploaded=\(toUpload.map(\.id), privacy: .public)")
        return merged
    }

    /// Uploads a local change. Compares only the synced fields (ID, nickname, order), so a snapshot
    /// refresh writes nothing and can't undo a concurrent edit on another device.
    func upload(old: [FavoriteStop], new: [FavoriteStop]) {
        let oldById = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newIds = new.map(\.id)
        let newIdSet = Set(newIds)

        for id in oldById.keys where !newIdSet.contains(id) {
            store.removeObject(forKey: FavoritesCloudSync.key(for: id))
        }
        for favorite in new {
            let isNewOrRenamed = oldById[favorite.id].map { $0.nickname != favorite.nickname } ?? true
            if isNewOrRenamed {
                set(favorite)
            }
        }
        if old.map(\.id) != newIds {
            store.set(newIds, forKey: FavoritesCloudSync.orderKey)
        }

        local.saveSyncedIds(newIdSet)
    }

    /// Forgets what was in iCloud, so the next merge keeps the local favorites and uploads them
    /// to the new account.
    func accountChanged() {
        local.saveSyncedIds([])
    }

    // MARK: - Private

    private func handleExternalChange(reason: Int?, changedKeys: [String]) {
        switch reason {
        case NSUbiquitousKeyValueStoreServerChange, NSUbiquitousKeyValueStoreInitialSyncChange:
            FavoritesCloudSync.logger.log("iCloud changed favorites (reason \(reason ?? -1)): \(changedKeys, privacy: .public)")
        case NSUbiquitousKeyValueStoreAccountChange:
            FavoritesCloudSync.logger.notice("The iCloud account changed")
            accountChanged()
        case NSUbiquitousKeyValueStoreQuotaViolationChange:
            FavoritesCloudSync.logger.error("iCloud key-value storage is over its quota")
            return
        default:
            FavoritesCloudSync.logger.log("iCloud changed with an unknown reason \(reason ?? -1): \(changedKeys, privacy: .public)")
        }
        onExternalChange?()
    }

    private func set(_ favorite: FavoriteStop) {
        do {
            let data = try FavoriteStopsStore.makeEncoder().encode(favorite)
            store.set(String(decoding: data, as: UTF8.self), forKey: FavoritesCloudSync.key(for: favorite.id))
        } catch {
            FavoritesCloudSync.logger.error("Can't encode favorite \(favorite.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The favorites in iCloud by stop ID. A value that doesn't decode is logged and skipped,
    /// never deleted: it may come from a newer version of the app.
    private func cloudFavorites() -> [String: FavoriteStop] {
        let decoder = FavoriteStopsStore.makeDecoder()
        var favorites = [String: FavoriteStop]()
        for (key, value) in store.dictionaryRepresentation where key.hasPrefix(FavoritesCloudSync.favoriteKeyPrefix) {
            let id = String(key.dropFirst(FavoritesCloudSync.favoriteKeyPrefix.count))
            guard let json = value as? String else {
                FavoritesCloudSync.logger.error("iCloud favorite \(key, privacy: .public) isn't a string")
                continue
            }
            do {
                let favorite = try decoder.decode(FavoriteStop.self, from: Data(json.utf8))
                guard favorite.id == id else {
                    FavoritesCloudSync.logger.error("iCloud favorite \(key, privacy: .public) has the ID \(favorite.id, privacy: .public)")
                    continue
                }
                favorites[id] = favorite
            } catch {
                FavoritesCloudSync.logger.error("Can't decode iCloud favorite \(key, privacy: .public): \(error.localizedDescription, privacy: .public)")
            }
        }
        return favorites
    }

    private func cloudOrder() -> [String]? {
        store.array(forKey: FavoritesCloudSync.orderKey) as? [String]
    }

    private static func key(for id: String) -> String {
        favoriteKeyPrefix + id
    }
}
