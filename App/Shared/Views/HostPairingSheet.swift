import PrismCore
import SwiftUI

public struct HostPairingSheet: View {
    @Bindable var model: AppViewModel
    public let provider: any HostManagementCapability
    @Environment(\.dismiss) private var dismiss

    @State private var hostName = ""
    @State private var hostAddress = ""
    @State private var portText: String
    @State private var pinTargetHost: ManualHostEntry?
    @State private var pinInput = ""
    @State private var accountIDInput = ""
    @State private var isBusy = false

    public init(model: AppViewModel, provider: any HostManagementCapability) {
        self.model = model
        self.provider = provider
        let defaultPort = provider.descriptor.id == .playStationRemote ? "9295" : "47989"
        self._portText = State(initialValue: defaultPort)
    }

    public var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        Task {
                            isBusy = true
                            defer { isBusy = false }
                            await model.discoverHosts(for: provider.descriptor.id)
                        }
                    } label: {
                        HStack {
                            Label("Scan Local Network", systemImage: "dot.radiowaves.left.and.right")
                            Spacer()
                            if isBusy { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(isBusy)
                } header: {
                    Text("Discovery")
                } footer: {
                    Text(provider.descriptor.id == .moonlight
                        ? "Searches for Sunshine / Apollo hosts via _nvstream._tcp Bonjour."
                        : "Broadcasts UDP SRCH probes on port 9302 / 987 for PS5 & PS4 consoles.")
                }

                Section("Add Host Manually") {
                    TextField("Friendly Name (optional)", text: $hostName)
                    TextField("IP Address or Hostname", text: $hostAddress)
                        #if os(iOS)
                        .keyboardType(.numbersAndPunctuation)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                    TextField("Port", text: $portText)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif

                    Button {
                        Task {
                            isBusy = true
                            defer { isBusy = false }
                            let port = Int(portText) ?? (provider.descriptor.id == .playStationRemote ? 9295 : 47989)
                            await model.addManualHost(
                                for: provider.descriptor.id,
                                name: hostName.isEmpty ? nil : hostName,
                                address: hostAddress,
                                port: port
                            )
                            hostName = ""
                            hostAddress = ""
                        }
                    } label: {
                        Label("Add Host", systemImage: "plus.circle.fill")
                    }
                    .disabled(hostAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isBusy)
                }

                Section("Saved & Discovered Hosts") {
                    if provider.knownHosts.isEmpty {
                        ContentUnavailableView(
                            "No Hosts Yet",
                            systemImage: "desktopcomputer.trianglebadge.exclamationmark",
                            description: Text("Tap Scan Local Network or enter your host IP above.")
                        )
                    } else {
                        ForEach(provider.knownHosts) { host in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(host.name)
                                        .font(.headline)
                                    Text("\(host.hostAddress):\(host.port)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    Task { await model.wakeHost(for: provider.descriptor.id, host: host) }
                                } label: {
                                    Image(systemName: "power")
                                }
                                .buttonStyle(.borderless)
                                .help("Wake Host")

                                if host.isPaired {
                                    PrismStatusBadge("Paired", systemImage: "checkmark.seal.fill", tint: .green)
                                } else {
                                    Button("Pair PIN") {
                                        pinInput = ""
                                        pinTargetHost = host
                                    }
                                    .prismSecondaryGlassButton()
                                }
                                Button(role: .destructive) {
                                    Task { await model.removeHost(for: provider.descriptor.id, hostID: host.id) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
            }
            .navigationTitle("\(provider.descriptor.displayName) Hosts")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Pair \(pinTargetHost?.name ?? "Host")", isPresented: Binding(
                get: { pinTargetHost != nil },
                set: { if !$0 { pinTargetHost = nil } }
            )) {
                TextField(
                    provider.descriptor.id == .playStationRemote ? "8-Digit Console PIN" : "4-Digit Sunshine PIN",
                    text: $pinInput
                )
                if provider.descriptor.id == .playStationRemote && !provider.authState.isSignedIn {
                    TextField("PSN Account ID (decimal or 12-char Base64)", text: $accountIDInput)
                }
                Button("Pair") {
                    if let target = pinTargetHost {
                        let code = pinInput
                        let accountOverride = accountIDInput
                        Task {
                            await model.pairHost(
                                for: provider.descriptor.id,
                                hostID: target.id,
                                pin: code,
                                accountIDOverride: accountOverride
                            )
                        }
                    }
                    pinTargetHost = nil
                }
                Button("Cancel", role: .cancel) { pinTargetHost = nil }
            } message: {
                Text(provider.descriptor.id == .playStationRemote
                    ? "Enter the 8-digit pairing number shown in PS5 Settings > System > Remote Play > Link Device. Sign in to PSN first or provide your PSN Account ID."
                    : "Enter the 4-digit PIN in your Sunshine / Apollo Web UI to pair this device.")
            }
        }
    }
}
