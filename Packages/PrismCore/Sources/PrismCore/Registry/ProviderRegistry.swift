import Foundation
import Observation

@MainActor
@Observable
public final class ProviderRegistry {
    public private(set) var providers: [any StreamingProvider] = []
    public private(set) var activeProviderID: ProviderID?
    public private(set) var activeCatalogItem: CatalogItem?
    public private(set) var isRestoring = false

    public init(providers: [any StreamingProvider] = []) {
        self.providers = providers
    }

    public func register(_ provider: any StreamingProvider) {
        if let idx = providers.firstIndex(where: { $0.descriptor.id == provider.descriptor.id }) {
            providers[idx] = provider
        } else {
            providers.append(provider)
        }
    }

    public func provider(for id: ProviderID) -> (any StreamingProvider)? {
        providers.first { $0.descriptor.id == id }
    }

    public var readyProviders: [any StreamingProvider] {
        providers.filter { $0.descriptor.maturity == .ready }
    }

    public var roadmapProviders: [any StreamingProvider] {
        providers.filter { $0.descriptor.maturity == .roadmapStub }
    }

    public var activeProvider: (any StreamingProvider)? {
        guard let activeProviderID else { return nil }
        return provider(for: activeProviderID)
    }

    public func restoreAllSessions() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }

        await withTaskGroup(of: Void.self) { group in
            for provider in providers {
                group.addTask {
                    await provider.restoreSession()
                }
            }
        }
    }

    public func startSession(
        providerID: ProviderID,
        item: CatalogItem,
        quality: StreamQualityConfig,
        videoSink: any VideoFrameSink,
        inputSource: any InputEventSource
    ) async throws {
        guard let provider = provider(for: providerID) else {
            throw ProviderError.unsupportedAction("Provider \(providerID.rawValue) is not registered.")
        }
        if let current = activeProvider, current.descriptor.id != providerID {
            await current.stopSession()
        }
        activeProviderID = providerID
        activeCatalogItem = item
        do {
            try await provider.startSession(
                item: item,
                quality: quality,
                videoSink: videoSink,
                inputSource: inputSource
            )
        } catch {
            activeProviderID = nil
            activeCatalogItem = nil
            throw error
        }
    }

    public func stopActiveSession() async {
        if let activeProvider {
            await activeProvider.stopSession()
        }
        activeProviderID = nil
        activeCatalogItem = nil
    }
}
