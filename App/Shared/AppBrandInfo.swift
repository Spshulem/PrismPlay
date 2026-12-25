import Foundation

public struct TipTier: Identifiable, Hashable, Sendable {
    public enum Accent: String, Hashable, Sendable {
        case warmAmber
        case rose
        case indigo
    }

    public let id: String
    public let title: String
    public let subtitle: String
    public let sfSymbol: String
    public let accent: Accent
    public let fallbackPriceLabel: String
    public let isFeatured: Bool

    public init(
        id: String,
        title: String,
        subtitle: String,
        sfSymbol: String,
        accent: Accent,
        fallbackPriceLabel: String,
        isFeatured: Bool = false
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.sfSymbol = sfSymbol
        self.accent = accent
        self.fallbackPriceLabel = fallbackPriceLabel
        self.isFeatured = isFeatured
    }
}

public enum AppBrandInfo {
    public static var appName: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String)
            ?? "PrismPlay"
    }

    public static var versionDisplay: String {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.0.0"
        let build = (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? "1"
        return "Version \(version) (\(build))"
    }

    public static let developerName = "Spencer Shulem · Context Limit"
    public static let licenseSummary = "MIT Open Source"

    public static let repositoryURL = URL(string: "https://github.com/Spshulem/PrismPlay")!
    public static let repositoryDisplayPath = "github.com/Spshulem/PrismPlay"
    public static let issuesURL = URL(string: "https://github.com/Spshulem/PrismPlay/issues")!
    public static let privacyPolicyURL = URL(string: "https://github.com/Spshulem/PrismPlay/blob/main/PRIVACY.md")!
    public static let feedbackEndpointURL = URL(string: "https://www.contextlimit.llc/api/prismplay/feedback")!
    public static let appStoreID = "6847996490"
    public static let appStoreWriteReviewURL = URL(string: "https://apps.apple.com/app/id6847996490?action=write-review")!

    public static let tipProductIDPrefix = "com.spencershulem.prismplay.tip"

    public static let tipTiers: [TipTier] = [
        TipTier(
            id: "\(tipProductIDPrefix).small",
            title: "Small Tip",
            subtitle: "Buy a coffee",
            sfSymbol: "cup.and.saucer.fill",
            accent: .warmAmber,
            fallbackPriceLabel: "$1.99"
        ),
        TipTier(
            id: "\(tipProductIDPrefix).plus",
            title: "Medium Tip",
            subtitle: "Fuel a coding session",
            sfSymbol: "heart.fill",
            accent: .rose,
            fallbackPriceLabel: "$4.99",
            isFeatured: true
        ),
        TipTier(
            id: "\(tipProductIDPrefix).large",
            title: "Super Supporter",
            subtitle: "Sponsor a weekend build",
            sfSymbol: "sparkles",
            accent: .indigo,
            fallbackPriceLabel: "$9.99"
        )
    ]

    public static let tipProductIDs: [String] = tipTiers.map(\.id)
    public static let tipProductIDSet: Set<String> = Set(tipProductIDs)
}
