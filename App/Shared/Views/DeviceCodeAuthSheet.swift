import PrismCore
import SwiftUI

public struct DeviceCodeAuthSheet: View {
    public let prompt: DeviceCodePromptInfo
    public let onCancel: () -> Void
    @Environment(\.openURL) private var openURL

    public init(prompt: DeviceCodePromptInfo, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "qrcode")
                .font(.system(size: 44))
                .foregroundStyle(.tint)

            Text("Sign In with Device Code")
                .font(.title3.bold())

            Text(prompt.detailText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Text(prompt.userCode)
                .font(.system(size: 34, weight: .bold, design: .monospaced))
                .tracking(3)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                .textSelection(.enabled)

            HStack(spacing: 12) {
                Button("Open Verification Page") {
                    openURL(prompt.verificationURLComplete ?? prompt.verificationURL)
                }
                .buttonStyle(.borderedProminent)

                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.bordered)
            }

            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for confirmation…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(28)
        .frame(minWidth: 360)
    }
}
