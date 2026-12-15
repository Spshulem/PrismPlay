import Foundation

/// Identifiers for every supported or planned streaming backend in PrismPlay.
/// Display strings and SF Symbols are intentionally neutral for App Store Guideline 5.2.2 compliance.
public enum ProviderID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case geforceNow
    case xboxCloud
    case xboxRemote
    case playStationRemote
    case playStationCloud
    case boosteroid
    case amazonLuna
    case moonlight

    public var id: String { rawValue }
}

public enum ProviderMaturity: String, Codable, Sendable {
    case ready
    case roadmapStub
}

public struct ProviderDescriptor: Identifiable, Hashable, Sendable {
    public let id: ProviderID
    public let displayName: String
    public let shortTag: String
    public let subtitle: String
    public let sfSymbolName: String
    public let accentHex: UInt32
    public let maturity: ProviderMaturity
    public let supportsWebOAuth: Bool
    public let supportsDeviceCodeAuth: Bool
    public let supportsCatalog: Bool
    public let supportsConsoleTargets: Bool
    public let supportsHDR10Bit: Bool
    public let supports120Hz: Bool
    public let maxResolutionLabel: String
    public let roadmapMilestone: String?
    public let disclaimer: String

    public init(
        id: ProviderID,
        displayName: String,
        shortTag: String,
        subtitle: String,
        sfSymbolName: String,
        accentHex: UInt32,
        maturity: ProviderMaturity,
        supportsWebOAuth: Bool = false,
        supportsDeviceCodeAuth: Bool = false,
        supportsCatalog: Bool = true,
        supportsConsoleTargets: Bool = false,
        supportsHDR10Bit: Bool = false,
        supports120Hz: Bool = false,
        maxResolutionLabel: String = "1080p",
        roadmapMilestone: String? = nil,
        disclaimer: String = "Independent, unofficial open-source client. Sign in with your own provider account."
    ) {
        self.id = id
        self.displayName = displayName
        self.shortTag = shortTag
        self.subtitle = subtitle
        self.sfSymbolName = sfSymbolName
        self.accentHex = accentHex
        self.maturity = maturity
        self.supportsWebOAuth = supportsWebOAuth
        self.supportsDeviceCodeAuth = supportsDeviceCodeAuth
        self.supportsCatalog = supportsCatalog
        self.supportsConsoleTargets = supportsConsoleTargets
        self.supportsHDR10Bit = supportsHDR10Bit
        self.supports120Hz = supports120Hz
        self.maxResolutionLabel = maxResolutionLabel
        self.roadmapMilestone = roadmapMilestone
        self.disclaimer = disclaimer
    }
}
