import PrismCore
import PrismMedia
import SwiftUI

public struct StreamSessionView: View {
    @Bindable var model: AppViewModel
    @State private var topOverlayHeight: CGFloat = 120
    @State private var controlsVisible = true
    @State private var lastInteractionTime = Date()
    @State private var showSoftKeyboardBar = false
    @State private var softKeyboardDraft = ""
    @FocusState private var softKeyboardFocused: Bool
    @State private var showVisionSpatialPopover = false
    @State private var visionControllerLocked = false
    @State private var showPointerLockBanner = false
    @State private var showQuickMenuOverlay = false
    #if !os(tvOS)
    @State private var showVoiceDictationBar = false
    @State private var dictation = VoiceDictationController()
    #endif

    public init(model: AppViewModel) {
        self.model = model
    }

    private var activeQuality: StreamQualityConfig {
        model.activeEffectiveQuality
    }

    private var isExternalDisplayOutput: Bool {
        #if os(iOS)
        return model.externalDisplay.isOutputtingExternally && model.useExternalDisplayWhenConnected
        #else
        return false
        #endif
    }

    public var body: some View {
        ZStack {
            #if os(visionOS)
            if activeQuality.visionSpatial.edgeBlend <= 0.001 && activeQuality.visionSpatial.cornerRadius <= 0.001 {
                Color.black.ignoresSafeArea()
            } else {
                Color.clear.ignoresSafeArea()
            }
            #else
            Color.black.ignoresSafeArea()
            #endif

            if isExternalDisplayOutput {
                externalControllerTrackpadBackdrop
            } else if let renderer = model.renderer {
                PrismVideoSurface(renderer: renderer, targetFPS: activeQuality.frameRate.rawValue)
                    .ignoresSafeArea()
                    #if os(visionOS)
                    .hoverEffectDisabled(visionControllerLocked)
                    #elseif os(macOS)
                    .onTapGesture {
                        if activeQuality.enablePointerLock && !model.inputHub.isPointerLocked && !model.isSelfTestActive {
                            model.inputHub.setPointerLocked(true)
                        }
                    }
                    #endif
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
            if !isExternalDisplayOutput && !model.showVirtualGamepad && !model.isSelfTestActive {
                TouchTrackpadSurface(inputHub: model.inputHub)
                    .ignoresSafeArea()
            }
            if model.showVirtualGamepad {
                VirtualGamepadOverlay(
                    inputHub: model.inputHub,
                    topClearance: topOverlayHeight + 12,
                    opacity: activeQuality.controllerProfile.virtualGamepadOpacity,
                    scale: activeQuality.controllerProfile.virtualGamepadScale
                )
            }
            #endif

            if !model.isSelfTestActive {
                sessionStatusOverlay
            }

            if showQuickMenuOverlay {
                quickMenuOverlay
            }

            #if os(macOS)
            if showPointerLockBanner {
                VStack {
                    HStack(spacing: 8) {
                        Image(systemName: "cursorarrow.click.2")
                            .foregroundStyle(Color.accentColor)
                        Text("Mouse Captured · Press ⌃⌥ (Ctrl+Option), ⌥Esc, or ⌘⇧L to release")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .prismGlassCard(cornerRadius: 999)
                    .padding(.top, topOverlayHeight + 14)
                    Spacer()
                }
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            #endif

            VStack {
                if controlsVisible {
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
                    .transition(.opacity.combined(with: .move(edge: .top)))
                } else {
                    HStack {
                        if model.showTelemetryHUD {
                            telemetryHUD
                                .padding(.leading, 12)
                                .padding(.top, 8)
                        }
                        Spacer()
                        #if !os(tvOS)
                        #if os(visionOS)
                        if !visionControllerLocked {
                            Button {
                                revealControls()
                            } label: {
                                Image(systemName: "ellipsis.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .padding(10)
                            }
                            .buttonStyle(.plain)
                            .help("Show Stream Controls (L1+R1+Menu)")
                            .padding(.trailing, 8)
                            .padding(.top, 6)
                        }
                        #else
                        Button {
                            revealControls()
                        } label: {
                            Image(systemName: "ellipsis.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.white.opacity(0.65))
                                .padding(10)
                        }
                        .buttonStyle(.plain)
                        .help("Show Stream Controls (L1+R1+Menu)")
                        .padding(.trailing, 8)
                        .padding(.top, 6)
                        #endif
                        #endif
                    }
                }

                Spacer()

                #if os(iOS) || os(visionOS)
                if showSoftKeyboardBar {
                    softKeyboardStrip
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
                #endif

                #if !os(tvOS)
                if showVoiceDictationBar {
                    voiceDictationStrip
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                }
                #endif
            }
        }
        #if os(iOS)
        .statusBarHidden(true)
        #elseif os(tvOS)
        .onExitCommand {
            withAnimation(.easeInOut(duration: 0.2)) {
                controlsVisible.toggle()
            }
            if controlsVisible {
                lastInteractionTime = Date()
            }
        }
        #elseif os(visionOS)
        .preferredSurroundingsEffect(activeQuality.visionSpatial.surroundingsDimming.surroundingsEffect)
        .persistentSystemOverlays(
            (activeQuality.visionSpatial.hideWindowChrome && visionControllerLocked) ? .hidden : .automatic
        )
        .ornament(attachmentAnchor: .scene(.bottom)) {
            if visionControllerLocked && !showSoftKeyboardBar {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        visionControllerLocked = false
                        controlsVisible = true
                    }
                    lastInteractionTime = Date()
                } label: {
                    Label("Controller Lock · Unlock", systemImage: "lock.fill")
                        .font(.caption.weight(.semibold))
                }
                .prismSecondaryGlassButton()
                .opacity(0.55)
                .help("Unlock gaze controls (or press L1 + R1 + Menu)")
                .padding(6)
            } else {
                controlsBar
                    .padding(8)
            }
        }
        #endif
        .onAppear {
            #if os(visionOS)
            visionControllerLocked = activeQuality.visionSpatial.controllerLockEnabled
            controlsVisible = !visionControllerLocked
            #else
            revealControls()
            #endif
            model.inputHub.onPointerLockChanged = { locked in
                withAnimation(.easeInOut(duration: 0.2)) {
                    showPointerLockBanner = locked
                }
                if !locked {
                    revealControls()
                }
            }
            model.inputHub.onOverlayToggleChord = {
                withAnimation(.easeInOut(duration: 0.2)) {
                    #if os(visionOS)
                    visionControllerLocked.toggle()
                    controlsVisible = !visionControllerLocked
                    #else
                    controlsVisible.toggle()
                    #endif
                }
                if controlsVisible {
                    lastInteractionTime = Date()
                }
            }
        }
        .onDisappear {
            model.inputHub.onOverlayToggleChord = nil
            model.inputHub.onPointerLockChanged = nil
            #if !os(tvOS)
            dictation.stopAndCommit(commitCurrent: false)
            #endif
        }
        .task(id: showPointerLockBanner) {
            guard showPointerLockBanner else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                showPointerLockBanner = false
            }
        }
        .task(id: "\(controlsVisible)|\(lastInteractionTime.timeIntervalSinceReferenceDate)|\(activeQuality.controllerProfile.autoHideControlsSeconds)|\(showSoftKeyboardBar)|\(model.isSelfTestActive)") {
            let delay = activeQuality.controllerProfile.autoHideControlsSeconds
            guard controlsVisible,
                  delay > 0,
                  !showSoftKeyboardBar,
                  !model.isSelfTestActive,
                  !isExternalDisplayOutput
            else { return }
            #if DEBUG && os(macOS)
            if ProcessInfo.processInfo.arguments.contains("-qa-capture") { return }
            #endif
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            if model.registry.activeProvider?.sessionState == .streaming || model.isSelfTestActive {
                withAnimation(.easeInOut(duration: 0.25)) {
                    controlsVisible = false
                }
            }
        }
    }

    private func revealControls() {
        lastInteractionTime = Date()
        if !controlsVisible {
            withAnimation(.easeInOut(duration: 0.2)) {
                controlsVisible = true
            }
        }
    }

    #if os(iOS) || os(visionOS)
    private var softKeyboardStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: "keyboard")
                .foregroundStyle(.secondary)

            TextField("Type to stream…", text: $softKeyboardDraft)
                .textFieldStyle(.plain)
                .foregroundStyle(.white)
                .focused($softKeyboardFocused)
                .autocorrectionDisabled()
                .onSubmit {
                    if !softKeyboardDraft.isEmpty {
                        model.inputHub.injectTextInput(softKeyboardDraft)
                        softKeyboardDraft = ""
                    }
                    model.inputHub.injectQuickKey(hidUsageCode: 40)
                }

            Button("Send") {
                if !softKeyboardDraft.isEmpty {
                    model.inputHub.injectTextInput(softKeyboardDraft)
                    softKeyboardDraft = ""
                }
                revealControls()
            }
            .prismProminentGlassButton()

            Button {
                model.inputHub.injectQuickKey(hidUsageCode: 40)
            } label: {
                Image(systemName: "return")
            }
            .prismSecondaryGlassButton()

            Button {
                showSoftKeyboardBar = false
                softKeyboardFocused = false
                revealControls()
            } label: {
                Image(systemName: "xmark")
            }
            .prismSecondaryGlassButton()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .prismGlassCard(cornerRadius: 16)
        .onAppear {
            softKeyboardFocused = true
        }
    }
    #endif

    #if !os(tvOS)
    private var voiceDictationStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(VoiceChatChannelPrefix.allCases) { prefix in
                    Button(prefix.label) {
                        dictation.channelPrefix = prefix
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        dictation.channelPrefix == prefix ? Color.accentColor : Color.white.opacity(0.12),
                        in: Capsule()
                    )
                    .buttonStyle(.plain)
                }
                Spacer()
                Picker("Mode", selection: $dictation.deliveryMode) {
                    ForEach(VoiceChatDeliveryMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .labelsHidden()
            }

            HStack(spacing: 8) {
                Button {
                    dictation.toggleListening { spoken in
                        let payload = dictation.formattedPayload(for: spoken)
                        model.inputHub.injectTextInput(
                            payload.text,
                            pressEnterBefore: payload.enterBefore,
                            pressEnterAfter: payload.enterAfter
                        )
                    }
                } label: {
                    Label(dictation.isListening ? "Listening…" : "Speak", systemImage: dictation.isListening ? "waveform.circle.fill" : "mic.fill")
                }
                .prismProminentGlassButton()

                TextField("Speak or type WoW / MMO chat…", text: $dictation.draftText)
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .onSubmit {
                        let payload = dictation.formattedPayload(for: dictation.draftText)
                        model.inputHub.injectTextInput(
                            payload.text,
                            pressEnterBefore: payload.enterBefore,
                            pressEnterAfter: payload.enterAfter
                        )
                        dictation.draftText = ""
                    }

                Button("Send") {
                    let payload = dictation.formattedPayload(for: dictation.draftText)
                    model.inputHub.injectTextInput(
                        payload.text,
                        pressEnterBefore: payload.enterBefore,
                        pressEnterAfter: payload.enterAfter
                    )
                    dictation.draftText = ""
                }
                .prismSecondaryGlassButton()

                Button {
                    dictation.stopAndCommit(commitCurrent: false)
                    showVoiceDictationBar = false
                    revealControls()
                } label: {
                    Image(systemName: "xmark")
                }
                .prismSecondaryGlassButton()
            }

            if let err = dictation.errorMessage {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .prismGlassCard(cornerRadius: 16)
    }
    #endif

    private var externalControllerTrackpadBackdrop: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "tv.and.hifispeaker.fill")
                .font(.system(size: 46))
                .foregroundStyle(.cyan)
            Text("Outputting to External Display")
                .font(.title3.bold())
                .foregroundStyle(.white)
            #if os(iOS)
            if let summary = model.externalDisplay.externalScreenSummary {
                Text(summary)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            #endif
            Text("Drag here to move cursor · Tap to click")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .overlay {
            if !model.showVirtualGamepad {
                TouchTrackpadSurface(inputHub: model.inputHub)
            }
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

                VStack(spacing: 10) {
                    if model.activeStreamProviderID != nil && model.activeStreamItem != nil {
                        Button {
                            Task { await model.retryActiveStream() }
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .prismProminentGlassButton()

                        if activeQuality.resolution != .p1080
                            || activeQuality.frameRate != .fps60
                            || activeQuality.colorMode != .sdr8Bit
                            || activeQuality.transportPreference != .webrtc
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
                    .tint(.white)

                Text(model.activeStreamItem?.title ?? "Starting Stream…")
                    .font(.title3.bold())
                    .multilineTextAlignment(.center)

                Text(providerState?.displayText ?? "Initializing session…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                badge("\(activeQuality.effectiveResolutionSummary) · \(activeQuality.frameRate.displayName) · \(activeQuality.effectiveBitDepth)-bit")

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
                badge(activeQuality.scalingMode.shortLabel)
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
            HStack(spacing: 8) {
                Button {
                    model.cycleActiveScalingMode()
                    revealControls()
                } label: {
                    Image(systemName: activeQuality.scalingMode.sfSymbolName)
                }
                .prismSecondaryGlassButton()
                .help("Screen Scaling: \(activeQuality.scalingMode.displayName)")

                #if !os(tvOS)
                Button {
                    showVoiceDictationBar.toggle()
                    if !showVoiceDictationBar {
                        dictation.stopAndCommit(commitCurrent: false)
                    }
                    revealControls()
                } label: {
                    Image(systemName: showVoiceDictationBar ? "waveform.circle.fill" : "mic.badge.plus")
                }
                .prismSecondaryGlassButton()
                .help("Voice Dictation to In-Game Chat (WoW / MMO)")

                Button {
                    model.toggleStreamMicrophone()
                    revealControls()
                } label: {
                    Image(systemName: activeQuality.enableMicrophone ? "mic.fill" : "mic.slash")
                }
                .prismSecondaryGlassButton()
                .help(activeQuality.enableMicrophone ? "Mute Microphone" : "Enable Microphone")
                #endif

                #if os(iOS) || os(visionOS)
                Button {
                    showSoftKeyboardBar.toggle()
                    revealControls()
                } label: {
                    Image(systemName: "keyboard")
                }
                .prismSecondaryGlassButton()
                .help("On-Screen Keyboard")
                #endif

                #if os(visionOS)
                Button {
                    showVisionSpatialPopover.toggle()
                    revealControls()
                } label: {
                    Image(systemName: "visionpro")
                }
                .prismSecondaryGlassButton()
                .help("Spatial Cinema & Edge Blend")
                .popover(isPresented: $showVisionSpatialPopover) {
                    visionSpatialPopover
                }

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showVisionSpatialPopover = false
                        showSoftKeyboardBar = false
                        visionControllerLocked = true
                        controlsVisible = false
                    }
                } label: {
                    Image(systemName: "lock.open")
                }
                .prismSecondaryGlassButton()
                .help("Enable Gaze-Safe Controller Lock (L1+R1+Menu to toggle)")
                #endif

                #if os(iOS)
                Button {
                    model.showVirtualGamepad.toggle()
                    revealControls()
                } label: {
                    Image(systemName: "gamecontroller")
                }
                .prismSecondaryGlassButton()
                .help("Toggle Virtual Gamepad")
                #endif

                #if os(macOS)
                Button {
                    model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                    revealControls()
                } label: {
                    Label(
                        model.inputHub.isPointerLocked ? "Release Mouse (⌃⌥)" : "Lock Mouse (⌘⇧L)",
                        systemImage: model.inputHub.isPointerLocked ? "lock.open.fill" : "cursorarrow.click.2"
                    )
                    .font(.caption.weight(.semibold))
                }
                .prismSecondaryGlassButton()
                .help("Capture mouse for games (press Ctrl+Option, Option+Esc, or Cmd+Shift+L to escape)")
                #endif

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showQuickMenuOverlay.toggle()
                    }
                    revealControls()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .prismSecondaryGlassButton()
                .help("Quick Menu & Chord Guide")

                Menu {
                    Button {
                        model.inputHub.pulseButton(.guide)
                        revealControls()
                    } label: {
                        Label("Send Guide / PS Button", systemImage: "house.circle")
                    }

                    Button {
                        model.inputHub.pulseButton(.touchpad)
                        revealControls()
                    } label: {
                        Label("Send Touchpad Click", systemImage: "rectangle.and.hand.point.up.left")
                    }

                    Button {
                        model.inputHub.injectQuickKey(hidUsageCode: 41) // Escape
                        revealControls()
                    } label: {
                        Label("Send Esc Key", systemImage: "escape")
                    }

                    Button {
                        model.inputHub.injectQuickKey(hidUsageCode: 43, alt: true) // Alt+Tab
                        revealControls()
                    } label: {
                        Label("Send Alt+Tab", systemImage: "rectangle.stack")
                    }

                    Button {
                        model.inputHub.injectQuickKey(hidUsageCode: 76, control: true, alt: true) // Ctrl+Alt+Del
                        revealControls()
                    } label: {
                        Label("Send Ctrl+Alt+Del", systemImage: "shield.lefthalf.filled")
                    }

                    Divider()

                    Button {
                        model.showTelemetryHUD.toggle()
                        revealControls()
                    } label: {
                        Label(model.showTelemetryHUD ? "Hide Telemetry HUD" : "Show Telemetry HUD", systemImage: "chart.bar.xaxis")
                    }

                    #if os(macOS) || os(iOS)
                    Button {
                        model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                        revealControls()
                    } label: {
                        Label(model.inputHub.isPointerLocked ? "Release Pointer Lock" : "Lock Pointer", systemImage: "cursorarrow.click.2")
                    }
                    #endif

                    Button {
                        model.triggerHapticTest()
                        revealControls()
                    } label: {
                        Label("Pulse Controller Haptics", systemImage: "iphone.radiowaves.left.and.right")
                    }

                    #if os(iOS)
                    if model.externalDisplay.hasExternalDisplay {
                        Button {
                            model.useExternalDisplayWhenConnected.toggle()
                            revealControls()
                        } label: {
                            Label(
                                model.useExternalDisplayWhenConnected ? "Mirror to Phone Screen" : "Send Video to External Display",
                                systemImage: "tv"
                            )
                        }
                    }
                    #endif

                    if model.activeStreamProviderID == .playStationRemote {
                        Divider()
                        Button(role: .destructive) {
                            Task { await model.stopActiveStream(putPlayStationInRestMode: true) }
                        } label: {
                            Label("Disconnect & Rest PS5", systemImage: "moon.zzz.fill")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .prismSecondaryGlassButton()
                .help("Quick Actions")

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

    private var quickMenuOverlay: some View {
        ZStack {
            Color.black.opacity(0.68)
                .ignoresSafeArea()
                .onTapGesture { showQuickMenuOverlay = false }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("PrismPlay Quick Menu")
                        .font(.headline)
                    Spacer()
                    Button {
                        showQuickMenuOverlay = false
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    model.showTelemetryHUD.toggle()
                } label: {
                    Label(
                        model.showTelemetryHUD ? "Hide Telemetry HUD" : "Show Telemetry HUD",
                        systemImage: "chart.bar.xaxis"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .prismSecondaryGlassButton()

                Button {
                    model.cycleActiveScalingMode()
                } label: {
                    Label(
                        "Scaling: \(activeQuality.scalingMode.displayName)",
                        systemImage: activeQuality.scalingMode.sfSymbolName
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .prismSecondaryGlassButton()

                #if os(macOS) || os(iOS)
                Button {
                    model.inputHub.setPointerLocked(!model.inputHub.isPointerLocked)
                } label: {
                    Label(
                        model.inputHub.isPointerLocked ? "Release Mouse Lock" : "Lock Mouse Pointer",
                        systemImage: "cursorarrow.click.2"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .prismSecondaryGlassButton()
                #endif

                #if os(iOS)
                Button {
                    model.showVirtualGamepad.toggle()
                } label: {
                    Label(
                        model.showVirtualGamepad ? "Hide Virtual Gamepad" : "Show Virtual Gamepad",
                        systemImage: "gamecontroller"
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .prismSecondaryGlassButton()
                #endif

                VStack(alignment: .leading, spacing: 4) {
                    Text("Chord & Escape Guide")
                        .font(.caption.bold())
                    Text("• L1 + R1 + Menu: Toggle Stream Controls\n• Ctrl+Option / Option+Esc / Cmd+Shift+L: Release Mac Mouse Lock")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 4)

                Button(role: .destructive) {
                    showQuickMenuOverlay = false
                    Task { await model.stopActiveStream() }
                } label: {
                    Label("Disconnect Stream", systemImage: "xmark")
                        .frame(maxWidth: .infinity)
                }
                .prismProminentGlassButton()
            }
            .padding(20)
            .frame(maxWidth: 420)
            .foregroundStyle(.white)
            .prismGlassCard(cornerRadius: 20)
            .padding(24)
        }
    }

    private func badge(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.white.opacity(0.18), in: Capsule())
    }

    #if os(visionOS)
    private var visionSpatialPopover: some View {
        let spatial = activeQuality.visionSpatial
        return VStack(alignment: .leading, spacing: 14) {
            Text("Spatial Cinema & Focus")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Edge Passthrough Blend")
                    Spacer()
                    Text("\(Int((spatial.edgeBlend / 0.45 * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(
                    value: Binding(
                        get: { activeQuality.visionSpatial.edgeBlend },
                        set: { val in model.updateActiveVisionSpatial { $0.edgeBlend = val } }
                    ),
                    in: 0.0 ... 0.45,
                    step: 0.01
                )
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Soft Corner Radius")
                    Spacer()
                    Text("\(Int((spatial.cornerRadius / 0.18 * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                Slider(
                    value: Binding(
                        get: { activeQuality.visionSpatial.cornerRadius },
                        set: { val in model.updateActiveVisionSpatial { $0.cornerRadius = val } }
                    ),
                    in: 0.0 ... 0.18,
                    step: 0.01
                )
            }

            HStack {
                Text("Room Dimming")
                    .font(.subheadline)
                Spacer()
                Picker(
                    "Room Dimming",
                    selection: Binding(
                        get: { activeQuality.visionSpatial.surroundingsDimming },
                        set: { val in model.updateActiveVisionSpatial { $0.surroundingsDimming = val } }
                    )
                ) {
                    ForEach(VisionSurroundingsDimming.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .labelsHidden()
            }

            HStack {
                Text("Screen Size")
                    .font(.subheadline)
                Spacer()
                Picker(
                    "Screen Size",
                    selection: Binding(
                        get: { activeQuality.visionSpatial.windowPreset },
                        set: { preset in
                            model.updateActiveVisionSpatial { $0.windowPreset = preset }
                            VisionSpatialWindowController.applyWindowPreset(preset)
                        }
                    )
                ) {
                    ForEach(VisionWindowPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
                .labelsHidden()
            }

            Toggle(
                "Hide Window Bar When Locked",
                isOn: Binding(
                    get: { activeQuality.visionSpatial.hideWindowChrome },
                    set: { val in model.updateActiveVisionSpatial { $0.hideWindowChrome = val } }
                )
            )
            .font(.subheadline)

            Text("Controller Lock disables gaze hover highlights and minimizes controls so you can glance at other windows without triggering UI clicks. Press L1 + R1 + Menu anytime to unlock.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(width: 340)
    }
    #endif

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
