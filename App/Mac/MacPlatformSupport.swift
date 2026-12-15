import AuthenticationServices
import Foundation
#if os(macOS)
import AppKit

@MainActor
public final class PlatformAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    public static let shared = PlatformAuthAnchor()

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.windows.first ?? ASPresentationAnchor()
    }
}
#endif
