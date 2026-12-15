import AuthenticationServices
import Foundation
#if os(iOS)
import SwiftUI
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

public final class PointerLockHostingController<Content: View>: UIHostingController<Content> {
    public var shouldLockPointer: Bool = false {
        didSet {
            setNeedsUpdateOfPrefersPointerLocked()
        }
    }

    public override var prefersPointerLocked: Bool {
        shouldLockPointer
    }

    public override var prefersHomeIndicatorAutoHidden: Bool {
        true
    }
}
#endif
