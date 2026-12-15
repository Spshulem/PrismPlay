import Foundation
import Observation
import PrismCore

@Observable
public final class CleanRoomStubProvider: StreamingProvider, @unchecked Sendable {
    public let descriptor: ProviderDescriptor
    @MainActor public var authState: ProviderAuthState = .signedOut
    @MainActor public var sessionState: StreamSessionState = .idle
    @MainActor public var latestMetrics = StreamMetrics()

    private let roadmapDetails: String

    public init(descriptor: ProviderDescriptor, roadmapDetails: String) {
        self.descriptor = descriptor
        self.roadmapDetails = roadmapDetails
    }

    public func restoreSession() async {}

    public func signInInteractive(authenticate: @escaping InteractiveAuthCallback) async throws {
        throw ProviderError.roadmapStub(
            providerName: descriptor.displayName,
            milestone: descriptor.roadmapMilestone ?? "Upcoming Milestone",
            details: roadmapDetails
        )
    }

    public func startDeviceCodeSignIn() async throws -> DeviceCodePromptInfo {
        throw ProviderError.roadmapStub(
            providerName: descriptor.displayName,
            milestone: descriptor.roadmapMilestone ?? "Upcoming Milestone",
            details: roadmapDetails
        )
    }

    public func completeDeviceCodeSignIn(prompt: DeviceCodePromptInfo) async throws {}

    public func signOut() async {
        await MainActor.run { authState = .signedOut }
    }

    public func fetchCatalog(query: String?) async throws -> [CatalogItem] {
        []
    }

    public func startSession(
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        throw ProviderError.roadmapStub(
            providerName: descriptor.displayName,
            milestone: descriptor.roadmapMilestone ?? "Upcoming Milestone",
            details: roadmapDetails
        )
    }

    public func stopSession() async {
        await MainActor.run { sessionState = .idle }
    }
}

public enum CleanRoomStubCatalog {
    public static func allStubs() -> [CleanRoomStubProvider] {
        [
            CleanRoomStubProvider(
                descriptor: ProviderDescriptor(
                    id: .playStationRemote,
                    displayName: "Remote Console (PS)",
                    shortTag: "Milestone 3 · MIT",
                    subtitle: "Clean-room MIT PS4/PS5 LAN & WAN Remote Play client",
                    sfSymbolName: "gamecontroller",
                    accentHex: 0x006FCD,
                    maturity: .roadmapStub,
                    supportsConsoleTargets: true,
                    supportsHDR10Bit: true,
                    maxResolutionLabel: "1080p HDR",
                    roadmapMilestone: "Milestone 3"
                ),
                roadmapDetails: "Clean-room MIT UDP H.265/HEVC + DualSense HID transport (zero AGPL code) for App Store compliance."
            ),
            CleanRoomStubProvider(
                descriptor: ProviderDescriptor(
                    id: .playStationCloud,
                    displayName: "Console Cloud (PS+)",
                    shortTag: "Milestone 3 · MIT",
                    subtitle: "Clean-room MIT PlayStation Plus cloud allocation & stream",
                    sfSymbolName: "cloud.fill",
                    accentHex: 0x00439C,
                    maturity: .roadmapStub,
                    supportsHDR10Bit: true,
                    maxResolutionLabel: "4K HDR",
                    roadmapMilestone: "Milestone 3"
                ),
                roadmapDetails: "Clean-room MIT PSN OAuth + cloud blade signaling client (zero AGPL code)."
            ),
            CleanRoomStubProvider(
                descriptor: ProviderDescriptor(
                    id: .boosteroid,
                    displayName: "PC Cloud (Boosteroid)",
                    shortTag: "Milestone 2 · Apache-2.0",
                    subtitle: "Native Swift port of Apache-2.0 OpenStroid WebRTC protocol",
                    sfSymbolName: "cpu.fill",
                    accentHex: 0x2B7DE9,
                    maturity: .roadmapStub,
                    supportsHDR10Bit: false,
                    supports120Hz: true,
                    maxResolutionLabel: "4K 120Hz",
                    roadmapMilestone: "Milestone 2"
                ),
                roadmapDetails: "Native Swift port of Apache-2.0 OpenStroid auth, session broker, and WebRTC data channels."
            ),
            CleanRoomStubProvider(
                descriptor: ProviderDescriptor(
                    id: .amazonLuna,
                    displayName: "Cloud Stream (Luna)",
                    shortTag: "Milestone 3 · MIT",
                    subtitle: "Clean-room MIT WebRTC client for Amazon Luna",
                    sfSymbolName: "moon.stars.fill",
                    accentHex: 0x9146FF,
                    maturity: .roadmapStub,
                    maxResolutionLabel: "1080p 60Hz",
                    roadmapMilestone: "Milestone 3"
                ),
                roadmapDetails: "Clean-room MIT Amazon OAuth & WebRTC SDP/input bridge (zero GPL code)."
            ),
            CleanRoomStubProvider(
                descriptor: ProviderDescriptor(
                    id: .moonlight,
                    displayName: "Local PC (Sunshine)",
                    shortTag: "Milestone 2 · MIT",
                    subtitle: "Clean-room MIT RTSP/ENet/RTP client for Sunshine & Apollo",
                    sfSymbolName: "desktopcomputer",
                    accentHex: 0xF59E0B,
                    maturity: .roadmapStub,
                    supportsConsoleTargets: true,
                    supportsHDR10Bit: true,
                    supports120Hz: true,
                    maxResolutionLabel: "5K 120Hz HDR",
                    roadmapMilestone: "Milestone 2"
                ),
                roadmapDetails: "Clean-room MIT GameStream/Sunshine client written from scratch (zero GPL moonlight-common-c code)."
            ),
        ]
    }
}
