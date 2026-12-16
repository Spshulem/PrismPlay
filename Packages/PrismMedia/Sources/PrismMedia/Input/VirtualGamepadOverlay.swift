#if !os(tvOS)
import PrismCore
import SwiftUI

public struct VirtualGamepadOverlay: View {
    public let inputHub: UnifiedInputHub
    public var topClearance: CGFloat?
    public var opacity: Double
    public var scale: Double
    @State private var state = GamepadInputState()

    public init(
        inputHub: UnifiedInputHub,
        topClearance: CGFloat? = nil,
        opacity: Double = 0.72,
        scale: Double = 1.0
    ) {
        self.inputHub = inputHub
        self.topClearance = topClearance
        self.opacity = opacity
        self.scale = scale
    }

    public var body: some View {
        GeometryReader { geo in
            let isNarrow = geo.size.width < 520
            let s = CGFloat(min(max(scale, 0.75), 1.35))
            let stickRadius: CGFloat = (isNarrow ? 36 : 46) * s
            let padButtonSize: CGFloat = (isNarrow ? 28 : 34) * s
            let faceButtonSize: CGFloat = (isNarrow ? 32 : 38) * s
            let spacing: CGFloat = (isNarrow ? 16 : 24) * s
            let topPadding = max(topClearance ?? (isNarrow ? 132 : 76), 16)

            VStack(spacing: 0) {
                HStack(spacing: isNarrow ? 4 : 10) {
                    shoulderButton("LB", flag: .leftShoulder, isNarrow: isNarrow)
                    triggerButton("LT", isLeft: true, isNarrow: isNarrow)
                    Spacer(minLength: 2)
                    buttonPill("View", flag: .back, isNarrow: isNarrow)
                    buttonPill("Guide", flag: .guide, isNarrow: isNarrow)
                    if !isNarrow {
                        buttonPill("Pad", flag: .touchpad, isNarrow: isNarrow)
                    }
                    buttonPill("Menu", flag: .start, isNarrow: isNarrow)
                    Spacer(minLength: 2)
                    triggerButton("RT", isLeft: false, isNarrow: isNarrow)
                    shoulderButton("RB", flag: .rightShoulder, isNarrow: isNarrow)
                }
                .padding(.horizontal, isNarrow ? 10 : 20)
                .padding(.top, topPadding)

                Spacer(minLength: 8)

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(spacing: isNarrow ? 10 : 16) {
                        VirtualThumbstick(label: "L", radius: stickRadius) { x, y in
                            state.leftStickX = x
                            state.leftStickY = y
                            inputHub.injectVirtualGamepadState(state)
                        }
                        dpadCluster(size: padButtonSize, spacing: spacing)
                    }

                    Spacer(minLength: 8)

                    VStack(spacing: isNarrow ? 10 : 16) {
                        abxyCluster(size: faceButtonSize, spacing: spacing)
                        VirtualThumbstick(label: "R", radius: stickRadius) { x, y in
                            state.rightStickX = x
                            state.rightStickY = y
                            inputHub.injectVirtualGamepadState(state)
                        }
                    }
                }
                .padding(.horizontal, isNarrow ? 14 : 24)
                .padding(.bottom, max(16, geo.safeAreaInsets.bottom + 8))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.white)
            .opacity(min(max(opacity, 0.25), 1.0))
        }
        .allowsHitTesting(true)
    }

    private func dpadCluster(size: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: 4) {
            padButton("arrow.up", flag: .dpadUp, size: size)
            HStack(spacing: spacing) {
                padButton("arrow.left", flag: .dpadLeft, size: size)
                padButton("arrow.right", flag: .dpadRight, size: size)
            }
            padButton("arrow.down", flag: .dpadDown, size: size)
        }
    }

    private func abxyCluster(size: CGFloat, spacing: CGFloat) -> some View {
        VStack(spacing: 4) {
            faceButton("Y", flag: .north, tint: .yellow, size: size)
            HStack(spacing: spacing) {
                faceButton("X", flag: .west, tint: .blue, size: size)
                faceButton("B", flag: .east, tint: .red, size: size)
            }
            faceButton("A", flag: .south, tint: .green, size: size)
        }
    }

    private func shoulderButton(_ title: String, flag: GamepadButtonMask, isNarrow: Bool) -> some View {
        buttonPill(title, flag: flag, isNarrow: isNarrow)
    }

    private func triggerButton(_ title: String, isLeft: Bool, isNarrow: Bool) -> some View {
        Text(title)
            .font(.caption.bold())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(width: isNarrow ? 38 : 50, height: isNarrow ? 28 : 30)
            .background(.ultraThinMaterial, in: Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if isLeft { state.leftTrigger = 1 } else { state.rightTrigger = 1 }
                        inputHub.injectVirtualGamepadState(state)
                    }
                    .onEnded { _ in
                        if isLeft { state.leftTrigger = 0 } else { state.rightTrigger = 0 }
                        inputHub.injectVirtualGamepadState(state)
                    }
            )
    }

    private func buttonPill(_ title: String, flag: GamepadButtonMask, isNarrow: Bool) -> some View {
        Text(title)
            .font(.caption.bold())
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, isNarrow ? 7 : 10)
            .padding(.vertical, 6)
            .background(state.buttons.contains(flag) ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.42), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
            .contentShape(Capsule())
            .gesture(pressGesture(for: flag))
    }

    private func padButton(_ symbol: String, flag: GamepadButtonMask, size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.caption.bold())
            .frame(width: size, height: size)
            .background(state.buttons.contains(flag) ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.42), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
            .contentShape(Circle())
            .gesture(pressGesture(for: flag))
    }

    private func faceButton(_ title: String, flag: GamepadButtonMask, tint: Color, size: CGFloat) -> some View {
        Text(title)
            .font(.subheadline.bold())
            .frame(width: size, height: size)
            .background(state.buttons.contains(flag) ? tint.opacity(0.75) : Color.black.opacity(0.45), in: Circle())
            .overlay(Circle().stroke(tint.opacity(0.65), lineWidth: 1.5))
            .contentShape(Circle())
            .gesture(pressGesture(for: flag))
    }

    private func pressGesture(for flag: GamepadButtonMask) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if !state.buttons.contains(flag) {
                    state.buttons.insert(flag)
                    inputHub.injectVirtualGamepadState(state)
                }
            }
            .onEnded { _ in
                state.buttons.remove(flag)
                inputHub.injectVirtualGamepadState(state)
            }
    }
}

private struct VirtualThumbstick: View {
    let label: String
    let radius: CGFloat
    let onChange: (Float, Float) -> Void
    @State private var offset: CGSize = .zero

    var body: some View {
        ZStack {
            Circle()
                .fill(.black.opacity(0.32))
                .frame(width: radius * 2, height: radius * 2)
                .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1.5))

            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 42, height: 42)
                .overlay(Text(label).font(.caption2.bold()).foregroundStyle(.secondary))
                .offset(offset)
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let dist = hypot(dx, dy)
                    let clamped = dist > radius ? radius / dist : 1
                    let nx = dx * clamped
                    let ny = dy * clamped
                    offset = CGSize(width: nx, height: ny)
                    onChange(Float(nx / radius), Float(-ny / radius))
                }
                .onEnded { _ in
                    offset = .zero
                    onChange(0, 0)
                }
        )
    }
}
#endif
