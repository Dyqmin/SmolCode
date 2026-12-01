import AppCore
import AppKit
import Dictation
import Layouts
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window. Values live in the app's own UserDefaults (never in `~/.claude`).
public struct AppSettingsView: View {
    @AppStorage("terminalByDefault") private var terminalByDefault = false
    @AppStorage("surfaceStyle") private var surface: SurfaceStyle = .ink
    @AppStorage(ThemeStore.selectionKey) private var presetID = ThemeStore.defaultPresetID
    @State private var themes = ThemeStore(folder: ThemeStore.defaultFolder)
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
            Picker("Theme", selection: $presetID) {
                ForEach(themes.presets) { Text($0.name).tag($0.id) }
            }
            Text("Colors, fonts and sizes as data (ADR 0089). Add your own as JSON in Application Support › \(AppIdentity.supportFolderName) › Themes: only the tokens you change, the rest stays default.")
                .font(.ui(.caption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Use the terminal by default for all Sessions", isOn: $terminalByDefault)
            Text("Headless (claude -p) with the native composer is the default. Turn this on if headless usage stops drawing from your subscription, or if you prefer the terminal. Each Session can still switch between turns.")
                .font(.ui(.caption)).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Section {
                ForEach(AttentionSound.allCases) { SoundPicker(sound: $0) }
            } header: {
                Text("Sounds")
            } footer: {
                Text("Played when a Session this app runs starts needing you, or finishes a turn you haven’t seen. Off until you choose a macOS sound or an audio file on this Mac.")
                    .font(.ui(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
                    .font(.ui(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Engine", selection: $dictationEngine) {
                    ForEach(DictationEngineID.allCases) { Text($0.title).tag($0) }
                }
                Text(dictationEngine.summary).font(.ui(.caption)).foregroundStyle(.secondary)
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
                    .font(.ui(.caption)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
    }
}

/// One event's sound: None, a macOS sound, or an audio file; the speaker button plays it.
private struct SoundPicker: View {
    let sound: AttentionSound
    @AppStorage private var stored: String
    @State private var player = AttentionSoundPlayer()
    private static let chooseFile = "choose-file"

    init(sound: AttentionSound) {
        self.sound = sound
        _stored = AppStorage(wrappedValue: sound.defaultChoice.stored, sound.settingsKey)
    }

    var body: some View {
        let choice = SoundChoice(stored: stored)
        HStack {
            Picker(sound.title, selection: Binding(
                get: { stored },
                set: { new in
                    if new == Self.chooseFile { pickFile() } else { stored = new; player.play(SoundChoice(stored: new)) }
                })) {
                Text("None").tag("")
                Divider()
                ForEach(SoundChoice.systemNames, id: \.self) { Text($0).tag(SoundChoice.system($0).stored) }
                Divider()
                if case .file = choice { Text(choice.title).tag(stored) }
                Text("Choose File…").tag(Self.chooseFile)
            }
            Button { player.play(choice) } label: { Image(systemName: "speaker.wave.2") }
                .buttonStyle(.borderless)
                .disabled(choice == .none)
                .help("Play")
                .accessibilityLabel("Play the \(sound.title) sound")
        }
    }

    private func pickFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a sound for “\(sound.title)”"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        stored = SoundChoice.file(url.path).stored
        player.play(.file(url.path))
    }
}
