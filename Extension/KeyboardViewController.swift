import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private let keyboard = KeyboardView()
    private var height: NSLayoutConstraint!
    private var cachedConversation: (docID: UUID?, snapshot: ConversationSnapshot?)?

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboard.host = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostWillResignActive),
            name: .NSExtensionHostWillResignActive, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(hostDidBecomeActive),
            name: .NSExtensionHostDidBecomeActive, object: nil
        )
        // Keep the system material continuous beyond the extension's bounds.
        keyboard.backgroundColor = .clear
        hasDictationKey = false
        keyboard.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(keyboard)
        height = view.heightAnchor.constraint(equalToConstant: 255)
        height.priority = .defaultHigh
        NSLayoutConstraint.activate([
            height,
            keyboard.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboard.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboard.topAnchor.constraint(equalTo: view.topAnchor),
            keyboard.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        keyboard.startEditing()
        applyKeyboardSize(keyboard.preferences)
        updateAppearance()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        keyboard.setClipboardActive(true)
    }

    @objc private func hostDidBecomeActive() {
        if viewIfLoaded?.window != nil { keyboard.setClipboardActive(true) }
    }

    @objc private func hostWillResignActive() {
        cachedConversation = nil
        keyboard.setClipboardActive(false)
        keyboard.cancelDictation()
    }

    override func viewWillDisappear(_ animated: Bool) {
        cachedConversation = nil
        keyboard.setClipboardActive(false)
        keyboard.cancelDictation()
        super.viewWillDisappear(animated)
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        applyKeyboardSize(keyboard.preferences)
        keyboard.showsGlobe = needsInputModeSwitchKey
    }

    func applyKeyboardSize(_ preferences: KeyboardPreferences) {
        height.constant = KeyboardLayout.preferredHeight(
            width: view.bounds.width, compactHeight: traitCollection.verticalSizeClass == .compact,
            height: preferences.height, numberRow: preferences.numbers
        )
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        if cachedConversation?.docID != textDocumentProxy.documentIdentifier {
            cachedConversation = nil
        }
        updateAppearance()
        keyboard.sync()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        keyboard.sync(cursorMoved: true)
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 18.4, *)
    override func conversationContext(_ context: UIConversationContext?, didChange textInput: (any UITextInput)?) {
        cachedConversation = (
            docID: textDocumentProxy.documentIdentifier,
            snapshot: context.flatMap(Self.makeConversationSnapshot(from:))
        )
    }
    #endif

    private func updateAppearance() {
        switch textDocumentProxy.keyboardAppearance {
        case .dark: keyboard.overrideUserInterfaceStyle = .dark
        case .light: keyboard.overrideUserInterfaceStyle = .light
        default: keyboard.overrideUserInterfaceStyle = .unspecified
        }
    }

    var documentIdentifier: UUID? { textDocumentProxy.documentIdentifier }
    var beforeCursor: String? { textDocumentProxy.documentContextBeforeInput }
    var afterCursor: String? { textDocumentProxy.documentContextAfterInput }
    var selectedText: String? { textDocumentProxy.selectedText }
    var hasSelection: Bool { textDocumentProxy.selectedText?.isEmpty == false }
    var capitalization: UITextAutocapitalizationType {
        guard textDocumentProxy.isSecureTextEntry != true else { return .none }
        return textDocumentProxy.autocapitalizationType ?? .sentences
    }
    var returnType: UIReturnKeyType { textDocumentProxy.returnKeyType ?? .default }
    var keyboardType: UIKeyboardType { textDocumentProxy.keyboardType ?? .default }
    var isSensitiveField: Bool {
        if textDocumentProxy.isSecureTextEntry == true { return true }
        guard let contentType = textDocumentProxy.textContentType else { return false }
        return contentType == .password
            || contentType == .newPassword
            || contentType == .oneTimeCode
            || contentType == .creditCardNumber
    }

    var conversationContext: ConversationSnapshot? {
        guard !isSensitiveField else { return nil }
        // Suppress stale conversation context on sub-fields (To:/Search/URL bars inside Mail or Messages).
        if [.emailAddress, .webSearch, .URL].contains(keyboardType)
            || [.search, .go, .next].contains(returnType) {
            return nil
        }
        #if !targetEnvironment(macCatalyst)
        if #available(iOS 18.4, *) {
            if let cached = cachedConversation, cached.docID == textDocumentProxy.documentIdentifier {
                return cached.snapshot
            }
            if let live = textDocumentProxy.conversationContext ?? nil {
                let snapshot = Self.makeConversationSnapshot(from: live)
                cachedConversation = (docID: textDocumentProxy.documentIdentifier, snapshot: snapshot)
                return snapshot
            }
        }
        #endif
        return nil
    }

    #if !targetEnvironment(macCatalyst)
    @available(iOS 18.4, *)
    private static func makeConversationSnapshot(from context: UIConversationContext) -> ConversationSnapshot? {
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
                recipients: recipients,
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
            recipients: recipients,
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

    var smartPeriod: Bool { allowsCorrection && !hasSelection }

    func apply(_ edit: TypingState.Edit) {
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

    func openURL(_ url: URL) -> Bool {
        guard url.absoluteString == UIApplication.openSettingsURLString else { return false }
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
