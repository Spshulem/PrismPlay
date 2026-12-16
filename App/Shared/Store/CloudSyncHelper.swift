import Foundation
import PrismCore

@MainActor
public final class CloudSyncHelper {
    public static let shared = CloudSyncHelper()

    private let favoritesCloudKey = "prismplay.cloud.favorites.v1"
    private let recentsCloudKey = "prismplay.cloud.recents.v1"
    private let enabledProvidersCloudKey = "prismplay.cloud.enabledProviders.v1"

    public var isCloudAvailable: Bool {
        FileManager.default.ubiquityIdentityToken != nil
    }

    private init() {}

    public func pushFavorites(_ items: [CatalogItem]) {
        guard isCloudAvailable, let data = try? JSONEncoder().encode(items) else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: favoritesCloudKey)
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    public func pullFavoritesIfAvailable() -> [CatalogItem]? {
        guard isCloudAvailable,
              let data = NSUbiquitousKeyValueStore.default.data(forKey: favoritesCloudKey),
              let decoded = try? JSONDecoder().decode([CatalogItem].self, from: data)
        else { return nil }
        return decoded
    }

    public func pushRecents(_ items: [CatalogItem]) {
        guard isCloudAvailable, let data = try? JSONEncoder().encode(items) else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: recentsCloudKey)
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    public func pullRecentsIfAvailable() -> [CatalogItem]? {
        guard isCloudAvailable,
              let data = NSUbiquitousKeyValueStore.default.data(forKey: recentsCloudKey),
              let decoded = try? JSONDecoder().decode([CatalogItem].self, from: data)
        else { return nil }
        return decoded
    }

    public func pushEnabledProviders(_ ids: Set<ProviderID>) {
        guard isCloudAvailable else { return }
        NSUbiquitousKeyValueStore.default.set(ids.map(\.rawValue).sorted(), forKey: enabledProvidersCloudKey)
        NSUbiquitousKeyValueStore.default.synchronize()
    }

    public func pullEnabledProvidersIfAvailable() -> Set<ProviderID>? {
        guard isCloudAvailable,
              let raw = NSUbiquitousKeyValueStore.default.array(forKey: enabledProvidersCloudKey) as? [String]
        else { return nil }
        let parsed = Set(raw.compactMap(ProviderID.init(rawValue:)))
        return parsed.isEmpty ? nil : parsed
    }
}
