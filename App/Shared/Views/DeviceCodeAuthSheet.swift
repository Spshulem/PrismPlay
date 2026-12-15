import CoreImage
import PrismCore
import SwiftUI

#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

public struct DeviceCodeAuthSheet: View {
    public let prompt: DeviceCodePromptInfo
    public let onCancel: () -> Void
    @Environment(\.openURL) private var openURL
    @State private var copiedCode = false

    private static let ciContext = CIContext()

    public init(prompt: DeviceCodePromptInfo, onCancel: @escaping () -> Void) {
        self.prompt = prompt
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(spacing: 18) {
            if let qrCGImage = Self.makeQRCodeCGImage(from: (prompt.verificationURLComplete ?? prompt.verificationURL).absoluteString) {
                Image(decorative: qrCGImage, scale: 1.0)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 176, height: 176)
                    .padding(12)
                    .background(.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(radius: 4, y: 2)
            } else {
                Image(systemName: "qrcode")
                    .font(.system(size: 48))
                    .foregroundStyle(.tint)
            }

            Text("Sign In with Code or QR")
                .font(.title3.bold())

            Text(prompt.detailText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 10) {
                Text(prompt.userCode)
                    .font(.system(size: 28, weight: .bold, design: .monospaced))
                    .tracking(2.5)
                    .textSelection(.enabled)

                Button {
                    copyToClipboard(prompt.userCode)
                    copiedCode = true
                    Task {
                        try? await Task.sleep(for: .seconds(2))
                        copiedCode = false
                    }
                } label: {
                    Image(systemName: copiedCode ? "checkmark.circle.fill" : "doc.on.doc")
                }
                .prismSecondaryGlassButton()
                .help("Copy code")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .prismGlassCard(cornerRadius: 14)

            PrismGlassGroup(spacing: 10) {
                HStack(spacing: 12) {
                    Button {
                        openURL(prompt.verificationURLComplete ?? prompt.verificationURL)
                    } label: {
                        Label("Open Verification Page", systemImage: "safari")
                    }
                    .prismProminentGlassButton()

                    Button("Cancel", role: .cancel, action: onCancel)
                        .prismSecondaryGlassButton()
                }
            }

            TimelineView(.periodic(from: .now, by: 1)) { context in
                let remaining = max(0, Int(prompt.expiresAt.timeIntervalSince(context.date)))
                let mins = remaining / 60
                let secs = remaining % 60
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(String(format: "Waiting for approval · %d:%02d left", mins, secs))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(26)
        .frame(minWidth: 360)
    }

    private func copyToClipboard(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }

    private static func makeQRCodeCGImage(from string: String) -> CGImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator"),
              let data = string.data(using: .utf8)
        else { return nil }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return ciContext.createCGImage(scaled, from: scaled.extent)
    }
}
