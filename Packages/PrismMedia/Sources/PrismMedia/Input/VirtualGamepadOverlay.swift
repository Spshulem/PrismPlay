import PrismCore
import SwiftUI

public struct VirtualGamepadOverlay: View {
    public let inputHub: UnifiedInputHub
    @State private var state = GamepadInputState()

    public init(inputHub: UnifiedInputHub) {
        self.inputHub = inputHub
    }

    public var body: some View {
        VStack {
            HStack {
                shoulderButton("LB", flag: .leftShoulder)
                triggerButton("LT", isLeft: true)
                Spacer()
                buttonPill("View", flag: .back)
                buttonPill("Guide", flag: .guide)
                buttonPill("Menu", flag: .start)
                Spacer()
                triggerButton("RT", isLeft: false)
                shoulderButton("RB", flag: .rightShoulder)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            Spacer()

            HStack(alignment: .bottom) {
                VStack(spacing: 16) {
                    VirtualThumbstick(label: "L") { x, y in
                        state.leftStickX = x
                        state.leftStickY = y
                        inputHub.injectVirtualGamepadState(state)
                    }
                    dpadCluster
                }

                Spacer()

                VStack(spacing: 16) {
                    abxyCluster
                    VirtualThumbstick(label: "R") { x, y in
                        state.rightStickX = x
                        state.rightStickY = y
                        inputHub.injectVirtualGamepadState(state)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 22)
        }
        .allowsHitTesting(true)
    }

    private var dpadCluster: some View {
        VStack(spacing: 4) {
            padButton("arrow.up", flag: .dpadUp)
            HStack(spacing: 24) {
                padButton("arrow.left", flag: .dpadLeft)
                padButton("arrow.right", flag: .dpadRight)
            }
            padButton("arrow.down", flag: .dpadDown)
        }
    }

    private var abxyCluster: some View {
        VStack(spacing: 4) {
            faceButton("Y", flag: .north, tint: .yellow)
            HStack(spacing: 24) {
                faceButton("X", flag: .west, tint: .blue)
                faceButton("B", flag: .east, tint: .red)
            }
            faceButton("A", flag: .south, tint: .green)
        }
    }

    private func shoulderButton(_ title: String, flag: GamepadButtonMask) -> some View {
        buttonPill(title, flag: flag)
    }

    private func triggerButton(_ title: String, isLeft: Bool) -> some View {
        Text(title)
            .font(.caption.bold())
            .frame(width: 50, height: 30)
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

    private func buttonPill(_ title: String, flag: GamepadButtonMask) -> some View {
        Text(title)
            .font(.caption.bold())
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(state.buttons.contains(flag) ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.35), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.25), lineWidth: 1))
            .gesture(pressGesture(for: flag))
    }

    private func padButton(_ symbol: String, flag: GamepadButtonMask) -> some View {
        Image(systemName: symbol)
            .font(.caption.bold())
            .frame(width: 34, height: 34)
            .background(state.buttons.contains(flag) ? Color.accentColor.opacity(0.6) : Color.black.opacity(0.35), in: Circle())
            .overlay(Circle().stroke(.white.opacity(0.25), lineWidth: 1))
            .gesture(pressGesture(for: flag))
    }

    private func faceButton(_ title: String, flag: GamepadButtonMask, tint: Color) -> some View {
        Text(title)
            .font(.subheadline.bold())
            .frame(width: 38, height: 38)
            .background(state.buttons.contains(flag) ? tint.opacity(0.75) : Color.black.opacity(0.4), in: Circle())
            .overlay(Circle().stroke(tint.opacity(0.65), lineWidth: 1.5))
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
    let onChange: (Float, Float) -> Void
    @State private var offset: CGSize = .zero
    private let radius: CGFloat = 46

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
