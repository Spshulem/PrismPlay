import AuthenticationServices
import Foundation
#if os(visionOS)
import PrismCore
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

@MainActor
public enum VisionSpatialWindowController {
    public static func applyWindowPreset(_ preset: VisionWindowPreset) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let streamScene = scenes.first { $0.title == "Cinema Stream" }
            ?? scenes.first { $0.windows.contains(where: \.isKeyWindow) }
            ?? scenes.first
        guard let streamScene else { return }

        let size = preset.sizePoints
        let prefs = UIWindowScene.GeometryPreferences.Vision(
            size: CGSize(width: size.width, height: size.height),
            resizingRestrictions: .uniform
        )
        streamScene.requestGeometryUpdate(prefs) { _ in }
    }
}

extension VisionSurroundingsDimming {
    var surroundingsEffect: SurroundingsEffect? {
        switch self {
        case .off: nil
        case .semiDark: .semiDark
        case .dark: .dark
        case .ultraDark: .ultraDark
        }
    }
}
#endif
