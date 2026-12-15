import PrismCore
import SwiftUI

public struct VideoLabView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        Form {
            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("5K / 120Hz / 10-bit HDR Pipeline Self-Test")
                            .font(.headline)
                        Text("Renders animated 120Hz EDR Metal bars, a 10-bit luminance gradient, and peak EDR swatches directly through CAMetalLayer without needing a cloud login.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        model.startSelfTest()
                    } label: {
                        Label("Launch Self-Test", systemImage: "play.display")
                    }
                    .prismProminentGlassButton()
                }
            } header: {
                Text("Local Pipeline Verification")
            }

            Section("Target Stream Quality") {
                Picker("Resolution", selection: $model.qualityConfig.resolution) {
                    ForEach(StreamResolution.allCases) { res in
                        Text(res.displayName).tag(res)
                    }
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
                    ForEach(StreamTransportPreference.allCases) { mode in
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
            }

            Section("Detected Hardware Capabilities") {
                LabeledContent("Metal GPU", value: model.hardwareCapabilities.gpuName)
                LabeledContent("HEVC Main10 Hardware Decode", value: model.hardwareCapabilities.supportsHEVCHardwareDecode ? "Supported" : "Unavailable")
                LabeledContent("AV1 Hardware Decode", value: model.hardwareCapabilities.supportsAV1HardwareDecode ? "Supported" : "Software Fallback")
                LabeledContent("MetalFX Spatial Scaler", value: model.hardwareCapabilities.supportsMetalFX ? "Supported" : "Unavailable")
                LabeledContent("Display Max Refresh", value: "\(model.hardwareCapabilities.maxDisplayRefreshRate) Hz")
                LabeledContent("EDR Headroom", value: String(format: "%.2fx", model.hardwareCapabilities.edrHeadroom))
            }

            Section("Controller Input & Haptics Live Monitor") {
                LabeledContent("Connected Controllers", value: "\(model.inputHub.connectedControllers.count)")
                let st = model.inputHub.latestState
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
}
