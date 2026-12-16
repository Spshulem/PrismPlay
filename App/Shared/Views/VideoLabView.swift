import PrismCore
import PrismMedia
import SwiftUI

public struct VideoLabView: View {
    @Bindable var model: AppViewModel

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

    public var body: some View {
        Form {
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

                LabeledContent("Resolved Resolution", value: model.qualityConfig.effectiveResolutionSummary)
                LabeledContent("Frame Rate", value: model.qualityConfig.frameRate.displayName)
                LabeledContent("Color", value: model.qualityConfig.effectiveColorSummary)
                LabeledContent("Bitrate Cap", value: "\(model.qualityConfig.maxBitrateMbps) Mbps")
            }

            Section {
                selfTestDescription
                selfTestLaunchButton
            } header: {
                Text("Local Pipeline Verification")
            }

            Section("Target Stream Quality") {
                Picker("Resolution", selection: $model.qualityConfig.resolution) {
                    ForEach(StreamResolution.allCases) { res in
                        Text(res.displayName).tag(res)
                    }
                }
                if model.qualityConfig.resolution == .auto {
                    LabeledContent("Resolved Display Target", value: model.qualityConfig.effectiveWireResolution)
                }
                Picker("Frame Rate", selection: $model.qualityConfig.frameRate) {
                    ForEach(StreamFrameRate.allCases) { fps in
                        Text(fps.displayName).tag(fps)
                    }
                }
                Picker("Color & Dynamic Range", selection: $model.qualityConfig.colorMode) {
                    ForEach(StreamColorMode.allCases) { color in
                        Text(color.displayName).tag(color)
                    }
                }
                Picker("Codec Preference", selection: $model.qualityConfig.codec) {
                    ForEach(StreamVideoCodec.allCases) { codec in
                        Text(codec.displayName).tag(codec)
                    }
                }
                Picker("Chroma Subsampling", selection: $model.qualityConfig.chromaSubsampling) {
                    ForEach(StreamChromaSubsampling.allCases) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                Picker("Audio Channels", selection: $model.qualityConfig.audioChannels) {
                    ForEach(StreamAudioChannels.allCases) { ch in
                        Text(ch.displayName).tag(ch)
                    }
                }
                Picker("Transport Mode", selection: $model.qualityConfig.transportPreference) {
                    ForEach(availableTransportModes) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                VStack(alignment: .leading) {
                    HStack {
                        Text("Max Bitrate")
                        Spacer()
                        Text("\(model.qualityConfig.maxBitrateMbps) Mbps")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(model.qualityConfig.maxBitrateMbps) },
                            set: { model.qualityConfig.maxBitrateMbps = Int($0.rounded()) }
                        ),
                        in: 15 ... 100,
                        step: 5
                    )
                }
                Toggle("MetalFX Spatial Upscaling", isOn: $model.qualityConfig.enableMetalFXUpscaling)
                Toggle("Low-Latency Frame Pacing", isOn: $model.qualityConfig.lowLatencyPacing)
                Toggle("Controller Haptics / Rumble", isOn: $model.qualityConfig.enableHaptics)
                Toggle("Mouse Pointer Lock", isOn: $model.qualityConfig.enablePointerLock)
                Button("Reset to Recommended Display Defaults") {
                    model.resetQualityToRecommended()
                }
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
                Button("Pulse Controller / Taptic Haptics") {
                    model.triggerHapticTest()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Video & Input Lab")
        #if os(iOS) || os(macOS)
        .sensoryFeedback(.selection, trigger: model.qualityConfig)
        #endif
    }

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
