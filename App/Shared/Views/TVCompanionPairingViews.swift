import CoreImage
import PrismCore
import SwiftUI

public struct TVPhonePairingSheet: View {
    @Bindable var model: AppViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var server = TVCompanionPairingServer()
    private static let ciContext = CIContext()

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        #if os(tvOS)
        NavigationStack {
            HStack(alignment: .center, spacing: 56) {
                VStack(spacing: 18) {
                    if let url = server.pairingURL,
                       let qr = Self.makeQRCodeCGImage(from: url.absoluteString)
                    {
                        Image(decorative: qr, scale: 1.0)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 320, height: 320)
                            .padding(16)
                            .background(.white, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    } else {
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .fill(.quaternary)
                            .frame(width: 340, height: 340)
                            .overlay {
                                Image(systemName: "qrcode")
                                    .font(.system(size: 72))
                                    .foregroundStyle(.secondary)
                            }
                    }

                    if let host = server.hostAddress, server.port > 0 {
                        Text("http://\(host):\(server.port)")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 22) {
                    Label("Pair with iPhone, iPad, or Mac", systemImage: "iphone.and.arrow.forward.inward")
                        .font(.title2.bold())

                    Text("Scan this QR code with your iPhone Camera to send your signed-in GeForce NOW, Xbox, PlayStation, Moonlight hosts, and Favorites over local Wi-Fi — or sign into PlayStation Network in Safari.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("6-DIGIT PAIRING PIN")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(server.pin)
                            .font(.system(size: 52, weight: .bold, design: .monospaced))
                            .tracking(6)
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 14)
                    .prismGlassCard(cornerRadius: 18)

                    HStack(spacing: 12) {
                        if server.didCompleteTransfer {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                        } else {
                            ProgressView()
                        }
                        Text(server.statusMessage)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(server.didCompleteTransfer ? .green : .primary)
                    }

                    Button(server.didCompleteTransfer ? "Done" : "Close") {
                        dismiss()
                    }
                    .prismProminentGlassButton()
                    .padding(.top, 8)
                }
                .frame(maxWidth: 620, alignment: .leading)
            }
            .padding(56)
        }
        .onAppear {
            server.start { payload in
                try await model.applyCompanionPayload(payload)
            }
        }
        .onDisappear {
            server.stop()
        }
        #else
        NavigationStack {
            VStack(spacing: 18) {
                Text("Pair with Companion Device")
                    .font(.title2.bold())
                if let url = server.pairingURL,
                   let qr = Self.makeQRCodeCGImage(from: url.absoluteString)
                {
                    Image(decorative: qr, scale: 1.0)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 200, height: 200)
                        .padding(12)
                        .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                Text("PIN: \(server.pin)")
                    .font(.title.monospaced().bold())
                Text(server.statusMessage)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Close") { dismiss() }
                    .prismSecondaryGlassButton()
            }
            .padding(24)
        }
        .onAppear {
            server.start { payload in
                try await model.applyCompanionPayload(payload)
            }
        }
        .onDisappear {
            server.stop()
        }
        #endif
    }

    private static func makeQRCodeCGImage(from string: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = string.data(using: .utf8)
        else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        return ciContext.createCGImage(scaled, from: scaled.extent)
    }
}

#if !os(tvOS)
public struct PhoneToTVTransferSheet: View {
    @Bindable var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var browser = TVCompanionDiscoveryBrowser()
    @State private var selectedTarget: TVPairingTarget?
    @State private var manualHost = ""
    @State private var manualPort = ""
    @State private var pinInput = ""

    @State private var includeGFN = true
    @State private var includeXbox = true
    @State private var includePlayStation = true
    @State private var includeMoonlight = true
    @State private var includeFavoritesAndSettings = true

    @State private var isSending = false
    @State private var statusMessage: String?
    @State private var didSucceed = false

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let prefilled = model.activePhoneToTVTarget {
                        HStack(spacing: 12) {
                            Image(systemName: "appletv.fill")
                                .font(.title2)
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(prefilled.name)
                                    .font(.headline)
                                Text("\(prefilled.host):\(prefilled.port)")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            PrismStatusBadge("QR Linked", systemImage: "qrcode", tint: .green)
                        }
                    }

                    if !browser.discoveredTVs.isEmpty {
                        ForEach(browser.discoveredTVs) { tv in
                            Button {
                                selectedTarget = tv
                                manualHost = tv.host
                                manualPort = tv.port > 0 ? "\(tv.port)" : ""
                            } label: {
                                HStack {
                                    Label(tv.name, systemImage: "appletv")
                                    Spacer()
                                    if selectedTarget?.id == tv.id {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.tint)
                                    }
                                }
                            }
                        }
                    } else if model.activePhoneToTVTarget == nil {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Searching local Wi-Fi for Apple TV (open Pair with Phone on your TV)…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.activePhoneToTVTarget == nil || !manualHost.isEmpty {
                        TextField("Apple TV IP (auto-filled by QR)", text: $manualHost)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            .textInputAutocapitalization(.never)
                            #endif
                            .autocorrectionDisabled()
                        TextField("Port", text: $manualPort)
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                    }

                    TextField("6-Digit PIN shown on Apple TV", text: $pinInput)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                } header: {
                    Text("Apple TV Target")
                } footer: {
                    Text("Open PrismPlay on Apple TV → Pair with Phone to display the QR code and 6-digit PIN.")
                }

                Section("Accounts & Data to Transfer") {
                    Toggle("GeForce NOW Session", isOn: $includeGFN)
                        .disabled(model.gfnProvider?.authState.isSignedIn != true)
                    Toggle("Xbox Cloud / Remote Account", isOn: $includeXbox)
                        .disabled(model.registry.provider(for: .xboxCloud)?.authState.isSignedIn != true)
                    Toggle("PlayStation PSN & Paired Consoles", isOn: $includePlayStation)
                        .disabled(
                            model.registry.provider(for: .playStationRemote)?.authState.isSignedIn != true
                                && ((model.registry.provider(for: .playStationRemote) as? any HostManagementCapability)?.knownHosts.isEmpty ?? true)
                        )
                    Toggle("Moonlight & Sunshine PCs", isOn: $includeMoonlight)
                        .disabled(((model.registry.provider(for: .moonlight) as? any HostManagementCapability)?.knownHosts.isEmpty ?? true))
                    Toggle("Favorites, Active Services & Quality Preset", isOn: $includeFavoritesAndSettings)
                }

                if let statusMessage {
                    Section("Transfer Status") {
                        Label(
                            statusMessage,
                            systemImage: didSucceed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .foregroundStyle(didSucceed ? .green : .orange)
                    }
                }

                Section {
                    Button {
                        Task { await sendNow() }
                    } label: {
                        HStack {
                            Spacer()
                            if isSending {
                                ProgressView().controlSize(.small)
                            }
                            Label(didSucceed ? "Sent! Send Again" : "Send Selected Accounts to Apple TV", systemImage: "paperplane.fill")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .prismProminentGlassButton()
                    .disabled(isSending || pinInput.trimmingCharacters(in: .whitespacesAndNewlines).count != 6)
                }
            }
            .navigationTitle("Send to Apple TV")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        #if os(macOS) || os(visionOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
        .onAppear {
            if let prefilled = model.activePhoneToTVTarget {
                selectedTarget = prefilled
                manualHost = prefilled.host
                manualPort = "\(prefilled.port)"
                pinInput = prefilled.pin ?? ""
            } else {
                browser.startScanning()
            }
        }
        .onDisappear {
            browser.stopScanning()
            model.activePhoneToTVTarget = nil
        }
    }

    private func sendNow() async {
        isSending = true
        defer { isSending = false }
        statusMessage = nil

        do {
            let payload = await model.exportCompanionPayload(
                includeGFN: includeGFN,
                includeXbox: includeXbox,
                includePlayStation: includePlayStation,
                includeMoonlight: includeMoonlight,
                includeFavoritesAndSettings: includeFavoritesAndSettings
            )
            let targetEndpoint = selectedTarget?.endpoint
            let host = manualHost.trimmingCharacters(in: .whitespacesAndNewlines)
            let port = Int(manualPort.trimmingCharacters(in: .whitespacesAndNewlines)) ?? (selectedTarget?.port ?? 0)
            let summary = try await browser.sendPayload(
                payload,
                host: host,
                port: port,
                pin: pinInput,
                endpoint: targetEndpoint
            )
            didSucceed = true
            statusMessage = summary
        } catch {
            didSucceed = false
            statusMessage = error.localizedDescription
        }
    }
}
#endif
