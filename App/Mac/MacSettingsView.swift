#if os(macOS)
import SwiftUI

public struct MacSettingsView: View {
    @Bindable var model: AppViewModel

    public init(model: AppViewModel) {
        self.model = model
    }

    public var body: some View {
        TabView {
            VideoLabView(model: model)
                .tabItem {
                    Label("Video & HDR", systemImage: "sparkles.tv")
                }

            SettingsView(model: model)
                .tabItem {
                    Label("Accounts & About", systemImage: "gearshape")
                }
        }
        .frame(width: 660, height: 520)
    }
}
#endif
