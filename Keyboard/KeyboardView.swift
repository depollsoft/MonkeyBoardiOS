import UIKit

@MainActor
protocol KeyboardHost: AnyObject {
    var beforeCursor: String? { get }
    var afterCursor: String? { get }
    var hasSelection: Bool { get }
    var capitalization: UITextAutocapitalizationType { get }
    var smartPeriod: Bool { get }
    var returnType: UIReturnKeyType { get }
    func changeLayout(to tools: ToolPlacement)
    func startDictation()
    func apply(_ edit: TypingState.Edit)
    func moveCursor(by offset: Int)
    func configureGlobe(_ button: UIControl)
}

final class KeyboardView: UIView, UIInputViewAudioFeedback {
    weak var host: KeyboardHost?
    var enableInputClicksWhenVisible: Bool { true }
    var showsGlobe = false {
        didSet { if oldValue != showsGlobe { setNeedsLayout() } }
    }

    var tools = ToolPlacement.current {
        didSet {
            guard oldValue != tools else { return }
            ToolPlacement.current = tools
            setNeedsLayout()
            host?.changeLayout(to: tools)
        }
    }
    private let suggestions = SuggestionBar()
    private let layoutButton = UIButton(type: .system)
    private var autoSpaceContext: String?
    private var panel: UIView?
    private var state = TypingState()
    private var buttons = [KeyButton]()
    private var lastLayout: KeyboardLayout?
    private var lastReturnType = UIReturnKeyType.default

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.16, alpha: 1)
                : UIColor(red: 0.875, green: 0.885, blue: 0.91, alpha: 1)
        }
        layoutButton.setImage(UIImage(systemName: "ellipsis"), for: .normal)
        layoutButton.tintColor = .secondaryLabel
        layoutButton.accessibilityLabel = "Keyboard layout"
        layoutButton.addAction(UIAction { [weak self] _ in self?.showLayoutMenu() }, for: .touchUpInside)
        addSubview(layoutButton)
        // UIKit's paste control snapshots its colors and size when it is created.
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitPreferredContentSizeCategory.self]) {
            (view: KeyboardView, _: UITraitCollection) in
            view.lastLayout = nil
            view.setNeedsLayout()
        }
        addSubview(suggestions)
        suggestions.onChoose = { [weak self] context, word in self?.choose(context, word: word) }
        layer.cornerCurve = .continuous
        layer.cornerRadius = 30
        layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 10 else { return }
        let layout = KeyboardLayout(size: bounds.size, layer: state.layer, showsGlobe: showsGlobe, tools: tools)
        let margin = min(80, max(10, (bounds.width - 640) * 0.26))
        layoutButton.isHidden = panel != nil || !layout.split || tools == .toolbar
        layoutButton.frame = CGRect(x: margin, y: 4, width: 48, height: 44)
        if layout.split {
            let width = min(350, bounds.width / 2 - margin - 22)
            suggestions.frame = CGRect(x: bounds.width - width - margin, y: 4, width: width, height: 44)
        } else {
            let inset: CGFloat = tools == .toolbar ? 54 : 6
            suggestions.frame = CGRect(x: inset, y: 4, width: bounds.width - inset * 2, height: 44)
        }
        let rebuild = lastLayout?.size.width != bounds.width || tools != lastLayout?.tools || layout.split != lastLayout?.split || layout.layer != lastLayout?.layer ||
            layout.showsGlobe != lastLayout?.showsGlobe
        guard rebuild || lastLayout?.size != bounds.size else { return }
        lastLayout = layout
        let placements = layout.placements()
        if rebuild {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = placements.map { placement in
                let button = KeyButton(key: placement.key, inToolbar: tools == .toolbar && layout.split && [.voice, .paste].contains(placement.key))
                button.onLayoutMenu = { [weak self] in self?.showLayoutMenu() }
                button.onPaste = { [weak self] text in
                    guard let self else { return }
                    self.host?.apply(.insert(text))
                    self.sync(cursorMoved: true)
                }
                button.onPress = { [weak self] key in self?.press(key) }
                button.onMoveCursor = { [weak self] offset in
                    self?.host?.moveCursor(by: offset)
                    self?.sync(cursorMoved: true)
                }
                if placement.key == .globe { host?.configureGlobe(button) }
                addSubview(button)
                return button
            }
            if let panel {
                buttons.forEach { $0.isHidden = true }
                bringSubviewToFront(panel)
            }
            refreshKeys()
        }
        for (button, placement) in zip(buttons, placements) {
            button.frame = placement.frame
        }
    }

    func startEditing() {
        dismissPanel()
        autoSpaceContext = nil
        state = TypingState()
        setNeedsLayout()
        sync(cursorMoved: true)
        refreshKeys()
    }

    func sync(cursorMoved: Bool = false) {
        guard let host else { return }
        let previous = state.shift
        if cursorMoved {
            state.movedCursor()
            autoSpaceContext = nil
        }
        state.updateCapitalization(before: host.beforeCursor, style: host.capitalization)
        if previous != state.shift || host.returnType != lastReturnType { refreshKeys() }
        suggestions.update(wordContext)
    }

    private var wordContext: WordContext? {
        guard let host, state.layer == .letters else { return nil }
        return WordContext(before: host.beforeCursor, after: host.afterCursor,
                           selected: host.hasSelection, shift: state.shift)
    }

    private func choose(_ context: WordContext, word: String) {
        guard let host, wordContext == context else { return }
        let edit = context.edit(for: word)
        for _ in 0..<edit.deletions { host.apply(.delete) }
        if !edit.text.isEmpty { host.apply(.insert(edit.text)) }
        sync(cursorMoved: true)
        if edit.text.hasSuffix(" ") { autoSpaceContext = word + " " }
    }

    private func press(_ key: Key) {
        guard let host else { return }
        if key == .voice {
            host.startDictation()
            return
        }
        if key == .paste {
            showPasteHelp()
            return
        }
        let previous = state
        let edit = state.press(key, before: host.beforeCursor, smartPeriod: host.smartPeriod,
                               at: ProcessInfo.processInfo.systemUptime)
        if let edit {
            if case let .insert(value) = edit, [".", ",", "!", "?", ":", ";", "…"].contains(value),
               let suffix = autoSpaceContext, host.beforeCursor?.hasSuffix(suffix) == true,
               !host.hasSelection {
                host.apply(.delete)
            }
            autoSpaceContext = nil
            host.apply(edit)
            state.updateCapitalization(before: host.beforeCursor, style: host.capitalization)
        }
        suggestions.update(wordContext)
        if state.layer != previous.layer {
            setNeedsLayout()
        } else if state.shift != previous.shift {
            refreshKeys()
        }
    }

    private func refreshKeys() {
        lastReturnType = host?.returnType ?? .default
        for button in buttons {
            button.configure(shift: state.shift, layer: state.layer, returnType: lastReturnType)
        }
    }

    private func dismissPanel() {
        suggestions.isHidden = false
        setNeedsLayout()
        panel?.removeFromSuperview()
        panel = nil
        buttons.forEach { $0.isHidden = false }
    }

    private func panelContent(_ title: String, message: String? = nil) -> UIStackView {
        dismissPanel()
        buttons.forEach { $0.isHidden = true }
        suggestions.isHidden = true
        layoutButton.isHidden = true
        let container = UIView()
        container.frame = bounds
        container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        container.accessibilityViewIsModal = true
        addSubview(container)
        panel = container

        let close = UIButton(type: .close)
        close.accessibilityLabel = "Back to keyboard"
        close.addAction(UIAction { [weak self] _ in self?.dismissPanel() }, for: .touchUpInside)
        close.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(close)
        let content = UIStackView()
        content.axis = .vertical
        content.alignment = .fill
        content.spacing = 8
        content.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(content)
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.textAlignment = .center
        heading.accessibilityTraits = .header
        content.addArrangedSubview(heading)
        if let message {
            let label = UILabel()
            label.text = message
            label.textAlignment = .center
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.numberOfLines = 0
            content.addArrangedSubview(label)
            content.setCustomSpacing(14, after: label)
        }
        let width = content.widthAnchor.constraint(equalToConstant: 370)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            close.topAnchor.constraint(equalTo: container.topAnchor, constant: 8),
            close.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            close.heightAnchor.constraint(equalToConstant: 44),
            close.widthAnchor.constraint(equalToConstant: 44),
            content.widthAnchor.constraint(lessThanOrEqualTo: container.widthAnchor, constant: -36),
            width, content.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: container.centerYAnchor)
        ])
        UIAccessibility.post(notification: .screenChanged, argument: heading)
        return content
    }

    func showLayoutMenu() {
        let stack = panelContent("Keyboard layout")
        for option in ToolPlacement.allCases {
            var config = UIButton.Configuration.filled()
            config.title = option.rawValue
            config.image = UIImage(systemName: option == tools ? "checkmark.circle.fill" : option.icon)
            config.imagePadding = 8
            config.baseBackgroundColor = option == tools ? .systemTeal : .secondarySystemGroupedBackground
            config.baseForegroundColor = option == tools ? .black : .label
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.dismissPanel()
                self?.tools = option
            })
            button.heightAnchor.constraint(equalToConstant: 44).isActive = true
            if option == tools { button.accessibilityTraits.insert(.selected) }
            stack.addArrangedSubview(button)
        }
    }

    func showDictationHelp() {
        let stack = panelContent("Apple Dictation", message:
            "Switch to Apple’s keyboard and tap its microphone. Hold the globe to come back here.")
        var config = UIButton.Configuration.filled()
        config.title = "Switch Keyboard"
        config.image = UIImage(systemName: "globe")
        config.imagePadding = 7
        let button = UIButton(configuration: config)
        button.heightAnchor.constraint(equalToConstant: 46).isActive = true
        host?.configureGlobe(button)
        stack.addArrangedSubview(button)
    }

    private func showPasteHelp() {
        _ = panelContent("Paste text", message:
            "Copy some text first. If Paste is unavailable, touch and hold the text field and choose Paste.")
    }
}
