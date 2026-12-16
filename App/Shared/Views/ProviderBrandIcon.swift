import PrismCore
import SwiftUI

/// Color-coded vector brand badge for each streaming service and console host.
public struct ProviderBrandIcon: View {
    public let providerID: ProviderID
    public let size: CGFloat

    public init(providerID: ProviderID, size: CGFloat = 40) {
        self.providerID = providerID
        self.size = size
    }

    public var body: some View {
        let palette = Self.palette(for: providerID)
        let corner = size * 0.26

        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [palette.top, palette.bottom],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            foregroundGlyph
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.32), .white.opacity(0.06)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: max(0.75, size * 0.025)
                )
        }
        .shadow(color: palette.bottom.opacity(0.28), radius: size * 0.14, y: size * 0.06)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var foregroundGlyph: some View {
        let isCompact = size <= 26

        switch providerID {
        case .geforceNow:
            if isCompact {
                HStack(spacing: 0.5) {
                    Text("G")
                        .font(.system(size: size * 0.48, weight: .black, design: .rounded))
                    Image(systemName: "bolt.fill")
                        .font(.system(size: size * 0.28, weight: .bold))
                }
            } else {
                VStack(spacing: size * 0.02) {
                    Text("GFN")
                        .font(.system(size: size * 0.34, weight: .black, design: .rounded))
                        .tracking(-0.3)
                    Capsule()
                        .fill(.white.opacity(0.85))
                        .frame(width: size * 0.46, height: max(2, size * 0.06))
                }
            }

        case .xboxCloud:
            if isCompact {
                Text("X")
                    .font(.system(size: size * 0.52, weight: .black, design: .rounded))
            } else {
                VStack(spacing: size * 0.01) {
                    Text("X")
                        .font(.system(size: size * 0.42, weight: .black, design: .rounded))
                    Text("CLOUD")
                        .font(.system(size: size * 0.17, weight: .heavy, design: .rounded))
                        .tracking(0.3)
                        .opacity(0.92)
                }
            }

        case .xboxRemote:
            ZStack {
                Text("X")
                    .font(.system(size: size * 0.50, weight: .black, design: .rounded))
                    .offset(y: isCompact ? 0 : -size * 0.04)
                if !isCompact {
                    Capsule()
                        .fill(.white.opacity(0.88))
                        .frame(width: size * 0.38, height: max(2, size * 0.06))
                        .offset(y: size * 0.26)
                }
            }

        case .playStationRemote:
            VStack(spacing: isCompact ? 0 : size * 0.03) {
                Text("PS")
                    .font(.system(size: size * (isCompact ? 0.44 : 0.42), weight: .black, design: .rounded))
                    .tracking(-0.4)
                if size >= 34 {
                    HStack(spacing: size * 0.05) {
                        Image(systemName: "triangle.fill")
                        Image(systemName: "circle.fill")
                        Image(systemName: "xmark")
                        Image(systemName: "square.fill")
                    }
                    .font(.system(size: size * 0.11, weight: .bold))
                    .opacity(0.88)
                }
            }

        case .playStationCloud:
            Text("PS+")
                .font(.system(size: size * (isCompact ? 0.36 : 0.37), weight: .black, design: .rounded))
                .tracking(-0.5)

        case .boosteroid:
            ZStack {
                Text("B")
                    .font(.system(size: size * 0.52, weight: .black, design: .rounded))
                    .offset(x: isCompact ? 0 : -size * 0.05, y: isCompact ? 0 : size * 0.03)
                if !isCompact {
                    Image(systemName: "bolt.fill")
                        .font(.system(size: size * 0.20, weight: .bold))
                        .offset(x: size * 0.24, y: -size * 0.24)
                        .opacity(0.92)
                }
            }

        case .moonlight:
            Image(systemName: "moon.stars.fill")
                .font(.system(size: size * 0.46, weight: .semibold))

        case .amazonLuna:
            if isCompact {
                Text("L")
                    .font(.system(size: size * 0.52, weight: .black, design: .rounded))
            } else {
                VStack(spacing: size * 0.01) {
                    Image(systemName: "moon.fill")
                        .font(.system(size: size * 0.28, weight: .bold))
                        .rotationEffect(.degrees(-25))
                    Text("LUNA")
                        .font(.system(size: size * 0.20, weight: .heavy, design: .rounded))
                        .tracking(0.4)
                }
            }
        }
    }

    private static func palette(for providerID: ProviderID) -> (top: Color, bottom: Color) {
        switch providerID {
        case .geforceNow:
            (Color(hex: 0x84CC16), Color(hex: 0x3F7A00))
        case .xboxCloud:
            (Color(hex: 0x169C16), Color(hex: 0x0A5A0A))
        case .xboxRemote:
            (Color(hex: 0x15803D), Color(hex: 0x0D5428))
        case .playStationRemote:
            (Color(hex: 0x0070D1), Color(hex: 0x003791))
        case .playStationCloud:
            (Color(hex: 0x0095F6), Color(hex: 0x005BB5))
        case .boosteroid:
            (Color(hex: 0x3B82F6), Color(hex: 0x1D4ED8))
        case .moonlight:
            (Color(hex: 0x7C73FF), Color(hex: 0x4338CA))
        case .amazonLuna:
            (Color(hex: 0xA855F7), Color(hex: 0x6B21A8))
        }
    }
}
