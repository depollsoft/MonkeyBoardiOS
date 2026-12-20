import SwiftUI

private enum UITestSupport {
    static let isEnabled = ProcessInfo.processInfo.arguments.contains("-uiTesting")
    static let shouldResetOnLaunch = isEnabled && ProcessInfo.processInfo.arguments.contains("-resetUITestState")

    @MainActor
    @discardableResult
    static func resetPersistedState() -> KeyboardPreferences {
        let defaults = UserDefaults.standard
        for key in [
            "keyboardHeight", "toolPlacement", "keyboardTheme",
            "swipeTyping", "smartDictation", "autoCorrect", "autoCapitalize",
            "doubleSpacePeriod", "numberRow", "symbolHints", "splitKeyboard",
            "keyHaptics", "keyClicks", "keyPreview", "symbolHold",
            "settingsUpdatedAt"
        ] {
            defaults.removeObject(forKey: key)
        }
        // Decode canonical defaults independent of volatile argumentDomain overrides (e.g., -autoCorrect NO)
        // so persisted state resets cleanly while KeyboardPreferences.load() still honors launch arguments.
        let clean = (try? JSONDecoder().decode(KeyboardPreferences.self, from: Data("{}".utf8)))
            ?? KeyboardPreferences(defaults: defaults)
        clean.save(to: defaults, syncShared: true)
        UserDictionary.shared.removeAll()
        UIPasteboard.general.items = []
        return clean
    }
}

@main
struct MonkeyBoardApp: App {
    init() {
        if UITestSupport.isEnabled {
            UIView.setAnimationsEnabled(false)
        }
        if UITestSupport.shouldResetOnLaunch {
            UITestSupport.resetPersistedState()
        }
    }

    var body: some Scene {
        WindowGroup {
            PlaygroundScene()
                .tint(Color.tealInk)
        }
    }
}

// Each window owns one document. Building the document updates the view graph, so a @State
// default inside Playground ran twice: the keyboard on screen then reported its height to a
// document the body never read. Building it from onAppear runs once per window.
private struct PlaygroundScene: View {
    @State private var sample: SampleDocument?
    private let relay = CompanionDictationRelay.shared

    var body: some View {
        Group {
            if let sample {
                Playground(sample: sample, relay: relay)
            } else {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()
                    .onAppear {
                        if UITestSupport.isEnabled {
                            UIView.setAnimationsEnabled(false)
                        }
                        sample = SampleDocument()
                    }
            }
        }
        .onOpenURL { url in
            if DictationURL.isDictationLaunch(url) {
                relay.launchFromKeyboardURL(url)
            }
        }
    }
}

private extension Color {
    static let tealInk = Color(uiColor: .monkeyTeal)
}

private struct Playground: View {
    let sample: SampleDocument
    let relay: CompanionDictationRelay
    @State private var showSetup = false
    @State private var showDictionary = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let sizing = sample.sizing
        GeometryReader { geometry in
            let compact = verticalSizeClass == .compact
            let wide = geometry.size.width >= 600
            VStack(spacing: 0) {
                VStack(spacing: compact ? 10 : 22) {
                    HStack(spacing: 10) {
                        ZStack(alignment: .topLeading) {
                            Image("Mark")
                                .resizable()
                                .frame(width: 42, height: 42)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                                .accessibilityHidden(true)
                            if UITestSupport.isEnabled {
                                KeyFrameProbe(document: sample)
                                    .frame(width: 2, height: 2)
                                    .allowsHitTesting(false)
                                Button {
                                    showSetup = false
                                    showDictionary = false
                                    relay.showOverlay = false
                                    sample.resetForUITest()
                                } label: {
                                    Color.black.opacity(0.001)
                                        .frame(width: 42, height: 42)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Reset UI test state")
                                .accessibilityIdentifier("uiTest.reset")
                            }
                        }
                        Text("MonkeyBoard")
                            .font(wide ? .title.bold() : .title3.bold())
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .minimumScaleFactor(0.75)
                            .accessibilityAddTraits(.isHeader)
                            .layoutPriority(1)
                        Spacer(minLength: 0)
                        if relay.status != .inactive {
                            Button {
                                relay.showOverlay = true
                            } label: {
                                Label("Voice Relay", systemImage: "waveform")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .accessibilityLabel("Voice relay active")
                        }
                        HStack(spacing: 4) {
                            Button("Dictionary", systemImage: "text.book.closed") {
                                sample.editor.resignFirstResponder()
                                showDictionary = true
                            }
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                            .accessibilityIdentifier("openDictionary")
                            Button("Settings", systemImage: "slider.horizontal.3") {
                                sample.keyboard.showSettings()
                            }
                            .labelStyle(.iconOnly)
                            .frame(width: 44, height: 44)
                        }
                        Button("Set Up") {
                            sample.editor.resignFirstResponder()
                            showSetup = true
                        }
                        .font(.headline)
                        .fixedSize()
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        SampleEditor(document: sample)
                            .padding(.bottom, 10)
                        if !compact {
                            Divider()
                            HStack(spacing: 10) {
                                Image(systemName: "hand.tap")
                                    .foregroundStyle(Color.tealInk)
                                Text("Swipe to type or hold for a symbol.")
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 0)
                                if wide {
                                    ForEach(["c", "n", "m"], id: \.self) { key in
                                        HStack(spacing: 5) {
                                            Text(key.uppercased())
                                                .font(.subheadline.weight(.medium))
                                                .frame(width: 28, height: 30)
                                                .background(Color(uiColor: .systemGray6), in: .rect(cornerRadius: 7))
                                            Text(Key.text(key).alternate ?? "")
                                                .font(.headline)
                                                .foregroundStyle(Color.tealInk)
                                        }
                                        .padding(.leading, 6)
                                    }
                                }
                            }
                            .font(.subheadline)
                            .padding(.top, 12)
                        }
                    }
                    .padding(compact ? 10 : (wide ? 22 : 16))
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 24))
                }
                .padding(.horizontal, wide ? 38 : 18)
                .padding(.vertical, compact ? 10 : 22)
                SampleKeyboard(document: sample)
                    .frame(height: KeyboardLayout.preferredHeight(
                        width: geometry.size.width + geometry.safeAreaInsets.trailing + geometry.safeAreaInsets.leading,
                        compactHeight: compact, height: sizing.height, numberRow: sizing.numbers
                    ) + 16)
                    .ignoresSafeArea(.container, edges: .horizontal)
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .onAppear {
            sample.reloadPreferences()
            sample.focus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { sample.reloadPreferences() }
        }
        .sheet(isPresented: $showSetup, onDismiss: sample.focus) {
            SetupGuide()
        }
        .sheet(isPresented: $showDictionary, onDismiss: {
            sample.reloadUserDictionary()
            sample.focus()
        }) {
            UserDictionaryView(dictionary: UserDictionary.shared)
        }
        .sheet(isPresented: Binding(
            get: { relay.showOverlay },
            set: { relay.showOverlay = $0 }
        ), onDismiss: sample.focus) {
            VoiceRelaySheet(relay: relay)
        }
    }
}

private struct UserDictionaryView: View {
    let dictionary: UserDictionary
    @Environment(\.dismiss) private var dismiss
    @State private var newWord = ""
    @State private var searchText = ""
    @State private var validationMessage: String?
    @State private var editingOriginal: String?
    @State private var editingText = ""
    @State private var isEditingWord = false
    @State private var confirmClear = false

    private var filteredWords: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return dictionary.words }
        return dictionary.words.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 10) {
                        TextField("Add a word", text: $newWord)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .accessibilityIdentifier("dictionary.addField")
                            .onSubmit(addWord)
                            .onChange(of: newWord) { _, _ in
                                if validationMessage != nil { validationMessage = nil }
                            }
                        Button("Add", action: addWord)
                            .font(.headline)
                            .disabled(newWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            .accessibilityIdentifier("dictionary.addButton")
                    }
                } footer: {
                    if let validationMessage {
                        Text(validationMessage)
                            .foregroundStyle(.red)
                    } else {
                        Text("Words you keep from the suggestion bar when flagged as misspelled are saved here for future autocompletion.")
                    }
                }

                if dictionary.words.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No saved words",
                            systemImage: "text.book.closed",
                            description: Text("Add a word above, or tap a quoted word in the suggestion bar while typing.")
                        )
                        .listRowBackground(Color.clear)
                    }
                } else if filteredWords.isEmpty {
                    Section {
                        ContentUnavailableView.search(text: searchText)
                            .listRowBackground(Color.clear)
                    }
                } else {
                    Section {
                        ForEach(filteredWords, id: \.self) { word in
                            Button {
                                editingOriginal = word
                                editingText = word
                                isEditingWord = true
                            } label: {
                                HStack {
                                    Text(word)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: "pencil")
                                        .font(.footnote)
                                        .foregroundStyle(.tertiary)
                                        .accessibilityHidden(true)
                                }
                            }
                            .accessibilityIdentifier("dictionary.word.\(word)")
                            .accessibilityHint("Tap to edit")
                        }
                        .onDelete { offsets in
                            let selected = offsets.map { filteredWords[$0] }
                            dictionary.remove(selected)
                        }
                    } header: {
                        Text(dictionary.words.count == 1 ? "1 saved word" : "\(dictionary.words.count) saved words")
                    } footer: {
                        Text("Saved words stay on this device and are never sent anywhere. Turn on Allow Full Access in iOS Settings to share them with the installed keyboard.")
                    }

                    if searchText.isEmpty {
                        Section {
                            Button("Clear Dictionary", role: .destructive) {
                                confirmClear = true
                            }
                            .accessibilityIdentifier("dictionary.clearAll")
                        }
                    }
                }
            }
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search words")
            .navigationTitle("Dictionary")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !dictionary.words.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        EditButton()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("dictionary.done")
                }
            }
            .alert("Edit word", isPresented: $isEditingWord) {
                TextField("Word", text: $editingText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Cancel", role: .cancel) {}
                Button("Save") {
                    if let original = editingOriginal {
                        dictionary.update(oldWord: original, to: editingText)
                    }
                }
                .disabled(UserDictionary.normalize(editingText) == nil)
            } message: {
                Text("Change the spelling or capitalization.")
            }
            .confirmationDialog("Remove all saved words?", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("Remove All Words", role: .destructive) {
                    dictionary.removeAll()
                }
            }
            .onAppear {
                dictionary.reload()
            }
        }
    }

    private func addWord() {
        guard let normalized = UserDictionary.normalize(newWord) else {
            validationMessage = "Enter a single word (2 to 35 characters, no spaces, at least one letter)."
            return
        }
        if dictionary.canonicalWord(for: normalized) == normalized {
            validationMessage = "That word is already in your dictionary."
            return
        }
        dictionary.add(normalized)
        newWord = ""
        validationMessage = nil
    }
}

private struct VoiceRelaySheet: View {
    let relay: CompanionDictationRelay
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                VStack(spacing: 6) {
                    Image(systemName: relay.status == .listening ? "waveform" : "mic.fill")
                        .font(.system(size: 32, weight: .semibold))
                        .foregroundStyle(Color.tealInk)
                        .symbolEffect(.variableColor.iterative, isActive: relay.status == .listening)
                    Text(statusTitle)
                        .font(.headline)
                    Text("Switch back to your previous app from the top-left corner to dictate directly inside MonkeyBoard, or finish speaking here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 8)

                Toggle(isOn: Binding(
                    get: { relay.smartCleanup },
                    set: { enabled in
                        relay.smartCleanup = enabled
                        var prefs = KeyboardPreferences.load()
                        prefs.smartDictation = enabled
                        prefs.save(syncShared: true)
                    }
                )) {
                    Label("Smart cleanup (remove fillers and punctuate)", systemImage: "sparkles")
                        .font(.subheadline)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))

                ScrollView {
                    let live = SpeechTranscriptUpdate(
                        finalizedText: relay.finalizedText,
                        volatileText: relay.volatileText,
                        audioLevel: relay.audioLevel
                    ).fullText
                    if live.isEmpty {
                        Text("Speak naturally. Pause, ramble, or self-correct.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(live)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 110)
                .padding(14)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 16))

                HStack(spacing: 12) {
                    if case .listening = relay.status {
                        Button("Finish & Clean", systemImage: "checkmark.circle.fill") {
                            relay.finishRecording()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    } else if case .cleaning = relay.status {
                        ProgressView("Cleaning up…")
                    } else {
                        Button("Speak Again", systemImage: "mic.fill") {
                            relay.launchFromKeyboardURL()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }

                    if case let .ready(cleaned, _, _) = relay.status, !cleaned.isEmpty {
                        Button("Copy", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = cleaned
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                Spacer(minLength: 0)

                Button("End Voice Relay", role: .destructive) {
                    relay.shutdownRelay()
                    dismiss()
                }
                .font(.subheadline)
            }
            .padding(20)
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("On-Device Dictation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Hide") {
                        relay.showOverlay = false
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var statusTitle: String {
        switch relay.status {
        case .inactive: "Voice relay off"
        case .listening: "Listening on device"
        case .cleaning: "Cleaning up transcript…"
        case .ready(_, _, let usedLLM):
            usedLLM ? "Ready to insert (cleaned on device)" : "Ready to insert"
        case .error(let message): message
        }
    }
}

private struct SetupGuide: View {
    private let appVersion = AppVersion.current
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        NavigationStack {
            List {
                Section {
                    step(1, "Open Settings → General → Keyboard → Keyboards.")
                    step(2, "Tap Add New Keyboard and choose MonkeyBoard.")
                    step(3, "In a text field, hold the globe and choose MonkeyBoard.")
                    Button("Open Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            openURL(url)
                        }
                    }
                } header: {
                    Text("Use MonkeyBoard in other apps")
                } footer: {
                    Text("Typing works without Full Access. Turn on Allow Full Access for on-device dictation, the Paste key, and syncing settings and your dictionary with this app. Everything stays on your device.")
                }
                Section("Typing tips") {
                    Label("Slide across letters and lift to type a word. Tap a suggestion to change it or Delete to undo it.", systemImage: "hand.draw")
                    Label("Tap a quoted word in the suggestion bar to keep a spelling and save it to your dictionary.", systemImage: "text.book.closed")
                    Label("Hold a letter until its symbol appears, then lift. Slide away to cancel.", systemImage: "hand.tap")
                    Label("Tap the gear or hold ?123 for layout, typing and feedback.", systemImage: "slider.horizontal.3")
                    Label("Tap the microphone for on-device dictation with automatic filler removal and punctuation.", systemImage: "mic")
                    Label("Hold comma for / or hold period for a punctuation picker.", systemImage: "ellipsis")
                    Label("Slide along either space bar to move the cursor.", systemImage: "arrow.left.and.right")
                    Label("Double-tap Shift for Caps Lock.", systemImage: "capslock")
                }
                Section("English swipe vocabulary") {
                    Text("Adapted from Hermit Dave’s FrequencyWords, based on OpenSubtitles 2018. We filtered fragments, restored contractions and added device vocabulary.")
                        .font(.footnote)
                    Link("FrequencyWords", destination: URL(string: "https://github.com/hermitdave/FrequencyWords")!)
                    Link("Vocabulary license (CC BY-SA 4.0)", destination: URL(string: "https://creativecommons.org/licenses/by-sa/4.0/")!)
                }
                Section("About") {
                    LabeledContent("Version") {
                        Text(appVersion.version)
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Version")
                    .accessibilityValue(appVersion.version)
                    .accessibilityIdentifier("about.version")
                    LabeledContent("Build") {
                        Text(appVersion.build)
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Build")
                    .accessibilityValue(appVersion.build)
                    .accessibilityIdentifier("about.build")
                }
            }
            .navigationTitle("Set Up")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label(text, systemImage: "\(number).circle.fill")
            .labelStyle(.titleAndIcon)
    }
}

// The playground uses the extension's real view, even before it is enabled in Settings.
@MainActor
@Observable
private final class SampleDocument: NSObject, KeyboardHost, UITextViewDelegate {
    let editor = UITextView()
    let writingArea = UIView()
    private let placeholder = UILabel()
    private let actions = UIStackView()
    private let copyButton = UIButton(type: .system)
    private var resetCopy: Task<Void, Never>?
    let keyboard = KeyboardView()
    let isPreview = true
    let hasFullAccess = true
    var sizing = KeyboardPreferences.load()
    private var applyingEdit = false
    @ObservationIgnored private var lexiconReady = false

    override init() {
        super.init()
        editor.accessibilityIdentifier = "sample"
        editor.accessibilityLabel = "Try MonkeyBoard"
        editor.font = .preferredFont(forTextStyle: .title2)
        editor.adjustsFontForContentSizeCategory = true
        editor.textContainer.lineFragmentPadding = 0
        editor.textContainerInset = .zero
        editor.backgroundColor = .clear
        editor.inputView = UIView(frame: .zero)
        editor.inputAssistantItem.leadingBarButtonGroups = []
        editor.inputAssistantItem.trailingBarButtonGroups = []
        editor.autocorrectionType = .no
        editor.smartDashesType = .no
        editor.smartQuotesType = .no
        editor.delegate = self
        configureWritingArea()
        keyboard.host = self
        keyboard.startEditing()
        if UITestSupport.isEnabled {
            Task.detached(priority: .userInitiated) { [weak self] in
                _ = SwipeLexicon.shared
                _ = ContextLanguageModel.shared
                await MainActor.run { self?.lexiconReady = true }
            }
        }
    }

    private func configureWritingArea() {
        let clearButton = UIButton(type: .system)
        clearButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        clearButton.accessibilityLabel = "Clear"
        clearButton.tintColor = .secondaryLabel
        clearButton.addAction(UIAction { [weak self] _ in self?.clear() }, for: .touchUpInside)
        copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        copyButton.accessibilityLabel = "Copy"
        copyButton.addAction(UIAction { [weak self] _ in self?.copyText() }, for: .touchUpInside)
        for button in [copyButton, clearButton] {
            actions.addArrangedSubview(button)
            button.widthAnchor.constraint(equalToConstant: 44).isActive = true
        }
        placeholder.text = "Try holding M for a question mark."
        placeholder.textColor = .label.withAlphaComponent(0.62)
        placeholder.font = editor.font
        placeholder.numberOfLines = 0
        placeholder.adjustsFontForContentSizeCategory = true
        placeholder.isUserInteractionEnabled = false
        for view in [editor, placeholder, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            writingArea.addSubview(view)
        }
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: writingArea.leadingAnchor),
            editor.trailingAnchor.constraint(equalTo: writingArea.trailingAnchor),
            editor.topAnchor.constraint(equalTo: writingArea.topAnchor),
            editor.bottomAnchor.constraint(equalTo: writingArea.bottomAnchor),
            placeholder.leadingAnchor.constraint(equalTo: writingArea.leadingAnchor, constant: 4),
            placeholder.trailingAnchor.constraint(equalTo: writingArea.trailingAnchor),
            placeholder.topAnchor.constraint(equalTo: writingArea.topAnchor),
            actions.trailingAnchor.constraint(equalTo: writingArea.trailingAnchor),
            actions.topAnchor.constraint(equalTo: writingArea.topAnchor),
            actions.heightAnchor.constraint(equalToConstant: 44)
        ])
        updateEditor()
    }

    private func updateEditor() {
        let empty = editor.textStorage.length == 0
        placeholder.isHidden = !empty
        actions.isHidden = empty
        let inset: CGFloat = empty ? 0 : 90
        if inset != editor.textContainerInset.right { editor.textContainerInset.right = inset }
    }

    private func copyText() {
        guard !editor.text.isEmpty else { return }
        UIPasteboard.general.string = editor.text
        copyButton.setImage(UIImage(systemName: "checkmark"), for: .normal)
        UIAccessibility.post(notification: .announcement, argument: "Copied")
        resetCopy?.cancel()
        guard !UITestSupport.isEnabled else { return }
        resetCopy = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        }
    }

    func focus() {
        DispatchQueue.main.async { self.editor.becomeFirstResponder() }
    }

    func clear() {
        editor.text = ""
        updateEditor()
        keyboard.startEditing()
        focus()
    }

    func resetForUITest() {
        resetCopy?.cancel()
        resetCopy = nil
        copyButton.setImage(UIImage(systemName: "doc.on.doc"), for: .normal)
        let clean = UITestSupport.resetPersistedState()
        editor.text = ""
        updateEditor()
        sizing = clean
        keyboard.startEditing()
        keyboard.layoutIfNeeded()
        editor.becomeFirstResponder()
    }

    func keyFramesSnapshot() -> String {
        keyboard.layoutIfNeeded()
        var entries = [String]()
        entries.append("lexicon\t\(lexiconReady ? 1 : 0)")
        func collect(from view: UIView) {
            guard !view.isHidden, view.alpha > 0.01 else { return }
            if let id = view.accessibilityIdentifier,
               id.hasPrefix("key.") || id == "pasteText" || id.hasPrefix("completion.") {
                let rect = view.convert(view.bounds, to: nil)
                if rect.width > 0, rect.height > 0 {
                    entries.append("\(id)\t\(rect.minX),\(rect.minY),\(rect.width),\(rect.height)")
                }
            }
            for subview in view.subviews {
                collect(from: subview)
            }
        }
        collect(from: keyboard)
        return entries.joined(separator: "\n")
    }

    var beforeCursor: String? {
        guard let start = editor.selectedTextRange?.start else { return nil }
        let from = editor.position(from: start, offset: -100) ?? editor.beginningOfDocument
        return editor.textRange(from: from, to: start).flatMap { editor.text(in: $0) }
    }

    var afterCursor: String? {
        guard let end = editor.selectedTextRange?.end else { return nil }
        let to = editor.position(from: end, offset: 2) ?? editor.endOfDocument
        return editor.textRange(from: end, to: to).flatMap { editor.text(in: $0) }
    }
    var hasSelection: Bool { editor.selectedRange.length > 0 }

    var capitalization: UITextAutocapitalizationType { .sentences }
    var allowsCorrection: Bool { true }
    var smartPeriod: Bool { editor.selectedRange.length == 0 }
    var returnType: UIReturnKeyType { .default }

    func apply(_ edit: TypingState.Edit) {
        applyingEdit = true
        defer {
            // UIKeyInput edits can bypass UITextViewDelegate callbacks.
            updateEditor()
            applyingEdit = false
        }
        if !editor.isFirstResponder { editor.becomeFirstResponder() }
        switch edit {
        case let .insert(value): editor.insertText(value)
        case .delete: editor.deleteBackward()
        case .replaceSpaceWithPeriod:
            editor.deleteBackward()
            editor.insertText(". ")
        }
    }

    func moveCursor(by offset: Int) {
        guard let start = editor.selectedTextRange?.start,
              let target = editor.position(from: start, offset: offset) else { return }
        editor.selectedTextRange = editor.textRange(from: target, to: target)
    }

    func applyKeyboardSize(_ preferences: KeyboardPreferences) { sizing = preferences }

    func reloadPreferences() {
        keyboard.reloadPreferences()
        sizing = keyboard.preferences
    }

    func reloadUserDictionary() {
        keyboard.reloadUserDictionary()
    }

    func dismissKeyboard() {
        editor.resignFirstResponder()
    }

    func openURL(_ url: URL) -> Bool {
        UIApplication.shared.open(url)
        return true
    }

    func configureGlobe(_ button: UIControl) {}

    func textViewDidChangeSelection(_ textView: UITextView) {
        if !applyingEdit { keyboard.sync(cursorMoved: true) }
    }

    func textViewDidChange(_ textView: UITextView) {
        updateEditor()
        if !applyingEdit { keyboard.sync() }
    }
}

private struct SampleEditor: UIViewRepresentable {
    let document: SampleDocument
    func makeUIView(context: Context) -> UIView { document.writingArea }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

private struct SampleKeyboard: UIViewRepresentable {
    let document: SampleDocument
    func makeUIView(context: Context) -> KeyboardView { document.keyboard }
    func updateUIView(_ uiView: KeyboardView, context: Context) {}
}

private final class KeyFrameProbeView: UIView {
    var provider: () -> String = { "" }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityIdentifier = "uiTest.keyFrames"
    }

    required init?(coder: NSCoder) { fatalError() }

    override var accessibilityValue: String? {
        get { provider() }
        set {}
    }
}

private struct KeyFrameProbe: UIViewRepresentable {
    let document: SampleDocument

    func makeUIView(context: Context) -> KeyFrameProbeView {
        let view = KeyFrameProbeView()
        view.provider = { [weak document] in document?.keyFramesSnapshot() ?? "" }
        return view
    }

    func updateUIView(_ uiView: KeyFrameProbeView, context: Context) {
        uiView.provider = { [weak document] in document?.keyFramesSnapshot() ?? "" }
    }
}
