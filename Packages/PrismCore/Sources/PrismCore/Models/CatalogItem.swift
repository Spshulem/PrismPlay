import Foundation

public struct CatalogItem: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let providerID: ProviderID
    public let title: String
    public let subtitle: String
    public let artworkURL: URL?
    public let storefront: String?
    public let isConsoleTarget: Bool
    public let supportsHDR: Bool
    public let supports120Hz: Bool
    public let metadata: [String: String]

    public init(
        id: String,
        providerID: ProviderID,
        title: String,
        subtitle: String = "",
        artworkURL: URL? = nil,
        storefront: String? = nil,
        isConsoleTarget: Bool = false,
        supportsHDR: Bool = false,
        supports120Hz: Bool = false,
        metadata: [String: String] = [:]
    ) {
        self.id = id
        self.providerID = providerID
        self.title = title
        self.subtitle = subtitle
        self.artworkURL = artworkURL
        self.storefront = storefront
        self.isConsoleTarget = isConsoleTarget
        self.supportsHDR = supportsHDR
        self.supports120Hz = supports120Hz
        self.metadata = metadata
    }
}

public struct ConsoleDevice: Identifiable, Hashable, Codable, Sendable {
    public let id: String
    public let providerID: ProviderID
    public let name: String
    public let model: String
    public let powerState: String
    public let isOnline: Bool

    public init(
        id: String,
        providerID: ProviderID,
        name: String,
        model: String,
        powerState: String,
        isOnline: Bool
    ) {
        self.id = id
        self.providerID = providerID
        self.name = name
        self.model = model
        self.powerState = powerState
        self.isOnline = isOnline
    }
}
