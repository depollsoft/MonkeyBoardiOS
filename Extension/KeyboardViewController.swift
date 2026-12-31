import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private lazy var keyboard = KeyboardView(
        frame: .zero,
        userDictionary: UserDictionary(),
        phraseLearning: .shared,
        ownEmails: .shared,
        emailUsage: .shared
    )
    private var height: NSLayoutConstraint?
    private var keyboardTop: NSLayoutConstraint?
    private var hasAppeared = false
    private var sizedDocumentID: UUID?
    private var remeasureOffset: CGFloat = 0
    private var canRetryPasteLayout = false
    private(set) var remeasureTask: Task<Void, Never>?
    // Milliseconds between height changes after the keyboard becomes visible.
    // They land 0.1, 1, 3 and 7 seconds in. An even count ends on the exact
    // height. Keep the list short: MonkeySSH reloads its keyboard after each
    // change and limits how often it does so.
    var remeasureDelays = [100, 900, 2000, 4000]
    private var access: ProAccess?
    private var expirationTask: Task<Void, Never>?

    var hasProAccess: Bool { access?.isActive(at: .now) == true }

    // StoreKit runs only in the containing app. Refresh on entry, when opening
    // Pro-gated tools, and at the signed expiration date, never on keystroke or
    // pasteboard hot paths.
    func refreshProAccess() {
        expirationTask?.cancel()
        expirationTask = nil
        let previouslyEnabled = access != nil
        access = SharedProAccess.read().flatMap { $0.isActive(at: .now) ? $0 : nil }
        if previouslyEnabled != (access != nil) {
            keyboard.proAccessDidChange()
        }
        guard let expiration = access?.expiration else { return }
        expirationTask = Task { [weak self] in
            while !Task.isCancelled {
                let remaining = expiration.timeIntervalSinceNow
                if remaining <= 0 { break }
                try? await Task.sleep(for: .seconds(remaining + 0.05))
            }
            guard !Task.isCancelled else { return }
            self?.refreshProAccess()
        }
    }

    // Only an installed keyboard can ask UIKit for the supplementary lexicon.
    lazy var lexiconProvider: (@MainActor () async -> [(input: String, text: String)])? = {
        guard Bundle.main.bundleURL.pathExtension == "appex" else { return nil }
        return { [weak self] in
            guard let lexicon = await self?.requestSupplementaryLexicon(), !Task.isCancelled else { return [] }
            return lexicon.entries.map { ($0.userInput, $0.documentText) }
        }
    }()
    private(set) var lexiconTask: Task<Void, Never>?

    private func loadSupplementaryLexicon() {
        guard lexiconTask == nil, let lexiconProvider else { return }
        lexiconTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let entries = await lexiconProvider()
            guard !Task.isCancelled else { return }
            let snapshot = await Task.detached(priority: .utility) { SupplementaryLexicon(entries) }.value
            guard !Task.isCancelled else { return }
            self?.keyboard.setSupplementaryLexicon(snapshot)
        }
    }

    private func forgetSupplementaryLexicon() {
        guard let lexiconTask else { return }
        lexiconTask.cancel()
        self.lexiconTask = nil
        keyboard.setSupplementaryLexicon(nil)
    }

    private var applyingEdit = false
    private var hostIsActive = false
    private var cachedLanguageScope: (docID: UUID?, scope: KeyboardLanguageHistory.Scope?)?

    override func viewDidLoad() {
        super.viewDidLoad()
        access = SharedProAccess.read().flatMap { $0.isActive(at: .now) ? $0 : nil }
        keyboard.host = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostWillResignActive),
            name: .NSExtensionHostWillResignActive, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostDidBecomeActive),
            name: .NSExtensionHostDidBecomeActive, object: nil
        )
        AppThemeOverrideNotifier.startObserving()
        NotificationCenter.default.addObserver(
            self, selector: #selector(themeOverrideDidChange),
            name: .appThemeOverrideDidChange, object: nil
        )
        // iOS skips fully transparent parts of the remote keyboard before hitTest
        // runs. Cover the entire input view, including toolbar gaps and the split,
        // with one alpha step so the system material still shows through.
        view.backgroundColor = UIColor(white: 0.5, alpha: 1.0 / 255)
        hasDictationKey = false
        // The system supplies the remote view's width and outer keyboard margins.
        inputView?.allowsSelfSizing = true
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        let heightConstraint = view.heightAnchor.constraint(equalToConstant: targetHeight(keyboard.preferences))
        heightConstraint.priority = UILayoutPriority(999)
        height = heightConstraint
        preferredContentSize.height = heightConstraint.constant
        let topConstraint = keyboard.topAnchor.constraint(equalTo: view.topAnchor)
        keyboardTop = topConstraint
        NSLayoutConstraint.activate([
            heightConstraint,
            keyboard.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboard.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topConstraint,
            keyboard.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshProAccess()
        updateAppearance()
        hostIsActive = true
        keyboard.startEditing()
        refreshInputSize(for: documentIdentifier)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        loadSupplementaryLexicon()
        remeasureInHost()
        keyboard.showsGlobe = needsInputModeSwitchKey
        keyboard.setClipboardActive(true)
    }

    @objc private func hostDidBecomeActive() {
        // The host can reactivate before a dismissed keyboard leaves its window.
        guard hasAppeared, viewIfLoaded?.window != nil else { return }
        refreshProAccess()
        updateAppearance()
        hostIsActive = true
        keyboard.reloadPreferences()
        loadSupplementaryLexicon()
        refreshInputSize(for: documentIdentifier)
        keyboard.setClipboardActive(true)
        keyboard.setNeedsLayout()
    }

    @objc private func hostWillResignActive() {
        hostIsActive = false
        forgetSupplementaryLexicon()
        cachedLanguageScope = nil
        keyboard.setClipboardActive(false)
        keyboard.cancelActiveTouches()
        keyboard.cancelDictation()
        keyboard.releaseTransientMemory()
        expirationTask?.cancel()
        expirationTask = nil
        AppThemeOverrideStore.shared.suspendExpirationTimer()
    }

    @objc private func themeOverrideDidChange() {
        guard viewIfLoaded?.window != nil else { return }
        keyboard.reloadPreferences()
    }

    override func viewWillDisappear(_ animated: Bool) {
        hasAppeared = false
        hostIsActive = false
        forgetSupplementaryLexicon()
        remeasureTask?.cancel()
        remeasureTask = nil
        cachedLanguageScope = nil
        keyboard.setClipboardActive(false)
        keyboard.cancelActiveTouches()
        keyboard.cancelDictation()
        keyboard.releaseTransientMemory()
        expirationTask?.cancel()
        expirationTask = nil
        AppThemeOverrideStore.shared.suspendExpirationTimer()
        super.viewWillDisappear(animated)
    }

    override func didReceiveMemoryWarning() {
        super.didReceiveMemoryWarning()
        guard isViewLoaded else { return }
        keyboard.releaseCachedMemory()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        applyKeyboardSize(keyboard.preferences)
        // Leave the remeasuring pixels above the keyboard. Resizing it would
        // discard a swipe in progress and rebuild the swipe decoder.
        let surplus = view.bounds.height - (targetHeight(keyboard.preferences) - remeasureOffset)
        let padding = surplus > 0 && surplus <= 1 ? surplus : 0
        if keyboardTop?.constant != padding {
            keyboardTop?.constant = padding
        }
        if hasAppeared {
            keyboard.showsGlobe = needsInputModeSwitchKey
        }
    }

    private func refreshInputSize(for documentID: UUID?) {
        sizedDocumentID = documentID
        applyKeyboardSize(keyboard.preferences)
        if hasAppeared {
            remeasureInHost()
        }
    }

    // After a keyboard or field switch the host app can hide Apple's prediction
    // bar but keep its 44 points reserved, leaving a blank band above our view.
    // The host only rebuilds that layout when our height really changes:
    // invalidating an unchanged size never leaves this process. Nothing here
    // reveals the band, so alternate between one extra pixel and the exact
    // height for the first seconds. The later changes catch a slow handoff, such
    // as the one after this keyboard is updated.
    private func remeasureInHost(retryingPasteLayout: Bool = false) {
        canRetryPasteLayout = false
        remeasureTask?.cancel()
        let pixel = 1 / max(1, traitCollection.displayScale)
        // An interrupted pass may have left us one pixel tall already.
        let grown = remeasureOffset == pixel ? 2 * pixel : pixel
        remeasureTask = Task { [weak self] in
            guard let delays = self?.remeasureDelays else { return }
            let schedule = retryingPasteLayout ? delays.prefix(2) : delays[...]
            for (index, delay) in schedule.enumerated() {
                let offset = index == 0 ? grown : index.isMultiple(of: 2) ? pixel : 0
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self else { return }
                remeasureOffset = offset
                applyKeyboardSize(keyboard.preferences)
            }
            self?.canRetryPasteLayout = !retryingPasteLayout && !Task.isCancelled
        }
    }

    private func targetHeight(_ preferences: KeyboardPreferences) -> CGFloat {
        KeyboardLayout.preferredHeight(
            width: view.bounds.width, compactHeight: traitCollection.verticalSizeClass == .compact,
            height: preferences.height, numberRow: preferences.numbers, oneHanded: preferences.oneHanded
        ) + remeasureOffset
    }

    func applyKeyboardSize(_ preferences: KeyboardPreferences) {
        guard let height else { return }
        let target = targetHeight(preferences)
        if height.constant != target {
            height.constant = target
        }
        if preferredContentSize.height != target {
            preferredContentSize.height = target
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        let documentID = documentIdentifier
        if sizedDocumentID != documentID {
            refreshInputSize(for: documentID)
        } else {
            retryPasteLayout(hasImageOnlyClipboard: keyboard.hasImageOnlyClipboard, hasText: hasText)
        }
        if cachedLanguageScope?.docID != documentID || isSensitiveField {
            cachedLanguageScope = nil
        }
        updateAppearance()
        keyboard.sync()
    }

    // On iOS 27 a copied image can leave 37 points reserved for Paste. Some
    // hosts can release them only after the user moves the caret in the field.
    // UIKit can report that tap as a text change. If the startup checks have
    // finished, ask for one more layout and restore the exact height. Use the
    // Paste button's cached state so a caret move never reads the clipboard.
    func retryPasteLayout(hasImageOnlyClipboard: Bool, hasText: @autoclosure () -> Bool) {
        guard #available(iOS 27, *), canRetryPasteLayout, hasAppeared, hostIsActive,
              !applyingEdit, hasImageOnlyClipboard, hasText() else { return }
        remeasureInHost(retryingPasteLayout: true)
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        retryPasteLayout(hasImageOnlyClipboard: keyboard.hasImageOnlyClipboard, hasText: hasText)
        keyboard.selectionDidChange(duringKeyboardEdit: applyingEdit)
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 18.4, *)
    override func conversationContext(_ context: UIConversationContext?, didChange textInput: (any UITextInput)?) {
        guard hostIsActive, isViewLoaded else { return }
        let document = documentIdentifier
        cachedLanguageScope = isSensitiveField ? nil : (document, Self.languageScope(document: document, context: context))
        keyboard.refreshLanguageSuggestion()
        keyboard.conversationDidChange()
    }
    #endif

    private func updateAppearance() {
        let style: UIUserInterfaceStyle
        switch textDocumentProxy.keyboardAppearance {
        case .dark: style = .dark
        case .light: style = .light
        default: style = .unspecified
        }
        guard keyboard.overrideUserInterfaceStyle != style else { return }
        keyboard.overrideUserInterfaceStyle = style
        keyboard.updateTraitsIfNeeded()
        keyboard.applyTheme()
    }

    var documentIdentifier: UUID? {
        Self.documentIdentifier(from: textDocumentProxy)
    }

    static func documentIdentifier(from proxy: any UITextDocumentProxy) -> UUID? {
        // UIKit declares documentIdentifier as nonnull, but _UITextDocumentInterface
        // can return nil at runtime during startup or textDidChange. Direct property
        // access traps in UUID._unconditionallyBridgeFromObjectiveC(_:).
        let selector = #selector(getter: UITextDocumentProxy.documentIdentifier)
        guard proxy.responds(to: selector),
              let raw = proxy.perform(selector)?.takeUnretainedValue() else {
            return nil
        }
        return (raw as? NSUUID) as UUID?
    }
    var beforeCursor: String? { textDocumentProxy.documentContextBeforeInput }
    var hasText: Bool { textDocumentProxy.hasText }
    var afterCursor: String? { textDocumentProxy.documentContextAfterInput }
    var selectedText: String? { textDocumentProxy.selectedText }
    var hasSelection: Bool { textDocumentProxy.selectedText?.isEmpty == false }
    var capitalization: UITextAutocapitalizationType {
        guard textDocumentProxy.isSecureTextEntry != true else { return .none }
        return textDocumentProxy.autocapitalizationType ?? .sentences
    }
    var returnType: UIReturnKeyType { textDocumentProxy.returnKeyType ?? .default }
    var keyboardType: UIKeyboardType { textDocumentProxy.keyboardType ?? .default }
    var contentType: UITextContentType? { textDocumentProxy.textContentType ?? nil }
    var isSensitiveField: Bool {
        TypingState.isSensitive(contentType: contentType, isSecure: textDocumentProxy.isSecureTextEntry == true)
    }
    var returnEnabled: Bool {
        textDocumentProxy.enablesReturnKeyAutomatically != true || textDocumentProxy.hasText
    }
    var allowsSpellChecking: Bool { textDocumentProxy.spellCheckingType != .no }
    var allowsGrammarChecking: Bool {
        #if compiler(>=6.4)
        if #available(iOS 27.0, macCatalyst 27.0, *) {
            return textDocumentProxy.grammarCheckingType != .no
        }
        #endif
        return true
    }
    var allowsSmartSpacing: Bool { textDocumentProxy.smartInsertDeleteType != .no }
    var smartQuotes: Bool { textDocumentProxy.smartQuotesType == .yes }
    var smartDashes: Bool { textDocumentProxy.smartDashesType == .yes }

    var documentLanguage: String? { textDocumentProxy.documentInputMode?.primaryLanguage }

    func applyKeyboardLanguage(_ tag: String) {
        if primaryLanguage != tag { primaryLanguage = tag }
    }

    func refreshLanguageScope() -> KeyboardLanguageHistory.Scope? {
        cachedLanguageScope = nil
        return languageScope
    }

    var languageScope: KeyboardLanguageHistory.Scope? {
        guard hostIsActive, !isSensitiveField else { return nil }
        let document = documentIdentifier
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.4, *) {
            if let cachedLanguageScope, cachedLanguageScope.docID == document {
                return cachedLanguageScope.scope
            }
            let scope = Self.languageScope(document: document, context: textDocumentProxy.conversationContext ?? nil)
            if let document { cachedLanguageScope = (document, scope) }
            return scope
        }
        #endif
        return document.map(KeyboardLanguageHistory.Scope.document)
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 18.4, *)
    private static func languageScope(document: UUID?, context: UIConversationContext?) -> KeyboardLanguageHistory.Scope? {
        KeyboardLanguageHistory.Scope.resolve(
            document: document, thread: context?.threadIdentifier,
            isJunk: (context as? UIMessageConversationContext)?.isJunk == true
        )
    }
    #endif

    // A composer may be reused across threads without a new document ID.
    // Always consult the live proxy, including when accepting a suggestion.
    var typingConversation: TypingConversation? {
        guard hostIsActive, !isSensitiveField else { return nil }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.4, *), let live = textDocumentProxy.conversationContext ?? nil {
            return Self.makeTypingConversation(from: live)
        }
        #endif
        return nil
    }

    var conversationContext: ConversationSnapshot? {
        guard hostIsActive, !isSensitiveField, contentType?.rawValue.isEmpty != false else { return nil }
        // Suppress stale conversation context on sub-fields (To:/Search/URL bars inside Mail or Messages).
        if [.emailAddress, .webSearch, .URL].contains(keyboardType)
            || [.search, .go, .next].contains(returnType) {
            return nil
        }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.4, *) {
            // Only project message text on demand. A composer can change
            // threads without its document identifier changing.
            if let live = textDocumentProxy.conversationContext ?? nil {
                return Self.makeConversationSnapshot(from: live)
            }
        }
        #endif
        return nil
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 18.4, *)
    static func makeTypingConversation(from context: UIConversationContext) -> TypingConversation? {
        guard !context.threadIdentifier.isEmpty, (context as? UIMessageConversationContext)?.isJunk != true else {
            return nil
        }
        // Secondary recipients can include BCC. Never use identifiers as a
        // fallback for missing names, or read a whole history on each key.
        let selfIDs = context.selfIdentifiers
        let recipients = context.responsePrimaryRecipientIdentifiers.subtracting(selfIDs)
        let entries = context.entries
        guard (1...16).contains(recipients.count), entries.count <= 128 else { return nil }
        let names = context.participantNameByIdentifier
        let givenNames = recipients.compactMap { names[$0]?.givenName }
        let latest = entries.max { $0.sentDate < $1.sentDate }
        if let mail = latest as? UIMailConversationContext.MailEntry,
           mail.kind != .personal && mail.kind != .none { return nil }

        func sentBySelf(_ entry: UIConversationContext.Entry) -> Bool {
            selfIDs.contains(entry.senderIdentifier)
                || (entry as? UIMessageConversationContext.MessageEntry)?.wasSentBySelf == true
        }
        func incoming() -> TypingConversation.Incoming? {
            // Don't fall back past an attachment, self reply, or another
            // participant's subthread to find a message we can answer.
            guard context is UIMessageConversationContext, let latest = latest as? UIMessageConversationContext.MessageEntry,
                  !sentBySelf(latest), recipients.contains(latest.senderIdentifier),
                  latest.dataKind == .text,
                  latest.primaryRecipientIdentifiers.isEmpty || !latest.primaryRecipientIdentifiers.isDisjoint(with: selfIDs),
                  !entries.contains(where: { $0 !== latest && $0.sentDate == latest.sentDate }) else { return nil }
            if let parent = latest.replyThreadIdentifier {
                guard entries.contains(where: { $0.entryIdentifier == parent && sentBySelf($0) }) else { return nil }
            } else if recipients.count != 1 {
                return nil
            }
            return .init(id: latest.entryIdentifier, date: latest.sentDate, text: latest.text)
        }
        return TypingConversation(threadID: context.threadIdentifier, givenNames: givenNames,
                                  incoming: incoming(), isGroup: recipients.count > 1)
    }

    @available(iOS 18.4, *)
    private static func makeConversationSnapshot(from context: UIConversationContext) -> ConversationSnapshot? {
        guard (context as? UIMessageConversationContext)?.isJunk != true else { return nil }
        let nameFormatter = PersonNameComponentsFormatter()
        nameFormatter.style = .short

        func displayName(for identifier: String) -> String {
            if let components = context.participantNameByIdentifier[identifier] {
                let formatted = nameFormatter.string(from: components).trimmingCharacters(in: .whitespacesAndNewlines)
                if !formatted.isEmpty { return formatted }
            }
            return identifier
        }

        let selfIDs = context.selfIdentifiers
        let recipientIDs = context.responsePrimaryRecipientIdentifiers.subtracting(selfIDs)
        let recipients = recipientIDs.map(displayName(for:)).sorted()
        // Do not use the identifier fallback (which can be an address or account ID) for speech.
        let recipientNames = recipientIDs.compactMap { context.participantNameByIdentifier[$0] }
            .map { nameFormatter.string(from: $0) }.sorted()

        let sortedEntries = context.entries.sorted { $0.sentDate < $1.sentDate }

        if let mail = context as? UIMailConversationContext {
            let entries: [ConversationSnapshot.Entry] = sortedEntries.suffix(6).compactMap { entry in
                let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let isSelf = selfIDs.contains(entry.senderIdentifier)
                return ConversationSnapshot.Entry(
                    sender: isSelf ? "Me" : displayName(for: entry.senderIdentifier),
                    isSelf: isSelf,
                    text: text
                )
            }
            let subject = mail.responseSubject.trimmingCharacters(in: .whitespacesAndNewlines)
            return ConversationSnapshot(
                kind: .mail,
                subject: subject.isEmpty ? nil : subject,
                hasCustomSignature: mail.responseHasCustomSignature,
                recipients: recipients, recipientNames: recipientNames,
                recentEntries: entries
            )
        }

        let entries: [ConversationSnapshot.Entry] = sortedEntries.suffix(8).compactMap { entry in
            if let messageEntry = entry as? UIMessageConversationContext.MessageEntry {
                guard messageEntry.dataKind == .text else { return nil }
                let text = messageEntry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let isSelf = messageEntry.wasSentBySelf || selfIDs.contains(messageEntry.senderIdentifier)
                return ConversationSnapshot.Entry(
                    sender: isSelf ? "Me" : displayName(for: messageEntry.senderIdentifier),
                    isSelf: isSelf,
                    text: text
                )
            }
            let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let isSelf = selfIDs.contains(entry.senderIdentifier)
            return ConversationSnapshot.Entry(
                sender: isSelf ? "Me" : displayName(for: entry.senderIdentifier),
                isSelf: isSelf,
                text: text
            )
        }
        return ConversationSnapshot(
            kind: .message,
            subject: nil,
            hasCustomSignature: false,
            recipients: recipients, recipientNames: recipientNames,
            recentEntries: entries
        )
    }
    #endif
    var allowsCorrection: Bool {
        TypingState.allowsCorrection(
            autocorrectionType: textDocumentProxy.autocorrectionType,
            keyboardType: textDocumentProxy.keyboardType,
            contentType: textDocumentProxy.textContentType,
            isSecureTextEntry: textDocumentProxy.isSecureTextEntry == true
        )
    }

    var allowsClipboardHistory: Bool {
        hasFullAccess && TypingState.allowsClipboardHistory(contentType: textDocumentProxy.textContentType,
                                                            isSecure: textDocumentProxy.isSecureTextEntry == true)
    }

    var mathCompletion: UITextMathExpressionCompletionType {
        textDocumentProxy.mathExpressionCompletionType ?? .default
    }

    var smartPeriod: Bool { allowsCorrection && !hasSelection }

    func apply(_ edit: TypingState.Edit) {
        applyingEdit = true
        defer { applyingEdit = false }
        let proxy = textDocumentProxy
        switch edit {
        case let .insert(text): proxy.insertText(text)
        case .delete: proxy.deleteBackward()
        case .replaceSpaceWithPeriod:
            proxy.deleteBackward()
            proxy.insertText(". ")
        }
    }

    func moveCursor(by offset: Int) {
        textDocumentProxy.adjustTextPosition(byCharacterOffset: offset)
    }

    static func isAllowedURL(_ url: URL) -> Bool {
        // App Review guideline 4.4.1: a keyboard may open Settings but no other app.
        url.absoluteString == UIApplication.openSettingsURLString
    }

    func openURL(_ url: URL) -> Bool {
        guard Self.isAllowedURL(url) else { return false }
        // UIScene and UIApplication share an Objective-C selector but take different options types.
        guard let scene = viewIfLoaded?.window?.windowScene else { return false }
        scene.open(url, options: nil, completionHandler: nil)
        return true
    }

    let isPreview = false

    func configureGlobe(_ button: UIControl) {
        button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    }
}
