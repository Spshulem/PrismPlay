import PrismCore
import PrismMedia
import SwiftUI

public struct VideoLabView: View {
    @Bindable var model: AppViewModel
    @State private var selectedProfileProviderID: ProviderID?

    public init(model: AppViewModel) {
        self.model = model
    }

    private var availableTransportModes: [StreamTransportPreference] {
        #if DEBUG
        StreamTransportPreference.allCases
        #else
        [.auto, .webrtc]
        #endif
    }

    private var hasCustomOverride: Bool {
        guard let pid = selectedProfileProviderID else { return false }
        return model.qualityOverridesByProvider[pid] != nil
    }

    private var activeEditedQuality: Binding<StreamQualityConfig> {
        Binding(
            get: { model.effectiveQuality(for: selectedProfileProviderID) },
            set: { newValue in
                if let pid = selectedProfileProviderID {
                    model.setQualityOverride(newValue, for: pid)
                } else {
                    model.qualityConfig = newValue
                }
            }
        )
    }

    public var body: some View {
        let q = activeEditedQuality
        Form {
            Section("Profile Scope") {
                Picker("Editing Profile", selection: $selectedProfileProviderID) {
                    Text("Global Default")
                        .tag(Optional<ProviderID>.none)
                    ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                        Text(provider.descriptor.displayName)
                            .tag(Optional(provider.descriptor.id))
                    }
                }

                if let pid = selectedProfileProviderID {
                    let providerName = model.registry.provider(for: pid)?.descriptor.displayName ?? pid.rawValue
                    Toggle("Use Custom Settings for \(providerName)", isOn: Binding(
                        get: { hasCustomOverride },
                        set: { enabled in
                            if enabled {
                                model.setQualityOverride(model.qualityConfig, for: pid)
                            } else {
                                model.setQualityOverride(nil, for: pid)
                            }
                        }
                    ))
                }
            }

            Section("Current Display & Target Pipeline") {
                PrismGlassGroup(spacing: 8) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8)], alignment: .leading, spacing: 8) {
                        PrismStatusBadge(
                            "Display: \(model.hardwareCapabilities.maxDisplayRefreshRate) Hz",
                            systemImage: "gauge.with.dots.needle.67percent"
                        )
                        PrismStatusBadge(
                            model.hardwareCapabilities.supportsHDRDisplay ? "EDR HDR Ready" : "SDR Display",
                            systemImage: "sun.max.fill",
                            tint: model.hardwareCapabilities.supportsHDRDisplay ? .orange : .secondary
                        )
                        PrismStatusBadge(
                            model.hardwareCapabilities.supportsMetalFX ? "MetalFX Ready" : "Direct Metal",
                            systemImage: "wand.and.stars",
                            tint: .purple
                        )
                        PrismStatusBadge(
                            model.inputHub.connectedControllerNames.first ?? "Controllers: \(model.inputHub.connectedControllers.count)",
                            systemImage: "gamecontroller",
                            tint: model.inputHub.connectedControllers.isEmpty ? .secondary : .green
                        )
                    }
                }
                .padding(.vertical, 4)

                LabeledContent("Resolved Resolution", value: q.wrappedValue.effectiveResolutionSummary)
                LabeledContent("Frame Rate", value: q.wrappedValue.frameRate.displayName)
                LabeledContent("Color", value: q.wrappedValue.effectiveColorSummary)
                LabeledContent("Scaling Mode", value: q.wrappedValue.scalingMode.displayName)
                LabeledContent("Bitrate Cap", value: "\(q.wrappedValue.maxBitrateMbps) Mbps")
            }

            Section {
                selfTestDescription
                selfTestLaunchButton
            } header: {
                Text("Local Pipeline Verification")
            }

            Section("Target Stream Quality") {
                Picker("Resolution", selection: q.resolution) {
                    ForEach(StreamResolution.allCases) { res in
                        Text(res.displayName).tag(res)
                    }
                }
                if q.wrappedValue.resolution == .auto {
                    LabeledContent("Resolved Display Target", value: q.wrappedValue.effectiveWireResolution)
                }
                Picker("Screen Scaling", selection: q.scalingMode) {
                    ForEach(StreamScalingMode.allCases) { mode in
                        Label(mode.displayName, systemImage: mode.sfSymbolName).tag(mode)
                    }
                }
                Picker("Frame Rate", selection: q.frameRate) {
                    ForEach(StreamFrameRate.allCases) { fps in
                        Text(fps.displayName).tag(fps)
                    }
                }
                Picker("Color & Dynamic Range", selection: q.colorMode) {
                    ForEach(StreamColorMode.allCases) { color in
                        Text(color.displayName).tag(color)
                    }
                }
                Picker("Codec Preference", selection: q.codec) {
                    ForEach(StreamVideoCodec.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
                Picker("Chroma Subsampling", selection: q.chromaSubsampling) {
                    ForEach(StreamChromaSubsampling.allCases) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                Picker("Audio Channels", selection: q.audioChannels) {
                    ForEach(StreamAudioChannels.allCases) { ch in
                        Text(ch.displayName).tag(ch)
                    }
                }
                Picker("Transport Mode", selection: q.transportPreference) {
                    ForEach(availableTransportModes) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                #if os(tvOS)
                Picker("Max Bitrate", selection: q.maxBitrateMbps) {
                    ForEach([25, 40, 50, 65, 75, 90, 100], id: \.self) { mbps in
                        Text("\(mbps) Mbps").tag(mbps)
                    }
                }
                #else
                VStack(alignment: .leading) {
                    HStack {
                        Text("Max Bitrate")
                        Spacer()
                        Text("\(q.wrappedValue.maxBitrateMbps) Mbps")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(q.wrappedValue.maxBitrateMbps) },
                            set: { q.wrappedValue.maxBitrateMbps = Int($0.rounded()) }
                        ),
                        in: 15 ... 100,
                        step: 5
                    )
                }
                #endif

                Toggle("MetalFX Spatial Upscaling", isOn: q.enableMetalFXUpscaling)
                Toggle("Low-Latency Frame Pacing", isOn: q.lowLatencyPacing)
                Toggle("Controller Haptics / Rumble", isOn: q.enableHaptics)
                #if !os(tvOS)
                Toggle("Microphone Voice Chat", isOn: q.enableMicrophone)
                Toggle("Mouse Pointer Lock", isOn: q.enablePointerLock)
                #endif
                Button("Reset to Recommended Display Defaults") {
                    if let pid = selectedProfileProviderID {
                        model.setQualityOverride(nil, for: pid)
                    } else {
                        model.resetQualityToRecommended()
                    }
                }
            }

            Section("Picture Tuning (Metal Real-Time)") {
                #if os(tvOS)
                Picker("Sharpness (CAS)", selection: q.pictureTuning.sharpness) {
                    Text("Off").tag(0.0)
                    Text("Subtle (25%)").tag(0.25)
                    Text("Medium (50%)").tag(0.5)
                    Text("High (75%)").tag(0.75)
                }
                Picker("Vibrance", selection: q.pictureTuning.vibrance) {
                    Text("Natural (1.0)").tag(1.0)
                    Text("Vivid (1.2)").tag(1.2)
                    Text("High (1.4)").tag(1.4)
                }
                #else
                tuningSlider(
                    title: "Sharpness (CAS)",
                    valueText: "\(Int((q.wrappedValue.pictureTuning.sharpness * 100).rounded()))%",
                    value: q.pictureTuning.sharpness,
                    range: 0.0 ... 1.0,
                    step: 0.05
                )
                tuningSlider(
                    title: "Vibrance",
                    valueText: String(format: "%.2fx", q.wrappedValue.pictureTuning.vibrance),
                    value: q.pictureTuning.vibrance,
                    range: 0.5 ... 1.6,
                    step: 0.05
                )
                tuningSlider(
                    title: "Brightness",
                    valueText: String(format: "%+.2f", q.wrappedValue.pictureTuning.brightness),
                    value: q.pictureTuning.brightness,
                    range: -0.25 ... 0.25,
                    step: 0.01
                )
                tuningSlider(
                    title: "Contrast",
                    valueText: String(format: "%.2fx", q.wrappedValue.pictureTuning.contrast),
                    value: q.pictureTuning.contrast,
                    range: 0.7 ... 1.4,
                    step: 0.02
                )
                #endif

                if !q.wrappedValue.pictureTuning.isDefault {
                    Button("Reset Picture Tuning") {
                        q.wrappedValue.pictureTuning = PictureTuningConfig()
                    }
                }
            }

            #if os(visionOS)
            Section {
                Toggle("Gaze-Safe Controller Lock on Launch", isOn: q.visionSpatial.controllerLockEnabled)
                Toggle("Hide Window Bar When Locked", isOn: q.visionSpatial.hideWindowChrome)

                tuningSlider(
                    title: "Edge Passthrough Blend",
                    valueText: "\(Int((q.wrappedValue.visionSpatial.edgeBlend / 0.45 * 100).rounded()))%",
                    value: q.visionSpatial.edgeBlend,
                    range: 0.0 ... 0.45,
                    step: 0.01
                )

                tuningSlider(
                    title: "Soft Corner Radius",
                    valueText: "\(Int((q.wrappedValue.visionSpatial.cornerRadius / 0.18 * 100).rounded()))%",
                    value: q.visionSpatial.cornerRadius,
                    range: 0.0 ... 0.18,
                    step: 0.01
                )

                Picker("Shared Space Dimming", selection: q.visionSpatial.surroundingsDimming) {
                    ForEach(VisionSurroundingsDimming.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Picker("Cinema Window Preset", selection: q.visionSpatial.windowPreset) {
                    ForEach(VisionWindowPreset.allCases) { preset in
                        Text(preset.displayName).tag(preset)
                    }
                }
            } header: {
                Text("Apple Vision Pro Spatial Cinema")
            } footer: {
                Text("Controller Lock prevents gaze hover effects and keeps gamepad buttons routed directly to the stream while you multitask alongside movies or other Shared Space windows. Toggle lock anytime with L1 + R1 + Menu.")
            }
            #endif

            Section("Controller & Stream Controls") {
                Toggle("Swap A/B & X/Y (Switch Layout)", isOn: q.controllerProfile.swapNintendoFaceButtons)
                Toggle("Pass Through Controller Gyro Motion", isOn: q.controllerProfile.enableGyroMotion)
                Toggle("Gyro-to-Right-Stick Aim (Hold LT)", isOn: q.controllerProfile.enableGyroAimingToRightStick)
                Toggle("Put PS5 in Rest Mode on Disconnect", isOn: q.controllerProfile.putPlayStationInRestModeOnDisconnect)

                Picker("Auto-Hide Overlay", selection: q.controllerProfile.autoHideControlsSeconds) {
                    Text("Never").tag(0.0)
                    Text("3 seconds").tag(3.0)
                    Text("4 seconds").tag(4.0)
                    Text("6 seconds").tag(6.0)
                    Text("10 seconds").tag(10.0)
                }

                #if os(iOS)
                Toggle("External Display / AR Glasses Auto-Output", isOn: $model.useExternalDisplayWhenConnected)
                if model.externalDisplay.hasExternalDisplay, let summary = model.externalDisplay.externalScreenSummary {
                    LabeledContent("Connected External Screen", value: summary)
                }
                #endif

                #if !os(tvOS)
                tuningSlider(
                    title: "Left Stick Deadzone",
                    valueText: "\(Int((q.wrappedValue.controllerProfile.leftStickDeadzone * 100).rounded()))%",
                    value: Binding(
                        get: { Double(q.wrappedValue.controllerProfile.leftStickDeadzone) },
                        set: { q.wrappedValue.controllerProfile.leftStickDeadzone = Float($0) }
                    ),
                    range: 0.0 ... 0.35,
                    step: 0.01
                )
                tuningSlider(
                    title: "Right Stick Deadzone",
                    valueText: "\(Int((q.wrappedValue.controllerProfile.rightStickDeadzone * 100).rounded()))%",
                    value: Binding(
                        get: { Double(q.wrappedValue.controllerProfile.rightStickDeadzone) },
                        set: { q.wrappedValue.controllerProfile.rightStickDeadzone = Float($0) }
                    ),
                    range: 0.0 ... 0.35,
                    step: 0.01
                )
                if q.wrappedValue.controllerProfile.enableGyroAimingToRightStick {
                    tuningSlider(
                        title: "Gyro Aim Sensitivity",
                        valueText: String(format: "%.2fx", q.wrappedValue.controllerProfile.gyroSensitivity),
                        value: Binding(
                            get: { Double(q.wrappedValue.controllerProfile.gyroSensitivity) },
                            set: { q.wrappedValue.controllerProfile.gyroSensitivity = Float($0) }
                        ),
                        range: 0.25 ... 2.5,
                        step: 0.05
                    )
                }
                #endif

                #if os(iOS)
                tuningSlider(
                    title: "On-Screen Gamepad Opacity",
                    valueText: "\(Int((q.wrappedValue.controllerProfile.virtualGamepadOpacity * 100).rounded()))%",
                    value: q.controllerProfile.virtualGamepadOpacity,
                    range: 0.25 ... 1.0,
                    step: 0.05
                )
                tuningSlider(
                    title: "On-Screen Gamepad Scale",
                    valueText: "\(Int((q.wrappedValue.controllerProfile.virtualGamepadScale * 100).rounded()))%",
                    value: q.controllerProfile.virtualGamepadScale,
                    range: 0.75 ... 1.35,
                    step: 0.05
                )
                #endif
            }

            Section("Detected Hardware Capabilities") {
                LabeledContent("Metal GPU", value: model.hardwareCapabilities.gpuName)
                LabeledContent("Native Display Pixels", value: "\(model.hardwareCapabilities.displayPixelWidth)×\(model.hardwareCapabilities.displayPixelHeight)")
                LabeledContent("HEVC Main10 Hardware Decode", value: model.hardwareCapabilities.supportsHEVCHardwareDecode ? "Supported" : "Unavailable")
                LabeledContent("AV1 Hardware Decode", value: model.hardwareCapabilities.supportsAV1HardwareDecode ? "Supported" : "Software Fallback")
                LabeledContent("MetalFX Spatial Scaler", value: model.hardwareCapabilities.supportsMetalFX ? "Supported" : "Unavailable")
                LabeledContent("Display Max Refresh", value: "\(model.hardwareCapabilities.maxDisplayRefreshRate) Hz")
                LabeledContent("EDR Headroom", value: String(format: "%.2fx", model.hardwareCapabilities.edrHeadroom))
            }

            Section("Controller Input & Haptics Live Monitor") {
                LabeledContent(
                    "Connected Controllers",
                    value: model.inputHub.connectedControllerNames.isEmpty
                        ? "0"
                        : "\(model.inputHub.connectedControllerNames.count) (\(model.inputHub.connectedControllerNames.joined(separator: ", ")))"
                )
                let st = model.inputHub.latestState
                LabeledContent("Buttons Mask", value: String(format: "0x%04X", st.buttons.rawValue))
                LabeledContent("Left Stick", value: String(format: "(%.2f, %.2f)", st.leftStickX, st.leftStickY))
                LabeledContent("Right Stick", value: String(format: "(%.2f, %.2f)", st.rightStickX, st.rightStickY))
                LabeledContent("Triggers (LT / RT)", value: String(format: "%.2f / %.2f", st.leftTrigger, st.rightTrigger))
                if st.hasMotionData {
                    LabeledContent("Gyro (rad/s)", value: String(format: "(%.2f, %.2f, %.2f)", st.gyroX, st.gyroY, st.gyroZ))
                }
                Button("Pulse Controller / Taptic Haptics") {
                    model.triggerHapticTest()
                }
            }
        }
        #if !os(tvOS)
        .formStyle(.grouped)
        #endif
        .navigationTitle("Video & Input Lab")
        #if os(iOS) || os(macOS)
        .sensoryFeedback(.selection, trigger: q.wrappedValue)
        #endif
    }

    #if !os(tvOS)
    private func tuningSlider(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double
    ) -> some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
    #endif

    private var selfTestDescription: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Metal 120Hz EDR Pipeline Self-Test")
                .font(.headline)
            Text("Renders animated 120Hz EDR Metal bars, a 10-bit luminance gradient, and peak EDR swatches directly through CAMetalLayer without needing a cloud login.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var selfTestLaunchButton: some View {
        Button {
            model.startSelfTest()
        } label: {
            Label("Launch Self-Test", systemImage: "play.display")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }
}
