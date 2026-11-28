import Dictation
import Layouts
import SwiftUI

/// The Settings window. Values live in the app's own UserDefaults (never in `~/.claude`).
public struct AppSettingsView: View {
    @AppStorage("terminalByDefault") private var terminalByDefault = false
    @AppStorage("surfaceStyle") private var surface: SurfaceStyle = .ink
    @AppStorage(StatusItem.storageKey) private var statusItems = StatusItem.defaultValue
    @AppStorage(SessionCardsView.shownKey) private var cardsShown = true
    @AppStorage(DictationModel.engineKey) private var dictationEngine = DictationEngineID.parakeet
    @AppStorage(DictationModel.languageKey) private var dictationLanguage = DictationModel.defaultLanguage
    @AppStorage(DictationModel.tidyKey) private var tidyEnglish = true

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
            Section {
                Toggle("Show cards beside the transcript", isOn: $cardsShown)
                ForEach(StatusItem.allCases) { item in
                    Toggle(item.settingTitle, isOn: Binding(
                        get: { StatusItem.shown(statusItems).contains(item) },
                        set: { statusItems = StatusItem.toggled(item, on: $0, in: statusItems) }))
                }
            } header: {
                Text("Session and usage cards")
            } footer: {
                Text("The cards show when the window is wide enough to keep them beside the transcript. Plan limits update after each reply the app runs; click 5h or Week to read them now (no API call). Click Context for the breakdown.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Engine", selection: $dictationEngine) {
                    ForEach(DictationEngineID.allCases) { Text($0.title).tag($0) }
                }
                Text(dictationEngine.summary).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if dictationEngine.needsLanguage {
                    Picker("Language", selection: $dictationLanguage) {
                        ForEach(DictationLanguage.allCases) { Text($0.title).tag($0) }
                    }
                }
                Toggle("Tidy English with Apple Intelligence", isOn: $tidyEnglish)
            } header: {
                Text("Dictation")
            } footer: {
                Text("The mic is left of Send. Filler words (um, yyy, eee) are always removed. Apple Intelligence then tidies English only: it has no Polish. Everything runs on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}
