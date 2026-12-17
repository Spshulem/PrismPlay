import Foundation
import PrismCore

public nonisolated enum GFNHTTPAuthError: Error, LocalizedError, Sendable {
    case unauthorized(detail: String)

    public var errorDescription: String? {
        switch self {
        case let .unauthorized(detail):
            "NVIDIA authorization expired or rejected (HTTP 401): \(detail)"
        }
    }
}

public nonisolated func gfnStandardHeaders(
    token: String,
    clientId: String,
    deviceId: String,
    includeOrigin: Bool = true,
    streamer: String = "WEBRTC"
) -> [String: String] {
    var h: [String: String] = [
        "User-Agent": GFNEndpoints.userAgent,
        "Authorization": "GFNJWT \(token)",
        "Accept": "application/json",
        "Content-Type": "application/json",
        "nv-browser-type": "CHROME",
        "nv-client-id": clientId,
        "nv-client-streamer": streamer,
        "nv-client-type": "NATIVE",
        "nv-client-version": GFNEndpoints.gfnClientVersion,
        "nv-device-make": "UNKNOWN",
        "nv-device-model": "UNKNOWN",
        "nv-device-os": "WINDOWS",
        "nv-device-type": "DESKTOP",
        "x-device-id": deviceId,
    ]
    if includeOrigin {
        h["Origin"] = GFNEndpoints.webOrigin
        h["Referer"] = GFNEndpoints.webReferer
    }
    return h
}

public nonisolated struct GFNServerZone: Identifiable, Hashable, Codable, Sendable {
    public let name: String
    public let address: String

    public var id: String { name }

    public init(name: String, address: String) {
        self.name = name
        self.address = address.hasSuffix("/") ? address : "\(address)/"
    }
}

public nonisolated struct GFNServerInfo: Equatable, Sendable {
    public let regions: [GFNServerZone]
    public let localRegionName: String?
    public let vpcId: String?

    public init(regions: [GFNServerZone], localRegionName: String?, vpcId: String?) {
        self.regions = regions
        self.localRegionName = localRegionName
        self.vpcId = vpcId
    }
}

public nonisolated struct GFNIceServerConfig: Equatable, Sendable {
    public let urls: [String]
    public let username: String?
    public let credential: String?
}

public nonisolated struct GFNSessionAllocation: Equatable, Sendable {
    public let sessionId: String
    public let status: Int
    public let streamingBaseURL: String
    public let serverIP: String
    public let signalingURL: String
    public let rtspsEndpoints: [String]
    public let gpuType: String?
    public let queuePosition: Int?
    public let acceptedSdrHdrMode: Int
    public let isInQueue: Bool
    public let iceServers: [GFNIceServerConfig]
    public let mediaPort: Int?
    public let clientID: String
    public let deviceID: String
}

public actor GFNGamesClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    private static let browseQuery = """
    query GetFilterBrowseResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $filters: AppFilterFields!) {
        apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, filters: $filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status library { status selected lastPlayedDate } } }
            }
        }
    }
    """

    private static let browseQueryMinimal = """
    query GetFilterBrowseResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $filters: AppFilterFields!) {
        apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, filters: $filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status } }
            }
        }
    }
    """

    private static let searchQuery = """
    query GetSearchFilterResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $searchString: String!, $filters: AppFilterFields!) {
        apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, searchQuery: $searchString, filters: $filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status library { status selected lastPlayedDate } } }
            }
        }
    }
    """

    private static let searchQueryMinimal = """
    query GetSearchFilterResults($vpcId: String!, $locale: String!, $sortString: String!, $fetchCount: Int!, $cursor: String!, $searchString: String!, $filters: AppFilterFields!) {
        apps(vpcId: $vpcId, language: $locale, orderBy: $sortString, first: $fetchCount, after: $cursor, searchQuery: $searchString, filters: $filters) {
            items {
                id title
                images { GAME_BOX_ART TV_BANNER HERO_IMAGE }
                variants { id appStore gfn { status } }
            }
        }
    }
    """

    public static func makeGraphQLRequest(
        token: String,
        vpcId: String,
        query: String?,
        fetchCount: Int = 120,
        minimalVariants: Bool = false
    ) throws -> URLRequest {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isSearch = !trimmed.isEmpty
        var variables: [String: Any] = [
            "vpcId": vpcId,
            "locale": "en_US",
            "sortString": isSearch ? "itemMetadata.relevance:DESC,sortName:ASC" : "sortName:ASC",
            "fetchCount": fetchCount,
            "cursor": "",
            "filters": [:] as [String: Any],
        ]
        if isSearch {
            variables["searchString"] = trimmed
        }
        let gql: String = if isSearch {
            minimalVariants ? searchQueryMinimal : searchQuery
        } else {
            minimalVariants ? browseQueryMinimal : browseQuery
        }
        return try buildGraphQLURLRequest(token: token, gql: gql, variables: variables)
    }

    public static func makeLibraryGraphQLRequest(
        token: String,
        vpcId: String,
        fetchCount: Int = 120
    ) throws -> URLRequest {
        let variables: [String: Any] = [
            "vpcId": vpcId,
            "locale": "en_US",
            "sortString": "variants.gfn.library.lastPlayedDate:DESC,computedValues.libraryAddedDate:DESC,sortName:ASC",
            "fetchCount": fetchCount,
            "cursor": "",
            "filters": [
                "variants": [
                    "gfn": [
                        "library": [
                            "status": ["notEquals": "NOT_OWNED"]
                        ]
                    ]
                ]
            ],
        ]
        return try buildGraphQLURLRequest(token: token, gql: browseQuery, variables: variables)
    }

    private static func buildGraphQLURLRequest(
        token: String,
        gql: String,
        variables: [String: Any]
    ) throws -> URLRequest {
        let body: [String: Any] = [
            "query": gql,
            "variables": variables,
        ]
        var req = URLRequest(url: URL(string: GFNEndpoints.graphqlEndpoint)!)
        req.httpMethod = "POST"
        for (k, v) in gfnStandardHeaders(
            token: token,
            clientId: GFNEndpoints.gfnClientID,
            deviceId: GFNAuthClient.stableDeviceId(),
            includeOrigin: true,
            streamer: "NVIDIA-CLASSIC"
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.setValue("application/json, text/plain, */*", forHTTPHeaderField: "Accept")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return req
    }

    public func fetchCatalog(
        token: String,
        streamingBaseURL: String = GFNEndpoints.defaultStreamingURL,
        vpcId: String? = nil,
        query: String?
    ) async throws -> [CatalogItem] {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedVpc: String
        if let explicit = vpcId, !explicit.isEmpty {
            resolvedVpc = explicit
        } else {
            do {
                let serverInfo = try await GFNCloudMatchClient(session: session).fetchServerInfo(baseURL: streamingBaseURL, token: token)
                resolvedVpc = serverInfo.vpcId ?? "GFN-PC"
            } catch let authError as GFNHTTPAuthError {
                throw authError
            } catch {
                resolvedVpc = "GFN-PC"
            }
        }

        var libraryItems: [CatalogItem] = []
        if trimmed.isEmpty {
            libraryItems = try await fetchLibraryItems(token: token, vpcId: resolvedVpc)
        }

        var lastHTTPCode = 0
        var lastBodySnippet = ""

        for minimal in [false, true] {
            let req = try Self.makeGraphQLRequest(
                token: token,
                vpcId: resolvedVpc,
                query: trimmed,
                fetchCount: 120,
                minimalVariants: minimal
            )
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            lastHTTPCode = code
            if code == 200 {
                let parsed = Self.parseGraphQLCatalog(from: data)
                if !parsed.isEmpty {
                    return Self.mergeAndPrioritizeCatalog(
                        libraryItems: libraryItems,
                        browseItems: parsed,
                        isSearch: !trimmed.isEmpty
                    )
                }
                let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                let hasErrors = (root?["errors"] as? [[String: Any]])?.isEmpty == false
                if !hasErrors {
                    // Valid GraphQL 200 response with zero matching items for this search query
                    return libraryItems
                }
                lastBodySnippet = String(data: data, encoding: .utf8) ?? ""
            } else {
                lastBodySnippet = String(data: data, encoding: .utf8) ?? ""
                if code == 401 {
                    throw GFNHTTPAuthError.unauthorized(detail: String(lastBodySnippet.prefix(140)))
                }
                if !trimmed.isEmpty {
                    throw ProviderError.networkError("Catalog search failed (HTTP \(code)): \(String(lastBodySnippet.prefix(140)))")
                }
            }
        }

        if !libraryItems.isEmpty {
            return libraryItems
        }
        if trimmed.isEmpty {
            return try await fetchPublicCatalogFallback(query: "")
        }
        throw ProviderError.networkError("Catalog search failed (HTTP \(lastHTTPCode)): \(String(lastBodySnippet.prefix(140)))")
    }

    private func fetchLibraryItems(token: String, vpcId: String) async throws -> [CatalogItem] {
        guard let req = try? Self.makeLibraryGraphQLRequest(token: token, vpcId: vpcId, fetchCount: 120) else {
            return []
        }
        do {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            if code == 401 {
                let snippet = String(data: data, encoding: .utf8) ?? ""
                throw GFNHTTPAuthError.unauthorized(detail: String(snippet.prefix(140)))
            }
            guard code == 200 else {
                return []
            }
            let parsed = Self.parseGraphQLCatalog(from: data)
            if !parsed.isEmpty {
                return parsed
            }
            return []
        } catch let authError as GFNHTTPAuthError {
            throw authError
        } catch {
            return []
        }
    }

    private static func mergeAndPrioritizeCatalog(
        libraryItems: [CatalogItem],
        browseItems: [CatalogItem],
        isSearch: Bool
    ) -> [CatalogItem] {
        if isSearch {
            return browseItems.enumerated().sorted { lhs, rhs in
                let lhsPlayed = lhs.element.metadata["gfnLastPlayedDate"] ?? ""
                let rhsPlayed = rhs.element.metadata["gfnLastPlayedDate"] ?? ""
                if !lhsPlayed.isEmpty || !rhsPlayed.isEmpty {
                    if lhsPlayed != rhsPlayed {
                        return lhsPlayed > rhsPlayed
                    }
                }
                let lhsLib = lhs.element.metadata["gfnInLibrary"] == "true"
                let rhsLib = rhs.element.metadata["gfnInLibrary"] == "true"
                if lhsLib != rhsLib {
                    return lhsLib && !rhsLib
                }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }

        guard !libraryItems.isEmpty else { return browseItems }
        var seenIDs = Set<String>()
        var combined: [CatalogItem] = []
        combined.reserveCapacity(libraryItems.count + browseItems.count)
        for item in libraryItems where seenIDs.insert(item.id).inserted {
            combined.append(item)
        }
        for item in browseItems where seenIDs.insert(item.id).inserted {
            combined.append(item)
        }
        return combined
    }

    private func fetchPublicCatalogFallback(query: String) async throws -> [CatalogItem] {
        var req = URLRequest(url: URL(string: GFNEndpoints.publicCatalogEndpoint)!)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Catalog request failed (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)).")
        }
        struct PublicGame: Decodable {
            let id: Int?
            let title: String?
            let store: String?
            let genres: [String]?
        }
        let raw = (try? JSONDecoder().decode([PublicGame].self, from: data)) ?? []
        let filtered: [PublicGame] = query.isEmpty ? Array(raw.prefix(120)) : raw.filter {
            ($0.title ?? "").localizedCaseInsensitiveContains(query)
        }.prefix(120).map { $0 }
        return filtered.compactMap { entry in
            guard let id = entry.id, let title = entry.title else { return nil }
            return CatalogItem(
                id: String(id),
                providerID: .geforceNow,
                title: title,
                subtitle: entry.store ?? entry.genres?.first ?? "Cloud PC",
                storefront: entry.store,
                supportsHDR: true,
                supports120Hz: true,
                metadata: ["launchAppId": String(id)]
            )
        }
    }

    public static func parseGraphQLCatalog(from data: Data) -> [CatalogItem] {
        enum FlexibleID: Decodable {
            case string(String)

            var stringValue: String {
                switch self {
                case let .string(v): v
                }
            }

            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let s = try? c.decode(String.self) {
                    self = .string(s)
                } else if let n = try? c.decode(Int.self) {
                    self = .string(String(n))
                } else {
                    throw DecodingError.typeMismatch(
                        String.self,
                        DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Expected String or Int ID")
                    )
                }
            }
        }

        struct GraphQLResp: Decodable {
            struct AppsData: Decodable {
                struct Apps: Decodable {
                    struct Item: Decodable {
                        struct Images: Decodable {
                            let GAME_BOX_ART: String?
                            let TV_BANNER: String?
                            let HERO_IMAGE: String?
                        }
                        struct Variant: Decodable {
                            struct GFNInfo: Decodable {
                                struct LibraryInfo: Decodable {
                                    let status: String?
                                    let selected: Bool?
                                    let lastPlayedDate: String?
                                }
                                let status: String?
                                let library: LibraryInfo?
                            }
                            let id: FlexibleID?
                            let appStore: String?
                            let gfn: GFNInfo?
                        }
                        let id: FlexibleID?
                        let title: String?
                        let images: Images?
                        let variants: [Variant]?
                    }
                    let items: [Item]?
                }
                let apps: Apps?
            }
            let data: AppsData?
        }

        let inLibraryStatuses: Set<String> = ["IN_LIBRARY", "MANUAL", "PLATFORM_SYNC"]
        let decoded = try? JSONDecoder().decode(GraphQLResp.self, from: data)
        let items = decoded?.data?.apps?.items ?? []
        return items.compactMap { entry in
            guard let id = entry.id?.stringValue, !id.isEmpty, let title = entry.title else { return nil }
            let variants = entry.variants ?? []
            let isVariantInLibrary: (GraphQLResp.AppsData.Apps.Item.Variant) -> Bool = { variant in
                if variant.gfn?.library?.selected == true { return true }
                guard let status = variant.gfn?.library?.status else { return false }
                return inLibraryStatuses.contains(status)
            }
            let hasPlayedDate: (GraphQLResp.AppsData.Apps.Item.Variant) -> Bool = { variant in
                !(variant.gfn?.library?.lastPlayedDate ?? "").isEmpty
            }
            let primaryVariant = variants.first(where: hasPlayedDate)
                ?? variants.first(where: { $0.gfn?.library?.selected == true })
                ?? variants.first(where: isVariantInLibrary)
                ?? variants.first
            let store = primaryVariant?.appStore
            let launchAppId = primaryVariant?.id?.stringValue ?? id
            let inLibrary = variants.contains(where: isVariantInLibrary)
            let lastPlayedDate = variants
                .compactMap { $0.gfn?.library?.lastPlayedDate }
                .filter { !$0.isEmpty }
                .max()
            var metadata: [String: String] = ["launchAppId": launchAppId]
            if inLibrary {
                metadata["gfnInLibrary"] = "true"
            }
            if let lastPlayedDate {
                metadata["gfnLastPlayedDate"] = lastPlayedDate
            }
            let rawArt = entry.images?.GAME_BOX_ART ?? entry.images?.TV_BANNER ?? entry.images?.HERO_IMAGE
            let optimizedArt: URL? = rawArt.flatMap { raw in
                guard !raw.isEmpty else { return nil }
                if raw.contains("img.nvidiagrid.net"), !raw.contains(";w=") {
                    return URL(string: "\(raw);f=webp;w=360")
                }
                return URL(string: raw)
            }
            return CatalogItem(
                id: id,
                providerID: .geforceNow,
                title: title,
                subtitle: store ?? "Cloud PC",
                artworkURL: optimizedArt,
                storefront: store,
                supportsHDR: true,
                supports120Hz: true,
                metadata: metadata
            )
        }
    }
}

public actor GFNCloudMatchClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func fetchServerInfo(baseURL: String, token: String) async throws -> GFNServerInfo {
        let base = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: "\(base)/v2/serverInfo") else {
            throw ProviderError.networkError("Invalid CloudMatch serverInfo URL.")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        for (k, v) in gfnStandardHeaders(
            token: token,
            clientId: GFNEndpoints.gfnClientID,
            deviceId: GFNAuthClient.stableDeviceId(),
            includeOrigin: true,
            streamer: "NVIDIA-CLASSIC"
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if statusCode == 401 {
            let msg = String(data: data, encoding: .utf8) ?? "Unauthorized"
            throw GFNHTTPAuthError.unauthorized(detail: String(msg.prefix(140)))
        }
        guard statusCode == 200 else {
            throw ProviderError.networkError("serverInfo HTTP \(statusCode)")
        }
        return Self.parseServerInfo(from: data)
    }

    public static func parseServerInfo(from data: Data) -> GFNServerInfo {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return GFNServerInfo(regions: [], localRegionName: nil, vpcId: nil)
        }
        let vpcId = (root["vpcId"] as? String)
            ?? ((root["requestStatus"] as? [String: Any])?["serverId"] as? String)
        let meta = root["metaData"] as? [[String: Any]] ?? []
        var metaMap: [String: String] = [:]
        for item in meta {
            if let k = item["key"] as? String, let v = item["value"] as? String {
                metaMap[k] = v
            }
        }
        let regionCSV = metaMap["gfn-regions"] ?? ""
        let localRegion = metaMap["local-region"]
        let regions: [GFNServerZone] = regionCSV
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .compactMap { name in
                guard !name.isEmpty, let address = metaMap[name], !address.isEmpty else { return nil }
                return GFNServerZone(name: name, address: address)
            }
        return GFNServerInfo(regions: regions, localRegionName: localRegion, vpcId: vpcId)
    }

    public func fetchActiveSessions(streamingBaseURL: String, token: String) async -> [String] {
        let base = streamingBaseURL.hasSuffix("/") ? String(streamingBaseURL.dropLast()) : streamingBaseURL
        guard let url = URL(string: "\(base)/v2/session") else { return [] }
        var req = URLRequest(url: url)
        for (k, v) in gfnStandardHeaders(token: token, clientId: UUID().uuidString, deviceId: GFNAuthClient.stableDeviceId(), includeOrigin: false) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        guard let (data, resp) = try? await session.data(for: req),
              (resp as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessions = root["sessions"] as? [[String: Any]]
        else { return [] }
        return sessions.compactMap { $0["sessionId"] as? String }
    }

    public func createSession(
        appId: String,
        title: String,
        token: String,
        streamingBaseURL: String,
        quality: StreamQualityConfig
    ) async throws -> GFNSessionAllocation {
        let preferredBase = streamingBaseURL.hasSuffix("/") ? String(streamingBaseURL.dropLast()) : streamingBaseURL
        let defaultBase = GFNEndpoints.defaultStreamingURL.hasSuffix("/") ? String(GFNEndpoints.defaultStreamingURL.dropLast()) : GFNEndpoints.defaultStreamingURL
        let bases = preferredBase == defaultBase ? [preferredBase] : [preferredBase, defaultBase]

        let clientID = UUID().uuidString
        let deviceID = GFNAuthClient.stableDeviceId()
        let dims = quality.effectiveDimensions
        let hdrEnabled = quality.effectivePrefersHDR ? 1 : 0
        let bitDepth = quality.effectiveBitDepth >= 10 ? 1 : 0
        let chroma = quality.chromaSubsampling == .yuv444 ? 1 : 0
        let channels = quality.audioChannels.rawValue
        let surroundInfo: Int = switch channels {
        case 8: (0x63F << 16) | 8
        case 6: (0x3F << 16) | 6
        default: 0
        }
        let isDirectNVST = quality.transportPreference == .directLowLatency

        let displayData: Any = hdrEnabled == 1 ? [
            "desiredContentMaxLuminance": 1000,
            "desiredContentMinLuminance": 0,
            "desiredContentMaxFrameAverageLuminance": 500,
        ] : NSNull()
        let displayCaps: Any = hdrEnabled == 1 ? [
            "version": 1,
            "hdrEdrSupportedFlagsInUint32": 1,
            "staticMetadataDescriptorId": 0,
        ] : NSNull()

        let body: [String: Any] = [
            "sessionRequestData": [
                "appId": appId,
                "internalTitle": title,
                "availableSupportedControllers": [] as [Any],
                "networkTestSessionId": NSNull(),
                "parentSessionId": NSNull(),
                "clientIdentification": "GFN-PC",
                "deviceHashId": deviceID,
                "clientVersion": "30.0",
                "sdkVersion": "1.0",
                "streamerVersion": 1,
                "clientPlatformName": "windows",
                "clientRequestMonitorSettings": [[
                    "monitorId": 0,
                    "positionX": 0,
                    "positionY": 0,
                    "widthInPixels": dims.width,
                    "heightInPixels": dims.height,
                    "framesPerSecond": quality.frameRate.rawValue,
                    "sdrHdrMode": hdrEnabled,
                    "displayData": displayData,
                    "hdr10PlusGamingData": NSNull(),
                    "dpi": 100,
                ]],
                "useOps": true,
                "audioMode": channels,
                "metaData": [
                    ["key": "SubSessionId", "value": UUID().uuidString],
                    ["key": "wssignaling", "value": "1"],
                    ["key": "GSStreamerType", "value": isDirectNVST ? "NVST" : "WebRTC"],
                    ["key": "networkType", "value": "Unknown"],
                    ["key": "ClientImeSupport", "value": "0"],
                    ["key": "clientPhysicalResolution", "value": "{\"horizontalPixels\":\(dims.width),\"verticalPixels\":\(dims.height)}"],
                    ["key": "surroundAudioInfo", "value": "\(channels)"],
                ],
                "sdrHdrMode": hdrEnabled,
                "clientDisplayHdrCapabilities": displayCaps,
                "surroundAudioInfo": surroundInfo,
                "remoteControllersBitmap": 0,
                "clientTimezoneOffset": TimeZone.current.secondsFromGMT() * 1000,
                "enhancedStreamMode": 1,
                "appLaunchMode": 1,
                "secureRTSPSupported": isDirectNVST,
                "partnerCustomData": "",
                "accountLinked": true,
                "enablePersistingInGameSettings": true,
                "userAge": 26,
                "requestedStreamingFeatures": [
                    "reflex": quality.frameRate.rawValue >= 120,
                    "bitDepth": bitDepth,
                    "cloudGsync": false,
                    "enabledL4S": false,
                    "profile": 0,
                    "fallbackToLogicalResolution": false,
                    "chromaFormat": chroma,
                    "prefilterMode": 0,
                    "prefilterSharpness": 0,
                    "prefilterNoiseReduction": 0,
                    "hudStreamingMode": 0,
                ],
            ],
        ]

        let bodyData = try JSONSerialization.data(withJSONObject: body)
        let headers = gfnStandardHeaders(
            token: token,
            clientId: clientID,
            deviceId: deviceID,
            includeOrigin: true,
            streamer: "NVIDIA-CLASSIC"
        )

        var lastError: Error?
        for base in bases {
            var comps = URLComponents(string: "\(base)/v2/session")!
            comps.queryItems = [
                URLQueryItem(name: "keyboardLayout", value: "en-US"),
                URLQueryItem(name: "languageCode", value: "en_US"),
            ]
            var req = URLRequest(url: comps.url!)
            req.httpMethod = "POST"
            for (k, v) in headers {
                req.setValue(v, forHTTPHeaderField: k)
            }
            req.setValue("\(bodyData.count)", forHTTPHeaderField: "Content-Length")
            req.httpBody = bodyData

            do {
                let (data, resp) = try await session.data(for: req)
                let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
                if statusCode == 401 {
                    let msg = String(data: data, encoding: .utf8) ?? "Unauthorized"
                    throw GFNHTTPAuthError.unauthorized(detail: String(msg.prefix(140)))
                }
                if statusCode == 200 {
                    return try Self.parseAllocation(
                        data: data,
                        base: base,
                        clientID: clientID,
                        deviceID: deviceID
                    )
                }

                // Clean up any phantom session allocated despite non-200 HTTP status.
                if let errRoot = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let sessObj = errRoot["session"] as? [String: Any],
                   let phantomID = sessObj["sessionId"] as? String,
                   !phantomID.isEmpty
                {
                    let phantom = GFNSessionAllocation(
                        sessionId: phantomID,
                        status: 0,
                        streamingBaseURL: base,
                        serverIP: "",
                        signalingURL: "",
                        rtspsEndpoints: [],
                        gpuType: nil,
                        queuePosition: nil,
                        acceptedSdrHdrMode: 0,
                        isInQueue: false,
                        iceServers: [],
                        mediaPort: nil,
                        clientID: clientID,
                        deviceID: deviceID
                    )
                    await stopSession(phantom, token: token)
                }

                let msg = Self.extractErrorDetail(from: data) ?? "HTTP \(statusCode)"
                lastError = ProviderError.sessionFailed("CloudMatch session creation failed: \(msg)")
            } catch let authErr as GFNHTTPAuthError {
                throw authErr
            } catch {
                lastError = error
            }
        }
        throw lastError ?? ProviderError.sessionFailed("No CloudMatch endpoint was available.")
    }

    public func pollSession(_ current: GFNSessionAllocation, token: String) async throws -> GFNSessionAllocation {
        let hostBase = current.serverIP.isEmpty ? current.streamingBaseURL : "https://\(current.serverIP)"
        let cleanHostBase = hostBase.hasSuffix("/") ? String(hostBase.dropLast()) : hostBase
        var req = URLRequest(url: URL(string: "\(cleanHostBase)/v2/session/\(current.sessionId)")!)
        for (k, v) in gfnStandardHeaders(
            token: token,
            clientId: current.clientID,
            deviceId: current.deviceID,
            includeOrigin: false,
            streamer: "WEBRTC"
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if statusCode == 401 {
            let msg = String(data: data, encoding: .utf8) ?? "Unauthorized"
            throw GFNHTTPAuthError.unauthorized(detail: String(msg.prefix(140)))
        }
        guard statusCode == 200 else {
            let msg = Self.extractErrorDetail(from: data) ?? "HTTP \(statusCode)"
            throw ProviderError.sessionFailed("CloudMatch poll failed: \(msg)")
        }
        return try Self.parseAllocation(
            data: data,
            base: current.streamingBaseURL,
            clientID: current.clientID,
            deviceID: current.deviceID
        )
    }

    public func claimSession(
        _ current: GFNSessionAllocation,
        appId: String,
        token: String,
        quality: StreamQualityConfig
    ) async throws -> GFNSessionAllocation {
        let hostBase = current.serverIP.isEmpty ? current.streamingBaseURL : "https://\(current.serverIP)"
        let cleanHostBase = hostBase.hasSuffix("/") ? String(hostBase.dropLast()) : hostBase
        var comps = URLComponents(string: "\(cleanHostBase)/v2/session/\(current.sessionId)")!
        comps.queryItems = [
            URLQueryItem(name: "keyboardLayout", value: "en-US"),
            URLQueryItem(name: "languageCode", value: "en_US"),
        ]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "PUT"
        for (k, v) in gfnStandardHeaders(
            token: token,
            clientId: current.clientID,
            deviceId: current.deviceID,
            includeOrigin: true,
            streamer: "WEBRTC"
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let body = Self.buildClaimBody(
            appId: appId,
            deviceID: current.deviceID,
            acceptedSdrHdrMode: current.acceptedSdrHdrMode,
            audioChannels: quality.audioChannels.rawValue
        )
        let bodyData = try JSONSerialization.data(withJSONObject: body)
        req.setValue("\(bodyData.count)", forHTTPHeaderField: "Content-Length")
        req.httpBody = bodyData

        let (data, resp) = try await session.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
        if statusCode == 401 {
            let msg = String(data: data, encoding: .utf8) ?? "Unauthorized"
            throw GFNHTTPAuthError.unauthorized(detail: String(msg.prefix(140)))
        }
        guard statusCode == 200 else {
            let msg = Self.extractErrorDetail(from: data) ?? "HTTP \(statusCode)"
            throw ProviderError.sessionFailed("CloudMatch claim failed: \(msg)")
        }
        return try Self.parseAllocation(
            data: data,
            base: current.streamingBaseURL,
            clientID: current.clientID,
            deviceID: current.deviceID
        )
    }

    public static func buildClaimBody(
        appId: String?,
        deviceID: String,
        acceptedSdrHdrMode: Int,
        audioChannels: Int = 2,
        subSessionId: String = UUID().uuidString,
        timezoneOffsetMs: Int = TimeZone.current.secondsFromGMT() * 1000
    ) -> [String: Any] {
        let surroundInfo: Int = switch audioChannels {
        case 8: (0x63F << 16) | 8
        case 6: (0x3F << 16) | 6
        default: 0
        }
        var requestData: [String: Any] = [
            "audioMode": audioChannels,
            "remoteControllersBitmap": 0,
            "sdrHdrMode": acceptedSdrHdrMode,
            "networkTestSessionId": NSNull(),
            "availableSupportedControllers": [] as [Any],
            "clientVersion": "30.0",
            "deviceHashId": deviceID,
            "internalTitle": NSNull(),
            "clientPlatformName": "windows",
            "metaData": [
                ["key": "SubSessionId", "value": subSessionId],
                ["key": "wssignaling", "value": "1"],
                ["key": "GSStreamerType", "value": "WebRTC"],
                ["key": "networkType", "value": "Unknown"],
                ["key": "ClientImeSupport", "value": "0"],
                ["key": "surroundAudioInfo", "value": "\(audioChannels)"],
            ],
            "surroundAudioInfo": surroundInfo,
            "clientTimezoneOffset": timezoneOffsetMs,
            "clientIdentification": "GFN-PC",
            "parentSessionId": NSNull(),
            "streamerVersion": 1,
            "appLaunchMode": 1,
            "sdkVersion": "1.0",
            "enhancedStreamMode": 1,
            "useOps": true,
            "clientDisplayHdrCapabilities": NSNull(),
            "accountLinked": true,
            "partnerCustomData": "",
            "enablePersistingInGameSettings": true,
            "secureRTSPSupported": false,
            "userAge": 26,
        ]
        if let appId, let appIdInt = Int(appId) {
            requestData["appId"] = appIdInt
        }
        return [
            "action": 2,
            "data": "RESUME",
            "sessionRequestData": requestData,
            "metaData": [] as [Any],
        ]
    }

    public func stopSession(_ allocation: GFNSessionAllocation, token: String) async {
        let hostBase = allocation.serverIP.isEmpty ? allocation.streamingBaseURL : "https://\(allocation.serverIP)"
        let cleanHostBase = hostBase.hasSuffix("/") ? String(hostBase.dropLast()) : hostBase
        guard let url = URL(string: "\(cleanHostBase)/v2/session/\(allocation.sessionId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.timeoutInterval = 5
        for (k, v) in gfnStandardHeaders(
            token: token,
            clientId: allocation.clientID,
            deviceId: allocation.deviceID,
            includeOrigin: false,
            streamer: "WEBRTC"
        ) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        _ = try? await session.data(for: req)
    }

    public static func normalizedRigHost(_ value: String?) -> String? {
        guard let host = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !host.isEmpty,
              !host.hasPrefix(".")
        else { return nil }
        return host
    }

    public static func hostFromResourcePath(_ resourcePath: String?) -> String? {
        guard let resourcePath, !resourcePath.isEmpty, !resourcePath.hasPrefix("/") else { return nil }
        return normalizedRigHost(URL(string: resourcePath)?.host)
    }

    public static func resolveSignalingURL(serverIP: String, resourcePath: String) -> String {
        if resourcePath.hasPrefix("rtsps://") || resourcePath.hasPrefix("rtsp://") {
            let withoutScheme = resourcePath.hasPrefix("rtsps://")
                ? String(resourcePath.dropFirst("rtsps://".count))
                : String(resourcePath.dropFirst("rtsp://".count))
            let host = withoutScheme.components(separatedBy: ":").first?.components(separatedBy: "/").first
            if let validHost = normalizedRigHost(host) {
                return "wss://\(validHost)/nvst/"
            }
        }
        if resourcePath.hasPrefix("wss://") {
            return resourcePath
        }
        guard let cleanServerIP = normalizedRigHost(serverIP) else {
            return ""
        }
        if resourcePath.hasPrefix("/") {
            return "wss://\(cleanServerIP):443\(resourcePath)"
        }
        return "wss://\(cleanServerIP):443/nvst/"
    }

    private static func validateRequestStatus(in root: [String: Any], context: String) throws {
        guard let status = root["requestStatus"] as? [String: Any],
              let code = status["statusCode"] as? Int
        else { return }
        if code != 1 {
            let desc = (status["statusDescription"] as? String) ?? "Unknown CloudMatch error"
            throw ProviderError.sessionFailed("\(context) rejected by NVIDIA (code \(code)): \(desc)")
        }
    }

    private static func extractErrorDetail(from data: Data) -> String? {
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let status = root["requestStatus"] as? [String: Any],
           let desc = status["statusDescription"] as? String,
           !desc.isEmpty
        {
            if let code = status["statusCode"] as? Int {
                return "\(desc) (code \(code))"
            }
            return desc
        }
        guard let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty
        else { return nil }
        return String(raw.prefix(200))
    }

    public static func parseAllocation(data: Data, base: String, clientID: String, deviceID: String) throws -> GFNSessionAllocation {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ProviderError.sessionFailed("Malformed CloudMatch response.")
        }
        try validateRequestStatus(in: root, context: "CloudMatch")
        guard let sessionObj = root["session"] as? [String: Any],
              let sessionId = sessionObj["sessionId"] as? String,
              let status = sessionObj["status"] as? Int
        else {
            throw ProviderError.sessionFailed("Malformed CloudMatch response: missing session payload.")
        }

        let connections = sessionObj["connectionInfo"] as? [[String: Any]] ?? []
        let sigConn = connections.first { ($0["usage"] as? Int) == 14 }
        let mediaConn = connections.first { ($0["usage"] as? Int) == 2 || ($0["usage"] as? Int) == 17 }
        let ctrlInfo = sessionObj["sessionControlInfo"] as? [String: Any]

        let sigHost = normalizedRigHost(extractIP(sigConn?["ip"]))
            ?? hostFromResourcePath(sigConn?["resourcePath"] as? String)
        let ctrlHost = normalizedRigHost(extractIP(ctrlInfo?["ip"]))
        let serverIP = sigHost ?? ctrlHost ?? ""

        let rtspsEndpoints = extractRTSPSEndpoints(connections: connections, fallbackHost: serverIP)
        let resourcePath = sigConn?["resourcePath"] as? String ?? "/nvst/"
        let signalingURL = resolveSignalingURL(serverIP: serverIP, resourcePath: resourcePath)

        var iceConfigs: [GFNIceServerConfig] = []
        if let iceContainer = sessionObj["iceServerConfiguration"] as? [String: Any],
           let rawServers = iceContainer["iceServers"] as? [[String: Any]]
        {
            for entry in rawServers {
                let urls: [String] = if let arr = entry["urls"] as? [String] {
                    arr
                } else if let s = entry["urls"] as? String {
                    [s]
                } else { [] }
                if !urls.isEmpty {
                    iceConfigs.append(GFNIceServerConfig(
                        urls: urls,
                        username: entry["username"] as? String,
                        credential: entry["credential"] as? String
                    ))
                }
            }
        }
        if iceConfigs.isEmpty {
            iceConfigs = [GFNIceServerConfig(urls: ["stun:s1.stun.gamestream.nvidia.com:19308"], username: nil, credential: nil)]
        }

        let queuePos = (sessionObj["queuePosition"] as? Int)
            ?? ((sessionObj["seatSetupInfo"] as? [String: Any])?["queuePosition"] as? Int)
            ?? ((sessionObj["sessionProgress"] as? [String: Any])?["queuePosition"] as? Int)
            ?? ((sessionObj["progressInfo"] as? [String: Any])?["queuePosition"] as? Int)
        let acceptedSdrHdrMode = ((sessionObj["monitorSettings"] as? [[String: Any]])?.first?["sdrHdrMode"] as? Int) ?? 0
        let isInQueue = (queuePos ?? 0) > 0

        return GFNSessionAllocation(
            sessionId: sessionId,
            status: status,
            streamingBaseURL: base,
            serverIP: serverIP,
            signalingURL: signalingURL,
            rtspsEndpoints: rtspsEndpoints,
            gpuType: sessionObj["gpuType"] as? String,
            queuePosition: queuePos,
            acceptedSdrHdrMode: acceptedSdrHdrMode,
            isInQueue: isInQueue,
            iceServers: iceConfigs,
            mediaPort: mediaConn?["port"] as? Int,
            clientID: clientID,
            deviceID: deviceID
        )
    }

    private static func extractRTSPSEndpoints(connections: [[String: Any]], fallbackHost: String) -> [String] {
        var controlTagged: [String] = []
        var fallback: [String] = []
        var seen = Set<String>()
        for entry in connections {
            guard let host = entry["ip"] as? String, !host.isEmpty, host != "0.0.0.0", !host.hasPrefix(".") else { continue }
            let port = (entry["port"] as? Int) ?? 322
            guard port > 0, port < 65536 else { continue }
            let endpoint = "rtsps://\(host):\(port)"
            guard seen.insert(endpoint).inserted else { continue }
            if port == 322 {
                controlTagged.append(endpoint)
            } else {
                fallback.append(endpoint)
            }
        }
        var ordered = controlTagged + fallback
        if !fallbackHost.isEmpty {
            let assumed = "rtsps://\(fallbackHost):322"
            if seen.insert(assumed).inserted {
                ordered.append(assumed)
            }
        }
        return ordered
    }

    private static func extractIP(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let arr = raw as? [String], let first = arr.first, !first.isEmpty { return first }
        if let dict = raw as? [String: Any], let v = dict["value"] { return extractIP(v) }
        if let n = raw as? UInt32 {
            return "\((n >> 24) & 0xFF).\((n >> 16) & 0xFF).\((n >> 8) & 0xFF).\(n & 0xFF)"
        }
        return nil
    }
}
