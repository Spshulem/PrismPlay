import Foundation
import PrismCore

public nonisolated func gfnStandardHeaders(
    token: String,
    clientId: String,
    deviceId: String,
    includeOrigin: Bool = true
) -> [String: String] {
    var h: [String: String] = [
        "User-Agent": GFNEndpoints.userAgent,
        "Authorization": "GFNJWT \(token)",
        "Accept": "application/json",
        "Content-Type": "application/json",
        "nv-browser-type": "CHROME",
        "nv-client-id": clientId,
        "nv-client-streamer": "NVIDIA-CLASSIC",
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
    public let gpuType: String?
    public let queuePosition: Int?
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
                images { GAME_BOX_ART HERO_IMAGE }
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
                images { GAME_BOX_ART HERO_IMAGE }
                variants { id appStore gfn { status } }
            }
        }
    }
    """

    public func fetchCatalog(token: String, query: String?) async throws -> [CatalogItem] {
        let trimmed = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let isSearch = !trimmed.isEmpty
        var variables: [String: Any] = [
            "vpcId": "GFN-PC",
            "locale": "en_US",
            "sortString": "POPULARITY_DESC",
            "fetchCount": 60,
            "cursor": "",
            "filters": [:] as [String: Any],
        ]
        if isSearch {
            variables["searchString"] = trimmed
        }
        let body: [String: Any] = [
            "query": isSearch ? Self.searchQuery : Self.browseQuery,
            "variables": variables,
        ]
        var req = URLRequest(url: URL(string: GFNEndpoints.graphqlEndpoint)!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("GFNJWT \(token)", forHTTPHeaderField: "Authorization")
        req.setValue(GFNEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(GFNEndpoints.gfnClientID, forHTTPHeaderField: "nv-client-id")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.networkError("Catalog request failed (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)).")
        }

        struct GraphQLResp: Decodable {
            struct AppsData: Decodable {
                struct Apps: Decodable {
                    struct Item: Decodable {
                        struct Images: Decodable {
                            let GAME_BOX_ART: String?
                            let HERO_IMAGE: String?
                        }
                        struct Variant: Decodable {
                            let id: String?
                            let appStore: String?
                        }
                        let id: String?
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

        let decoded = try JSONDecoder().decode(GraphQLResp.self, from: data)
        let items = decoded.data?.apps?.items ?? []
        return items.compactMap { entry in
            guard let id = entry.id, let title = entry.title else { return nil }
            let store = entry.variants?.first?.appStore
            let art = (entry.images?.GAME_BOX_ART ?? entry.images?.HERO_IMAGE).flatMap(URL.init(string:))
            return CatalogItem(
                id: id,
                providerID: .geforceNow,
                title: title,
                subtitle: store ?? "Cloud PC",
                artworkURL: art,
                storefront: store,
                supportsHDR: true,
                supports120Hz: true
            )
        }
    }
}

public actor GFNCloudMatchClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func createSession(
        appId: String,
        title: String,
        token: String,
        streamingBaseURL: String,
        quality: StreamQualityConfig
    ) async throws -> GFNSessionAllocation {
        let base = streamingBaseURL.hasSuffix("/") ? String(streamingBaseURL.dropLast()) : streamingBaseURL
        let clientID = UUID().uuidString
        let deviceID = GFNAuthClient.stableDeviceId()
        let dims = quality.resolution.dimensions
        let hdrEnabled = quality.colorMode.prefersHDR ? 1 : 0
        let bitDepth = quality.colorMode.bitDepth >= 10 ? 1 : 0
        let chroma = quality.chromaSubsampling == .yuv444 ? 1 : 0
        let channels = quality.audioChannels.rawValue
        let surroundInfo: Int = switch channels {
        case 8: (0x63F << 16) | 8
        case 6: (0x3F << 16) | 6
        default: 0
        }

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
                    ["key": "GSStreamerType", "value": "WebRTC"],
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
                "secureRTSPSupported": false,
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

        var comps = URLComponents(string: "\(base)/v2/session")!
        comps.queryItems = [
            URLQueryItem(name: "keyboardLayout", value: "en-US"),
            URLQueryItem(name: "languageCode", value: "en_US"),
        ]
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        for (k, v) in gfnStandardHeaders(token: token, clientId: clientID, deviceId: deviceID, includeOrigin: true) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, resp) = try await session.data(for: req)
        let statusCode = (resp as? HTTPURLResponse)?.statusCode ?? -1
        guard statusCode == 200 else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(statusCode)"
            throw ProviderError.sessionFailed("CloudMatch session creation failed: \(msg)")
        }
        return try parseAllocation(data: data, base: base, clientID: clientID, deviceID: deviceID)
    }

    public func pollSession(_ current: GFNSessionAllocation, token: String) async throws -> GFNSessionAllocation {
        let hostBase = current.serverIP.isEmpty ? current.streamingBaseURL : "https://\(current.serverIP)"
        var req = URLRequest(url: URL(string: "\(hostBase)/v2/session/\(current.sessionId)")!)
        for (k, v) in gfnStandardHeaders(token: token, clientId: current.clientID, deviceId: current.deviceID, includeOrigin: false) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        let (data, resp) = try await session.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            throw ProviderError.sessionFailed("CloudMatch poll failed (HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)).")
        }
        return try parseAllocation(data: data, base: current.streamingBaseURL, clientID: current.clientID, deviceID: current.deviceID)
    }

    public func stopSession(_ allocation: GFNSessionAllocation, token: String) async {
        let hostBase = allocation.serverIP.isEmpty ? allocation.streamingBaseURL : "https://\(allocation.serverIP)"
        guard let url = URL(string: "\(hostBase)/v2/session/\(allocation.sessionId)") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        req.timeoutInterval = 5
        for (k, v) in gfnStandardHeaders(token: token, clientId: allocation.clientID, deviceId: allocation.deviceID, includeOrigin: false) {
            req.setValue(v, forHTTPHeaderField: k)
        }
        _ = try? await session.data(for: req)
    }

    private func parseAllocation(data: Data, base: String, clientID: String, deviceID: String) throws -> GFNSessionAllocation {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionObj = root["session"] as? [String: Any],
              let sessionId = sessionObj["sessionId"] as? String,
              let status = sessionObj["status"] as? Int
        else {
            throw ProviderError.sessionFailed("Malformed CloudMatch response.")
        }

        let connections = sessionObj["connectionInfo"] as? [[String: Any]] ?? []
        let sigConn = connections.first { ($0["usage"] as? Int) == 14 }
        let mediaConn = connections.first { ($0["usage"] as? Int) == 2 || ($0["usage"] as? Int) == 17 }
        let ctrlInfo = sessionObj["sessionControlInfo"] as? [String: Any]

        let serverIP = extractIP(sigConn?["ip"]) ?? extractIP(ctrlInfo?["ip"]) ?? ""
        let resourcePath = sigConn?["resourcePath"] as? String ?? "/nvst/"
        let signalingURL: String = if resourcePath.hasPrefix("wss://") {
            resourcePath
        } else if resourcePath.hasPrefix("/") && !serverIP.isEmpty {
            "wss://\(serverIP):443\(resourcePath)"
        } else if !serverIP.isEmpty {
            "wss://\(serverIP):443/nvst/"
        } else {
            ""
        }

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

        return GFNSessionAllocation(
            sessionId: sessionId,
            status: status,
            streamingBaseURL: base,
            serverIP: serverIP,
            signalingURL: signalingURL,
            gpuType: sessionObj["gpuType"] as? String,
            queuePosition: queuePos,
            iceServers: iceConfigs,
            mediaPort: mediaConn?["port"] as? Int,
            clientID: clientID,
            deviceID: deviceID
        )
    }

    private func extractIP(_ raw: Any?) -> String? {
        if let s = raw as? String, !s.isEmpty { return s }
        if let arr = raw as? [String], let first = arr.first, !first.isEmpty { return first }
        if let dict = raw as? [String: Any], let v = dict["value"] { return extractIP(v) }
        if let n = raw as? UInt32 {
            return "\((n >> 24) & 0xFF).\((n >> 16) & 0xFF).\((n >> 8) & 0xFF).\(n & 0xFF)"
        }
        return nil
    }
}
