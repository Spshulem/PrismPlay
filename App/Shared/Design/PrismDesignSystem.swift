import PrismCore
import SwiftUI
#if os(macOS)
import AppKit
#endif

public struct PrismGlassSurfaceModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let tint: Color?
    let interactive: Bool
    let isDesktopCard: Bool

    public func body(content: Content) -> some View {
        #if os(visionOS)
        content
            .background(.regularMaterial, in: shape)
            .glassBackgroundEffect(in: shape)
            .background {
                if let tint {
                    shape.fill(tint.opacity(0.08))
                }
            }
        #elseif os(tvOS)
        content
            .background(.regularMaterial, in: shape)
            .overlay {
                shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
            }
            .background {
                if let tint {
                    shape.fill(tint.opacity(0.08))
                }
            }
        #elseif os(macOS)
        if isDesktopCard {
            content
                .background {
                    shape
                        .fill(Color(nsColor: .controlBackgroundColor).opacity(0.62))
                        .overlay {
                            if let tint {
                                shape.fill(tint.opacity(0.06))
                            }
                        }
                }
                .overlay {
                    shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                }
        } else if #available(macOS 26.0, *) {
            content
                .glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape
                )
                .background {
                    if let tint {
                        shape.fill(tint.opacity(0.08))
                    }
                }
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                }
                .background {
                    if let tint {
                        shape.fill(tint.opacity(0.08))
                    }
                }
        }
        #else
        if #available(iOS 26.0, *) {
            content
                .glassEffect(
                    interactive ? .regular.interactive() : .regular,
                    in: shape
                )
                .background {
                    if let tint {
                        shape.fill(tint.opacity(0.08))
                    }
                }
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay {
                    shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.75)
                }
                .background {
                    if let tint {
                        shape.fill(tint.opacity(0.08))
                    }
                }
        }
        #endif
    }
}

public extension View {
    func prismGlassCard(cornerRadius: CGFloat = 18, tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(
            PrismGlassSurfaceModifier(
                shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous),
                tint: tint,
                interactive: interactive,
                isDesktopCard: true
            )
        )
    }

    func prismGlassPill(tint: Color? = nil, interactive: Bool = false) -> some View {
        modifier(
            PrismGlassSurfaceModifier(
                shape: Capsule(),
                tint: tint,
                interactive: interactive,
                isDesktopCard: false
            )
        )
    }

    @ViewBuilder
    func prismDesktopHoverHighlight(cornerRadius: CGFloat = 12) -> some View {
        #if os(macOS)
        modifier(PrismDesktopHoverHighlightModifier(cornerRadius: cornerRadius))
        #else
        self
        #endif
    }

    @ViewBuilder
    func prismProminentGlassButton() -> some View {
        #if os(visionOS) || os(tvOS)
        self.buttonStyle(.borderedProminent)
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glassProminent)
        } else {
            self.buttonStyle(.borderedProminent)
        }
        #endif
    }

    @ViewBuilder
    func prismSecondaryGlassButton() -> some View {
        #if os(visionOS) || os(tvOS)
        self.buttonStyle(.bordered)
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            self.buttonStyle(.glass)
        } else {
            self.buttonStyle(.bordered)
        }
        #endif
    }
}

public struct PrismGlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    public init(spacing: CGFloat = 10, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        #if os(visionOS) || os(tvOS)
        content
        #else
        if #available(iOS 26.0, macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content
            }
        } else {
            content
        }
        #endif
    }
}

public struct PrismStatusBadge: View {
    public let text: String
    public let systemImage: String?
    public let tint: Color

    public init(_ text: String, systemImage: String? = nil, tint: Color = .accentColor) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage)
                    .imageScale(.small)
            }
            Text(text)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint == .accentColor ? Color.primary : tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(tint.opacity(0.14), in: Capsule())
    }
}

#if os(macOS)
private struct PrismDesktopHoverHighlightModifier: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovered = false

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .overlay {
                if isHovered {
                    shape
                        .fill(Color.accentColor.opacity(0.08))
                        .overlay {
                            shape.strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
                        }
                        .allowsHitTesting(false)
                }
            }
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovered = hovering
                }
            }
    }
}
#endif
