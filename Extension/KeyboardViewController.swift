import UIKit

final class KeyboardViewController: UIInputViewController, KeyboardHost {
    private let keyboard = KeyboardView()
    private var height: NSLayoutConstraint!

    override func viewDidLoad() {
        super.viewDidLoad()
        keyboard.host = self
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
        updateAppearance()
        keyboard.sync()
    }

    override func selectionDidChange(_ textInput: (any UITextInput)?) {
        keyboard.sync(cursorMoved: true)
    }

    private func updateAppearance() {
        switch textDocumentProxy.keyboardAppearance {
        case .dark: keyboard.overrideUserInterfaceStyle = .dark
        case .light: keyboard.overrideUserInterfaceStyle = .light
        default: keyboard.overrideUserInterfaceStyle = .unspecified
        }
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
        // Allow opening Settings even when Full Access is off so the Full Access prompt button can try it.
        if !hasFullAccess && url.absoluteString != UIApplication.openSettingsURLString {
            return false
        }
        let selector = #selector(URLOpeningResponder.openURL(_:options:completionHandler:))
        var responder: UIResponder? = self
        while let current = responder {
            if current.responds(to: selector) {
                // Dispatch through objc_msgSend via an @objc protocol instead of casting an IMP,
                // which would fail pointer authentication (PAC) on arm64e devices.
                (current as AnyObject).openURL?(url, options: [:], completionHandler: nil)
                return true
            }
            responder = current.next
        }
        return false
    }

    let isPreview = false

    func configureGlobe(_ button: UIControl) {
        button.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
    }
}

@objc private protocol URLOpeningResponder {
    @objc(openURL:options:completionHandler:)
    optional func openURL(
        _ url: URL,
        options: [UIApplication.OpenExternalURLOptionsKey: Any],
        completionHandler: ((Bool) -> Void)?
    )
}
