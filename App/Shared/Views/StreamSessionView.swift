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
                    #if !os(visionOS)
                    controlsBar
                    #endif
                }
                .padding()
                Spacer()
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #elseif os(visionOS)
        .ornament(attachmentAnchor: .scene(.bottom)) {
            controlsBar
                .padding(8)
        }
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
                if m.bitrateMbps > 0 {
                    badge(String(format: "%.1f Mbps", m.bitrateMbps))
                }
                if m.packetLossPercent > 0.05 {
                    badge(String(format: "%.2f%% loss", m.packetLossPercent))
                }
            }
        }
        .padding(12)
        .foregroundStyle(.white)
        .prismGlassCard(cornerRadius: 16)
    }

    private var controlsBar: some View {
        PrismGlassGroup(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    model.showTelemetryHUD.toggle()
                } label: {
                    Image(systemName: "chart.bar.xaxis")
                }
                .prismSecondaryGlassButton()
                .help("Toggle Telemetry HUD")

                #if os(macOS) || os(iOS)
                Button {
                    model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                } label: {
                    Image(systemName: model.inputHub.isPointerLocked ? "cursorarrow.click.2" : "cursorarrow")
                }
                .prismSecondaryGlassButton()
                .help("Toggle Pointer Lock")
                #endif

                Button {
                    model.triggerHapticTest()
                } label: {
                    Image(systemName: "iphone.radiowaves.left.and.right")
                }
                .prismSecondaryGlassButton()
                .help("Pulse Controller Haptics")

                #if os(iOS)
                Button {
                    model.showVirtualGamepad.toggle()
                } label: {
                    Image(systemName: "gamecontroller")
                }
                .prismSecondaryGlassButton()
                #endif

                Button("Disconnect", role: .destructive) {
                    Task { await model.stopActiveStream() }
                }
                .prismProminentGlassButton()
            }
            .padding(8)
            .prismGlassPill()
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.18), in: Capsule())
    }
}
