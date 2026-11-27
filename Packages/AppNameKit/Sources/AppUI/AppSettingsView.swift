import Layouts
import SwiftUI

/// The Settings window. Values live in the app's own UserDefaults (never in `~/.claude`).
public struct AppSettingsView: View {
    @AppStorage("terminalByDefault") private var terminalByDefault = false
    @AppStorage("surfaceStyle") private var surface: SurfaceStyle = .ink

    public init() {}

    public var body: some View {
        Form {
            Picker("Appearance", selection: $surface) {
                Text("Ink (always dark)").tag(SurfaceStyle.ink)
                Text("System (light or dark)").tag(SurfaceStyle.system)
            }
            Toggle("Use the terminal by default for all Sessions", isOn: $terminalByDefault)
            Text("Headless (claude -p) with the native composer is the default. Turn this on if headless usage stops drawing from your subscription, or if you prefer the terminal. Each Session can still switch between turns.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}
