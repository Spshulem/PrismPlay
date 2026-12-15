import PrismCore
import PrismMedia
import SwiftUI

public struct StreamSessionView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let renderer = model.renderer {
                PrismVideoSurface(renderer: renderer, targetFPS: model.qualityConfig.frameRate.rawValue)
                    .ignoresSafeArea()
            } else {
                ContentUnavailableView("Metal Renderer Unavailable", systemImage: "exclamationmark.triangle")
            }

            #if os(iOS)
            if model.showVirtualGamepad {
                VirtualGamepadOverlay(inputHub: model.inputHub)
            }
            #endif

            VStack {
                HStack(alignment: .top) {
                    if model.showTelemetryHUD {
                        telemetryHUD
                    }
                    Spacer()
                    controlsBar
                }
                .padding()
                Spacer()
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #endif
    }

    private var telemetryHUD: some View {
        let m = model.liveMetrics
        let statusText = model.isSelfTestActive
            ? "Metal 120Hz EDR Self-Test"
            : (model.registry.activeProvider?.sessionState.displayText ?? "Streaming")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(.green).frame(width: 8, height: 8)
                Text(statusText)
                    .font(.caption.bold())
            }
            Text("\(m.width)×\(m.height) · \(Int(m.fps.rounded()))/\(m.targetFPS) FPS · \(m.codecName)")
                .font(.caption2.monospacedDigit())
            HStack(spacing: 6) {
                badge(m.is10Bit ? "10-bit" : "8-bit")
                if m.isHDR { badge("HDR10 EDR") }
                if m.isMetalFXActive { badge("MetalFX") }
                if m.rttMs > 0 {
                    badge(String(format: "%.1f ms RTT", m.rttMs))
                }
            }
        }
        .padding(12)
        .foregroundStyle(.white)
        .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 12))
    }

    private var controlsBar: some View {
        HStack(spacing: 10) {
            Button {
                model.showTelemetryHUD.toggle()
            } label: {
                Image(systemName: "chart.bar.xaxis")
            }
            .buttonStyle(.bordered)
            .help("Toggle Telemetry HUD")

            #if os(macOS) || os(iOS)
            Button {
                model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
            } label: {
                Image(systemName: model.inputHub.isPointerLocked ? "cursorarrow.click.2" : "cursorarrow")
            }
            .buttonStyle(.bordered)
            .help("Toggle Pointer Lock")
            #endif

            Button {
                model.triggerHapticTest()
            } label: {
                Image(systemName: "iphone.radiowaves.left.and.right")
            }
            .buttonStyle(.bordered)
            .help("Pulse Controller Haptics")

            #if os(iOS)
            Button {
                model.showVirtualGamepad.toggle()
            } label: {
                Image(systemName: "gamecontroller")
            }
            .buttonStyle(.bordered)
            #endif

            Button("Disconnect", role: .destructive) {
                Task { await model.stopActiveStream() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(8)
        .background(.ultraThinMaterial, in: Capsule())
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.18), in: Capsule())
    }
}
