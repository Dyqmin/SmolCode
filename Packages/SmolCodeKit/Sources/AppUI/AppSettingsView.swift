import AppCore
import AppKit
import Dictation
import Layouts
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window. Values live in the app's own UserDefaults (never in `~/.claude`).
public struct AppSettingsView: View {
    @AppStorage("terminalByDefault") private var terminalByDefault = false
    @AppStorage(AppModel.nextStepToolKey) private var nextStepTool = true
    @AppStorage(NestedSessionCoordinator.nestedSessionsKey) private var nestedSessions = true
    @AppStorage(NestedOfferPolicy.key) private var nestedOffers = NestedOfferPolicy.ask
    @AppStorage(AppearanceMode.key) private var appearance: AppearanceMode = .dark
    @AppStorage(ThemeStore.selectionKey) private var presetID = ThemeStore.defaultPresetID
    @AppStorage(ThemeStore.codeSelectionKey) private var codePresetID = ThemeStore.inheritID
    @AppStorage(ThemeStore.codeAppearanceKey) private var codeAppearance = ThemeStore.inheritID
    @State private var themes = ThemeStore(folder: AppPaths.launch.themes)
    @AppStorage(DictationModel.engineKey) private var dictationEngine = DictationEngineID.parakeet
    @AppStorage(DictationModel.languageKey) private var dictationLanguage = DictationModel.defaultLanguage
    @AppStorage(DictationModel.tidyKey) private var tidyEnglish = true

    public init() {}

    public var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                Text("Dark").tag(AppearanceMode.dark)
                Text("Light").tag(AppearanceMode.light)
                Text("Match system").tag(AppearanceMode.system)
            }
            Picker("Theme", selection: $presetID) {
                ForEach(themes.presets) { Text($0.name).tag($0.id) }
            }
            Picker("Code theme", selection: $codePresetID) {
                Text("Inherit").tag(ThemeStore.inheritID)
                Divider()
                ForEach(themes.presets) { Text($0.name).tag($0.id) }
            }
            Picker("Code appearance", selection: $codeAppearance) {
                Text("Inherit").tag(ThemeStore.inheritID)
                Divider()
                Text("Dark").tag(AppearanceMode.dark.rawValue)
                Text("Light").tag(AppearanceMode.light.rawValue)
                Text("Match system").tag(AppearanceMode.system.rawValue)
            }
            Text("Colors, fonts and sizes as data (ADR 0089); macOS draws with the system's colors and Liquid Glass. The code theme and appearance apply to the Files panel and Find in Files; Inherit uses the ones above. Add your own as JSON in Application Support › \(AppIdentity.supportFolderName) › Themes: only the tokens you change, the rest comes from Stone.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Use the terminal by default for all Sessions", isOn: $terminalByDefault)
            Text("Headless (claude -p) with the native composer is the default. Turn this on if headless usage stops drawing from your subscription, or if you prefer the terminal. Each Session can still switch between turns.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("End turns with a Next step card", isOn: $nextStepTool)
            Text("The agent gets a wrap_up tool and calls it at the end of a turn that did work: a short recap, and a question with answers to click when the next move is yours. It costs one more request per such turn. Applies from a Session's next start; with Codex, a Session started while this was off never gets it. Sessions in the terminal don't either.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Let the agent start nested Sessions", isOn: $nestedSessions)
            Text("The agent gets a start_session tool: it starts another Session when you ask for one, and otherwise shows a card you can start or dismiss. If you write about something else while Claude works, it can move that work to its own Session and answer you. When a nested Session is done, its report goes back to the one that started it. Applies from a Session's next start; with Codex, a Session started while this was off never gets it. Sessions in the terminal don't either.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("When you name a task for its own Session", selection: $nestedOffers) {
                ForEach(NestedOfferPolicy.allCases) { Text($0.title).tag($0) }
            }
            .disabled(!nestedSessions)
            Text("Claude asks “Start this in its own Session?” before it starts one. Applies at once. Tasks Claude suggests itself always show a card.")
                .font(.ui(.caption)).foregroundStyle(.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Section {
                ForEach(AttentionSound.allCases) { SoundPicker(sound: $0) }
            } header: {
                Text("Sounds")
            } footer: {
                Text("Played when a Session this app runs starts needing you, or finishes a turn you haven’t seen. Off until you choose a macOS sound or an audio file on this Mac.")
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                Picker("Engine", selection: $dictationEngine) {
                    ForEach(DictationEngineID.allCases) { Text($0.title).tag($0) }
                }
                Text(dictationEngine.summary).font(.ui(.caption)).foregroundStyle(.textSecondary)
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
                    .font(.ui(.caption)).foregroundStyle(.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            UpdatesSettingsSection()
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
