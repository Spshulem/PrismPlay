import PrismCore
import PrismMedia
import SwiftUI

public struct StreamSessionView: View {
    @Bindable var model: AppViewModel
    @State private var topOverlayHeight: CGFloat = 120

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

            #if DEBUG && os(macOS)
            if ProcessInfo.processInfo.arguments.contains("-qa-capture") && model.isSelfTestActive {
                qaMacSelfTestBackdrop
                    .ignoresSafeArea()
            }
            #endif

            #if os(iOS)
            if !model.showVirtualGamepad && !model.isSelfTestActive {
                TouchTrackpadSurface(inputHub: model.inputHub)
                    .ignoresSafeArea()
            }
            if model.showVirtualGamepad {
                VirtualGamepadOverlay(inputHub: model.inputHub, topClearance: topOverlayHeight + 12)
            }
            #endif

            if !model.isSelfTestActive {
                sessionStatusOverlay
            }

            VStack {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 12) {
                        if model.showTelemetryHUD {
                            telemetryHUD
                        }
                        Spacer(minLength: 8)
                        #if !os(visionOS)
                        controlsBar
                        #endif
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        #if !os(visionOS)
                        controlsBar
                        #endif
                        if model.showTelemetryHUD {
                            telemetryHUD
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if abs(topOverlayHeight - newHeight) > 1 {
                        topOverlayHeight = newHeight
                    }
                }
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

    @ViewBuilder
    private var sessionStatusOverlay: some View {
        let providerState = model.registry.activeProvider?.sessionState
        let failedMessage: String? = if let err = model.streamErrorMessage, !err.isEmpty {
            err
        } else if case let .failed(msg) = providerState {
            msg
        } else {
            nil
        }

        if let err = failedMessage {
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.orange)

                Text(model.activeStreamItem?.title ?? "Stream Failed")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(err)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)

                VStack(spacing: 10) {
                    if model.activeStreamProviderID != nil && model.activeStreamItem != nil {
                        Button {
                            Task { await model.retryActiveStream() }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .prismProminentGlassButton()

                        if model.qualityConfig.resolution != .p1080
                            || model.qualityConfig.frameRate != .fps60
                            || model.qualityConfig.colorMode != .sdr8Bit
                            || model.qualityConfig.transportPreference != .webrtc
                        {
                            Button {
                                Task { await model.retryActiveStreamSafeProfile() }
                            } label: {
                                Label("Try 1080p 60Hz SDR (WebRTC)", systemImage: "dial.low")
                                    .frame(maxWidth: .infinity)
                            }
                            .prismSecondaryGlassButton()
                        }
                    }

                    Button("Close", role: .destructive) {
                        Task { await model.stopActiveStream() }
                    }
                    .prismSecondaryGlassButton()
                }
            }
            .padding(24)
            .frame(maxWidth: 460)
            .foregroundStyle(.white)
            .prismGlassCard(cornerRadius: 22)
            .padding(24)
        } else if providerState != .streaming {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)

                Text(model.activeStreamItem?.title ?? "Starting Stream…")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(providerState?.displayText ?? "Initializing session…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                badge("\(model.qualityConfig.effectiveResolutionSummary) · \(model.qualityConfig.frameRate.displayName) · \(model.qualityConfig.effectiveBitDepth)-bit")

                Button("Cancel", role: .cancel) {
                    Task { await model.stopActiveStream() }
                }
                .prismSecondaryGlassButton()
                .padding(.top, 4)
            }
            .padding(24)
            .frame(maxWidth: 420)
            .foregroundStyle(.white)
            .prismGlassCard(cornerRadius: 22)
            .padding(24)
        }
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
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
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

    #if DEBUG && os(macOS)
    private var qaMacSelfTestBackdrop: some View {
        GeometryReader { geo in
            let bandH = geo.size.height / 3.0
            VStack(spacing: 0) {
                Canvas { ctx, size in
                    ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(red: 0.08, green: 0.11, blue: 0.16)))
                    var x: CGFloat = 0
                    while x < size.width {
                        ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.08)))
                        x += 12
                    }
                    let beamX = size.width * 0.56
                    ctx.fill(
                        Path(CGRect(x: beamX - 24, y: 0, width: 48, height: size.height)),
                        with: .linearGradient(
                            Gradient(colors: [.clear, .cyan.opacity(0.95), .clear]),
                            startPoint: CGPoint(x: beamX - 24, y: 0),
                            endPoint: CGPoint(x: beamX + 24, y: 0)
                        )
                    )
                }
                .frame(height: bandH)

                LinearGradient(
                    colors: [Color(red: 0.02, green: 0.06, blue: 0.14), Color(red: 0.0, green: 0.85, blue: 0.94)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(height: bandH)

                HStack(spacing: 0) {
                    Color(red: 0.16, green: 0.48, blue: 0.54)
                    Color(red: 0.28, green: 0.68, blue: 0.76)
                    Color(red: 0.34, green: 0.72, blue: 0.80)
                    Color(red: 0.78, green: 0.76, blue: 0.70)
                }
                .frame(height: bandH)
            }
        }
    }
    #endif
}

#if os(iOS)
private struct TouchTrackpadSurface: View {
    let inputHub: UnifiedInputHub
    @State private var lastDragLocation: CGPoint?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        let current = value.location
                        if let previous = lastDragLocation {
                            let dx = Int16(clamping: Int(((current.x - previous.x) * 1.8).rounded()))
                            let dy = Int16(clamping: Int(((current.y - previous.y) * 1.8).rounded()))
                            if dx != 0 || dy != 0 {
                                inputHub.injectMouseEvent(.relativeMove(dx: dx, dy: dy))
                            }
                        }
                        lastDragLocation = current
                    }
                    .onEnded { _ in
                        lastDragLocation = nil
                    }
            )
            .onTapGesture(count: 1) {
                inputHub.injectMouseEvent(.button(index: 1, isDown: true))
                Task {
                    try? await Task.sleep(for: .milliseconds(45))
                    inputHub.injectMouseEvent(.button(index: 1, isDown: false))
                }
            }
    }
}
#endif
