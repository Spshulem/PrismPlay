import PrismCore
import SwiftUI

public struct FeedbackSheetView: View {
    @Bindable var model: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var category: FeedbackCategory = .general
    @State private var selectedProviderID: ProviderID?
    @State private var message: String = ""
    @State private var reporterName: String = UserDefaults.standard.string(forKey: "prismplay.feedback.savedName") ?? ""
    @State private var contactEmail: String = UserDefaults.standard.string(forKey: "prismplay.feedback.savedEmail") ?? ""
    @State private var includeDiagnostics: Bool = true
    @State private var isSubmitting: Bool = false
    @State private var errorMessage: String?
    @State private var submittedResult: FeedbackSubmitResult?

    public init(model: AppViewModel) {
        self.model = model
    }

    private var diagnostics: FeedbackDiagnostics {
        model.currentFeedbackDiagnostics()
    }

    private var trimmedMessageCount: Int {
        message.trimmingCharacters(in: .whitespacesAndNewlines).count
    }

    private var canSubmit: Bool {
        trimmedMessageCount >= BuildBetterFeedbackClient.minMessageLength
            && trimmedMessageCount <= BuildBetterFeedbackClient.maxMessageLength
            && !isSubmitting
    }

    public var body: some View {
        NavigationStack {
            Group {
                if let submittedResult {
                    confirmationView(for: submittedResult)
                } else {
                    feedbackForm
                }
            }
            .navigationTitle("Send Feedback")
            #if os(iOS) || os(visionOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if submittedResult == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                        .disabled(isSubmitting)
                    }

                    ToolbarItem(placement: .confirmationAction) {
                        Button {
                            Task { await submitFeedback() }
                        } label: {
                            if isSubmitting {
                                ProgressView()
                            } else {
                                Text("Send")
                            }
                        }
                        .disabled(!canSubmit)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 560)
        #endif
        .onAppear {
            if selectedProviderID == nil {
                selectedProviderID = model.feedbackInitialProviderID
            }
        }
    }

    private var feedbackForm: some View {
        Form {
            Section {
                Picker("Category", selection: $category) {
                    ForEach(FeedbackCategory.allCases) { item in
                        Label(item.title, systemImage: item.sfSymbol)
                            .tag(item)
                    }
                }

                Picker("Service", selection: $selectedProviderID) {
                    Text("General / All Services")
                        .tag(Optional<ProviderID>.none)
                    ForEach(model.registry.providers, id: \.descriptor.id) { provider in
                        Text(provider.descriptor.displayName)
                            .tag(Optional(provider.descriptor.id))
                    }
                }
            } header: {
                Text("What's this about?")
            }

            Section {
                #if os(tvOS)
                TextField(
                    "Tell us what happened, which game or console you used, or what you'd love to see next…",
                    text: $message,
                    axis: .vertical
                )
                .lineLimit(3 ... 8)
                #else
                ZStack(alignment: .topLeading) {
                    if message.isEmpty {
                        Text("Tell us what happened, which game or console you used, or what you'd love to see next…")
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 4)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $message)
                        .frame(minHeight: 130)
                        .scrollContentBackground(.hidden)
                }
                #endif
            } header: {
                Text("Your Feedback")
            } footer: {
                HStack {
                    Text("Sent to the Context Limit team to help improve \(AppBrandInfo.appName).")
                    Spacer()
                    Text("\(trimmedMessageCount) / \(BuildBetterFeedbackClient.maxMessageLength)")
                        .foregroundStyle(
                            trimmedMessageCount > BuildBetterFeedbackClient.maxMessageLength
                                ? Color.red
                                : Color.secondary
                        )
                        .monospacedDigit()
                }
            }

            Section {
                TextField("Name (optional)", text: $reporterName)
                    #if os(iOS) || os(visionOS)
                    .textContentType(.name)
                    #endif
                    .onChange(of: reporterName) { _, newValue in
                        UserDefaults.standard.set(newValue, forKey: "prismplay.feedback.savedName")
                    }

                TextField("Email (optional)", text: $contactEmail)
                    #if os(iOS) || os(visionOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .textContentType(.emailAddress)
                    #endif
                    .autocorrectionDisabled()
                    .onChange(of: contactEmail) { _, newValue in
                        UserDefaults.standard.set(newValue, forKey: "prismplay.feedback.savedEmail")
                    }
            } header: {
                Text("Optional Reply Info")
            } footer: {
                Text("Optional — only used if you'd like a follow-up from Context Limit.")
            }

            Section {
                Toggle("Include App & Device Info", isOn: $includeDiagnostics)
            } header: {
                Text("Diagnostics")
            } footer: {
                VStack(alignment: .leading, spacing: 4) {
                    if includeDiagnostics {
                        Text(diagnostics.summaryLine)
                            .font(.caption)
                    }
                    Text("Never includes account tokens, passwords, or personal data.")
                }
            }

            if let errorMessage {
                Section {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(errorMessage)
                            .font(.callout)
                            .foregroundStyle(.primary)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section {
                Button {
                    Task { await submitFeedback() }
                } label: {
                    HStack(spacing: 8) {
                        if isSubmitting {
                            ProgressView()
                        } else {
                            Image(systemName: "paperplane.fill")
                        }
                        Text(isSubmitting ? "Sending Feedback…" : "Send Feedback")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
                }
                .prismProminentGlassButton()
                .disabled(!canSubmit)
            }
        }
        #if !os(tvOS)
        .formStyle(.grouped)
        #endif
    }

    private func confirmationView(for result: FeedbackSubmitResult) -> some View {
        let isQueued = (result == .queuedOffline)
        return VStack(spacing: 18) {
            Spacer()

            Image(systemName: isQueued ? "icloud.and.arrow.up" : "checkmark.seal.fill")
                .font(.system(size: 52))
                .foregroundStyle(isQueued ? .blue : .green)

            Text(isQueued ? "Saved for Delivery" : "Feedback Sent")
                .font(.title2.bold())

            Text(
                isQueued
                    ? "You appear to be offline. \(AppBrandInfo.appName) saved your note and will send it automatically once you're reconnected."
                    : "Thanks for helping improve \(AppBrandInfo.appName). Your note was sent directly to the Context Limit team."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380)

            Button("Done") {
                dismiss()
            }
            .prismProminentGlassButton()
            .padding(.top, 6)

            Spacer()
        }
        .padding(28)
    }

    @MainActor
    private func submitFeedback() async {
        errorMessage = nil
        isSubmitting = true
        defer { isSubmitting = false }

        let serviceName = selectedProviderID.flatMap { model.registry.provider(for: $0)?.descriptor.displayName }
        let submission = FeedbackSubmission(
            category: category,
            message: message,
            reporterName: reporterName,
            contactEmail: contactEmail,
            relatedService: serviceName,
            diagnostics: includeDiagnostics ? diagnostics : nil
        )

        let result = await model.feedbackClient.submit(submission)
        switch result {
        case .sent, .queuedOffline:
            withAnimation(.easeInOut(duration: 0.2)) {
                submittedResult = result
            }
        case let .validationError(reason):
            errorMessage = reason
        }
    }
}
