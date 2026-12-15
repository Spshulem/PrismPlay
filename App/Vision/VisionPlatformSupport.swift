import AuthenticationServices
import Foundation
#if os(visionOS)
import UIKit

@MainActor
public final class PlatformAuthAnchor: NSObject, ASWebAuthenticationPresentationContextProviding {
    public static let shared = PlatformAuthAnchor()

    public func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow)
            ?? scenes.first?.windows.first
            ?? ASPresentationAnchor()
    }
}
#endif
