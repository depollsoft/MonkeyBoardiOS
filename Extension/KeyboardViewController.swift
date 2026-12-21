import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private lazy var keyboard = KeyboardView()
    private var height: NSLayoutConstraint?
    private var hasAppeared = false
    private var applyingEdit = false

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
        let heightConstraint = view.heightAnchor.constraint(equalToConstant: 255)
        heightConstraint.priority = UILayoutPriority(999)
        height = heightConstraint
        NSLayoutConstraint.activate([
            heightConstraint,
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
        hasAppeared = true
        keyboard.showsGlobe = needsInputModeSwitchKey
        keyboard.setClipboardActive(true)
    }

    @objc private func hostDidBecomeActive() {
        guard viewIfLoaded?.window != nil else { return }
        applyKeyboardSize(keyboard.preferences)
        updateAppearance()
        keyboard.setClipboardActive(true)
        keyboard.setNeedsLayout()
    }

    @objc private func hostWillResignActive() {
        keyboard.setClipboardActive(false)
        keyboard.cancelDictation()
        keyboard.releaseTransientMemory()
    }

    override func viewWillDisappear(_ animated: Bool) {
        keyboard.setClipboardActive(false)
        keyboard.cancelDictation()
        keyboard.releaseTransientMemory()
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
        if hasAppeared {
            keyboard.showsGlobe = needsInputModeSwitchKey
        }
    }

    func applyKeyboardSize(_ preferences: KeyboardPreferences) {
        guard let height else { return }
        let target = KeyboardLayout.preferredHeight(
            width: view.bounds.width, compactHeight: traitCollection.verticalSizeClass == .compact,
            height: preferences.height, numberRow: preferences.numbers
        )
        if height.constant != target {
            height.constant = target
        }
    }

    override func textDidChange(_ textInput: (any UITextInput)?) {
        updateAppearance()
        keyboard.sync()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        keyboard.selectionDidChange(duringKeyboardEdit: applyingEdit)
    }

    private func updateAppearance() {
        switch textDocumentProxy.keyboardAppearance {
        case .dark: keyboard.overrideUserInterfaceStyle = .dark
        case .light: keyboard.overrideUserInterfaceStyle = .light
        default: keyboard.overrideUserInterfaceStyle = .unspecified
        }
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
    var afterCursor: String? { textDocumentProxy.documentContextAfterInput }
    var hasSelection: Bool { textDocumentProxy.selectedText?.isEmpty == false }
    var capitalization: UITextAutocapitalizationType {
        guard textDocumentProxy.isSecureTextEntry != true else { return .none }
        return textDocumentProxy.autocapitalizationType ?? .sentences
    }
    var returnType: UIReturnKeyType { textDocumentProxy.returnKeyType ?? .default }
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
