import UIKit

@MainActor
protocol KeyboardHost: AnyObject {
    var beforeCursor: String? { get }
    var afterCursor: String? { get }
    var hasSelection: Bool { get }
    var capitalization: UITextAutocapitalizationType { get }
    var smartPeriod: Bool { get }
    var allowsCorrection: Bool { get }
    var returnType: UIReturnKeyType { get }
    var isPreview: Bool { get }
    var hasFullAccess: Bool { get }
    func applyKeyboardSize(_ preferences: KeyboardPreferences)
    func startDictation()
    func dismissKeyboard()
    func apply(_ edit: TypingState.Edit)
    func moveCursor(by offset: Int)
    func configureGlobe(_ button: UIControl)
}

final class KeyboardView: UIView, UIInputViewAudioFeedback {
    weak var host: KeyboardHost?
    var enableInputClicksWhenVisible: Bool { preferences.clicks }
    var showsGlobe = false {
        didSet { if oldValue != showsGlobe { setNeedsLayout() } }
    }

    private(set) var preferences = KeyboardPreferences.load()
    private var impact: UIImpactFeedbackGenerator?
    private let trail = SwipeTrail()
    private var decoder: SwipeDecoder?
    private var swipeInsertion: SwipeInsertion?
    private var correction: (original: String, replacement: String, context: String, following: String)?
    private var keepSpelling = false
    private let suggestions = SuggestionBar()
    private let settingsButton = ToolbarActionButton(systemImage: "gearshape", label: "Keyboard settings")
    private let dismissButton = ToolbarActionButton(systemImage: "keyboard.chevron.compact.down", label: "Hide keyboard", identifier: "key.dismiss")
    private var pinchStartDistance: CGFloat = 0
    private var pinchHandled = false
    private var autoSpaceContext: String?
    private var panel: UIView?
    private var state = TypingState()
    private var buttons = [KeyButton]()
    private var lastLayout: KeyboardLayout?
    private var lastReturnType = UIReturnKeyType.default
    private var letterTop: CGFloat = 0
    private var toolbarBottom: CGFloat = 0
    private var keyPitch: CGFloat = 44

    override init(frame: CGRect) {
        super.init(frame: frame)
        Task.detached(priority: .userInitiated) { _ = SwipeLexicon.shared }
        backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(white: 0.16, alpha: 1)
                : UIColor(red: 0.875, green: 0.885, blue: 0.91, alpha: 1)
        }
        settingsButton.onTap = { [weak self] in
            self?.keyFeedback()
            self?.showSettings()
        }
        addSubview(settingsButton)
        dismissButton.onTap = { [weak self] in
            self?.keyFeedback()
            self?.host?.dismissKeyboard()
        }
        addSubview(dismissButton)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinchRecognized(_:)))
        pinch.cancelsTouchesInView = false
        pinch.delaysTouchesBegan = false
        pinch.delaysTouchesEnded = false
        addGestureRecognizer(pinch)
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
        let layout = KeyboardLayout(size: bounds.size, layer: state.layer, showsGlobe: showsGlobe,
                                    tools: preferences.tools, safeInset: max(safeAreaInsets.left, safeAreaInsets.right),
                                    splitEnabled: preferences.split, numberRow: preferences.numbers,
                                    bottomPadding: host?.isPreview == true ? 16 : 0)
        settingsButton.isHidden = panel != nil
        settingsButton.frame = layout.settingsFrame
        dismissButton.isHidden = panel != nil
        dismissButton.frame = layout.dismissFrame
        suggestions.frame = layout.suggestionFrame
        let rebuild = lastLayout?.size.width != bounds.width || lastLayout?.safeInset != layout.safeInset
            || preferences.tools != lastLayout?.tools || layout.split != lastLayout?.split
            || layout.numberRow != lastLayout?.numberRow
            || layout.layer != lastLayout?.layer || layout.showsGlobe != lastLayout?.showsGlobe
        guard rebuild || lastLayout?.size != bounds.size else { return }
        lastLayout = layout
        let placements = layout.placements()
        toolbarBottom = layout.suggestionFrame.maxY
        let letterPlacements = placements.filter(\.key.isLetter)
        letterTop = letterPlacements.map(\.frame.minY).min() ?? toolbarBottom
        keyPitch = letterPlacements.first?.frame.width ?? 44
        trail.clear(animated: false)
        decoder = layout.layer == .letters ? SwipeDecoder(keys: placements.compactMap { placement in
            guard case .text(let label) = placement.key, placement.key.isLetter else { return nil }
            return (label, placement.frame)
        }) : nil
        if rebuild {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = placements.map { placement in
                let inToolbar = preferences.tools == .toolbar && [.voice, .paste].contains(placement.key)
                let button = KeyButton(key: placement.key, inToolbar: inToolbar)
                if layout.layer == .letters && (placement.key.isLetter || placement.key.isNumber) && preferences.swipe {
                    button.onStroke = { [weak self] event in self?.trackSwipe(event) }
                }
                button.holdMilliseconds = preferences.hold.milliseconds
                button.showsPressPopup = preferences.keyPreview
                button.onFeedback = { [weak self] in self?.keyFeedback() }
                button.onSettings = { [weak self] in self?.showSettings() }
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
            } else {
                bringSubviewToFront(settingsButton)
                bringSubviewToFront(dismissButton)
            }
            refreshKeys()
        }
        for (button, placement) in zip(buttons, placements) {
            button.frame = placement.frame
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { prepareHaptics() }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        guard hit === self, panel == nil else { return hit }
        // Make settings and hide-keyboard buttons forgiving when a tap lands in adjacent empty toolbar space.
        for control in [settingsButton, dismissButton] where !control.isHidden {
            if control.frame.insetBy(dx: -16, dy: -10).contains(point) {
                return control
            }
        }
        // Extend outer margins beside letter/key rows (e.g. left of A, right of L) to the
        // nearest edge button in that row without jumping over Shift/Backspace or into the split gap.
        let rowButtons = buttons.filter {
            !$0.isHidden && $0.frame.minY >= toolbarBottom && point.y >= $0.frame.minY && point.y <= $0.frame.maxY
        }
        if !rowButtons.isEmpty {
            let reach = keyPitch * 0.75
            if let leftmost = rowButtons.min(by: { $0.frame.minX < $1.frame.minX }),
               point.x < leftmost.frame.minX, leftmost.frame.minX - point.x <= reach {
                return leftmost
            }
            if let rightmost = rowButtons.max(by: { $0.frame.maxX < $1.frame.maxX }),
               point.x > rightmost.frame.maxX, point.x - rightmost.frame.maxX <= reach {
                return rightmost
            }
        }
        let spaces = buttons.filter { $0.key == .space && !$0.isHidden }
        guard !spaces.isEmpty else { return hit }
        let minY = spaces.map { $0.frame.minY }.min()! - 6
        guard point.y >= minY && point.y <= bounds.maxY else { return hit }
        if spaces.count == 2 {
            let left = spaces[0].frame.minX < spaces[1].frame.minX ? spaces[0] : spaces[1]
            let right = left === spaces[0] ? spaces[1] : spaces[0]
            if point.x >= left.frame.minX - 4 && point.x <= right.frame.maxX + 4 {
                let distLeft = abs(point.x - min(max(point.x, left.frame.minX), left.frame.maxX))
                let distRight = abs(point.x - min(max(point.x, right.frame.minX), right.frame.maxX))
                return distLeft <= distRight ? left : right
            }
        } else if let space = spaces.first, point.x >= space.frame.minX - 6 && point.x <= space.frame.maxX + 6 {
            return space
        }
        return hit
    }

    @objc private func pinchRecognized(_ recognizer: UIPinchGestureRecognizer) {
        guard bounds.width >= 640, panel == nil else { return }
        switch recognizer.state {
        case .began:
            pinchHandled = false
            pinchStartDistance = Self.touchSpan(recognizer, in: self)
        case .changed:
            guard !pinchHandled, recognizer.numberOfTouches >= 2 else { return }
            let delta = Self.touchSpan(recognizer, in: self) - pinchStartDistance
            if applyPinch(scale: recognizer.scale, distanceDelta: delta) {
                pinchHandled = true
                buttons.forEach { $0.cancelTracking(with: nil) }
            }
        default:
            pinchHandled = false
        }
    }

    private static func touchSpan(_ recognizer: UIPinchGestureRecognizer, in view: UIView) -> CGFloat {
        guard recognizer.numberOfTouches >= 2 else { return 0 }
        let a = recognizer.location(ofTouch: 0, in: view)
        let b = recognizer.location(ofTouch: 1, in: view)
        return hypot(a.x - b.x, a.y - b.y)
    }

    @discardableResult
    func applyPinch(scale: CGFloat, distanceDelta: CGFloat) -> Bool {
        guard bounds.width >= 640, panel == nil else { return false }
        let targetSplit: Bool?
        if preferences.split && scale < 0.78 && distanceDelta < -42 {
            targetSplit = false
        } else if !preferences.split && scale > 1.28 && distanceDelta > 42 {
            targetSplit = true
        } else {
            targetSplit = nil
        }
        guard let targetSplit else { return false }
        preferences.split = targetSplit
        preferences.save(syncShared: true)
        lastLayout = nil
        setNeedsLayout()
        keyFeedback()
        return true
    }

    func reloadPreferences() {
        let latest = KeyboardPreferences.load()
        guard latest != preferences else { return }
        preferences = latest
        impact = nil
        lastLayout = nil
        setNeedsLayout()
        host?.applyKeyboardSize(preferences)
        refreshKeys()
        if currentSwipe == nil {
            suggestions.update(wordContext, autoCorrect: canAutoCorrect)
        }
    }

    func startEditing() {
        dismissPanel()
        reloadPreferences()
        prepareHaptics()
        lastLayout = nil
        autoSpaceContext = nil
        swipeInsertion = nil
        state = TypingState()
        correction = nil
        keepSpelling = false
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
        state.updateCapitalization(before: host.beforeCursor, style: preferences.autoCapitalize ? host.capitalization : .none)
        if previous != state.shift || host.returnType != lastReturnType { refreshKeys() }
        if let correction, host.hasSelection || host.beforeCursor?.hasSuffix(correction.context) != true ||
            (host.afterCursor ?? "").prefix(20) != correction.following {
            self.correction = nil
        }
        if currentSwipe == nil {
            swipeInsertion = nil
            suggestions.update(wordContext, autoCorrect: canAutoCorrect)
        } else if !host.allowsCorrection {
            suggestions.update(nil)
        }
    }

    private var currentSwipe: SwipeInsertion? {
        guard let host, let swipeInsertion,
              swipeInsertion.matches(before: host.beforeCursor, after: host.afterCursor,
                                     selected: host.hasSelection) else { return nil }
        return swipeInsertion
    }

    private func isSwipeEligible(_ points: [CGPoint]) -> Bool {
        guard let first = points.first else { return false }
        if first.y < letterTop {
            // Require meaningful entry into the letter rows so horizontal number-row drags never swipe.
            return points.contains { $0.y >= letterTop + 6 }
        }
        return true
    }

    private func trackSwipe(_ event: KeyButton.Stroke) {
        switch event {
        case .drawing(let points):
            if isSwipeEligible(points) { trail.draw(points, over: self) }
        case .cancelled:
            trail.clear(animated: false)
        case .ended(let points, let originKey, let originFrame):
            trail.clear(animated: true)
            if commitSwipe(points) { return }
            // Fall back to a tap on the starting key when a short near-key drift fails to decode,
            // unless the gesture ended in a cancel zone (toolbar/off-keyboard) or outside letters.
            guard state.layer == .letters, panel == nil,
                  let first = points.first, let last = points.last,
                  bounds.insetBy(dx: -28, dy: -16).contains(last),
                  last.y >= toolbarBottom - 4 else { return }
            let maxDisplacement = points.reduce(CGFloat(0)) { max($0, hypot($1.x - first.x, $1.y - first.y)) }
            if maxDisplacement <= max(originFrame.width * 0.65, 22),
               originFrame.insetBy(dx: -14, dy: -20).contains(last) {
                press(originKey)
            }
        }
    }

    @discardableResult
    func commitSwipe(_ points: [CGPoint]) -> Bool {
        guard let host, let decoder, state.layer == .letters, panel == nil else { return false }
        guard let last = points.last,
              bounds.insetBy(dx: -28, dy: -16).contains(last),
              last.y >= toolbarBottom - 4,
              isSwipeEligible(points) else { return false }
        let words = decoder.candidates(for: points)
        let before = host.beforeCursor
        var effective = state
        if let lastChar = before?.last, ".!?…".contains(lastChar) {
            effective.updateCapitalization(before: (before ?? "") + " ", style: preferences.autoCapitalize ? host.capitalization : .none)
        }
        guard let result = SwipeInsertion(words: words, before: before, after: host.afterCursor,
                                          shift: effective.shift, selected: host.hasSelection) else { return false }
        swipeInsertion = nil
        correction = nil
        keepSpelling = false
        host.apply(.insert(result.text))
        sync(cursorMoved: true)
        showAlternatives(result)
        return true
    }

    private func showAlternatives(_ result: SwipeInsertion) {
        swipeInsertion = result
        guard host?.allowsCorrection == true else {
            suggestions.update(nil)
            return
        }
        suggestions.showSwipe(result) { [weak self] index in
            guard let self, let host = self.host, var active = self.currentSwipe, active.index != index else { return }
            self.keyFeedback()
            self.swipeInsertion = nil
            for _ in active.choices[active.index] { host.apply(.delete) }
            active.select(index)
            host.apply(.insert(active.choices[index]))
            self.sync(cursorMoved: true)
            self.showAlternatives(active)
        }
    }

    private var canAutoCorrect: Bool {
        preferences.autoCorrect && !keepSpelling && host?.allowsCorrection == true
    }

    private var wordContext: WordContext? {
        guard let host, host.allowsCorrection, state.layer == .letters else { return nil }
        return WordContext(before: host.beforeCursor, after: host.afterCursor,
                           selected: host.hasSelection, shift: state.shift)
    }

    private func choose(_ context: WordContext, word: String) {
        guard let host, wordContext == context else { return }
        keyFeedback()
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
        let undo = correction
        correction = nil
        let skipCorrection = keepSpelling
        keepSpelling = false
        if key == .backspace, let undo, !host.hasSelection,
           (host.afterCursor ?? "").prefix(20) == undo.following,
           host.beforeCursor?.hasSuffix(undo.context) == true {
            for _ in undo.replacement { host.apply(.delete) }
            host.apply(.insert(undo.original))
            keepSpelling = true
            sync(cursorMoved: true)
            return
        }
        if let delimiter = key.wordDelimiter, preferences.autoCorrect, !skipCorrection,
           state.layer == .letters, currentSwipe == nil, host.allowsCorrection,
           correctWord(before: delimiter, in: host) { return }
        let swipe = currentSwipe
        swipeInsertion = nil
        if let swipe, key == .backspace {
            // Undo only the exact text introduced by the most recent stroke.
            for _ in swipe.text { host.apply(.delete) }
            sync(cursorMoved: true)
            return
        }
        if swipe != nil && key.isLetter { host.apply(.insert(" ")) }
        let previous = state
        let edit = state.press(key, before: host.beforeCursor, smartPeriod: preferences.doubleSpace && host.smartPeriod,
                               at: ProcessInfo.processInfo.systemUptime)
        if let edit {
            if case let .insert(value) = edit, [".", ",", "!", "?", ":", ";", "…"].contains(value),
               let suffix = autoSpaceContext, host.beforeCursor?.hasSuffix(suffix) == true,
               !host.hasSelection {
                host.apply(.delete)
            }
            autoSpaceContext = nil
            host.apply(edit)
            state.updateCapitalization(before: host.beforeCursor, style: preferences.autoCapitalize ? host.capitalization : .none)
        }
        suggestions.update(wordContext, autoCorrect: canAutoCorrect)
        if state.layer != previous.layer {
            setNeedsLayout()
        } else if state.shift != previous.shift {
            refreshKeys()
        }
    }

    private func correctWord(before delimiter: String, in host: KeyboardHost) -> Bool {
        guard !host.hasSelection, let before = host.beforeCursor,
              let last = before.last, last.isLetter || last.isNumber else { return false }
        let after = host.afterCursor ?? ""
        let spelling = suggestions.completions
        let original: String
        let replacement: String
        if let context = WordContext(before: before, after: after, selected: false, shift: state.shift),
           let word = spelling.correction(for: context) {
            original = context.prefix
            replacement = word
        } else if after.isEmpty, let pair = spelling.accidentalPeriod(in: before) {
            (original, replacement) = pair
        } else { return false }

        // Recheck the edit location after the spell checker returns.
        guard !host.hasSelection, host.beforeCursor == before, (host.afterCursor ?? "") == after else { return false }
        let leading = String(before.dropLast(original.count).suffix(20))
        let inserted = replacement + delimiter
        for _ in original { host.apply(.delete) }
        host.apply(.insert(inserted))
        sync(cursorMoved: true)
        if delimiter == " " { autoSpaceContext = inserted }
        correction = (original, inserted, leading + inserted, String(after.prefix(20)))
        return true
    }

    private func refreshKeys() {
        lastReturnType = host?.returnType ?? .default
        for button in buttons {
            button.showsPressPopup = preferences.keyPreview
            button.configure(shift: state.shift, layer: state.layer, returnType: lastReturnType, showHints: preferences.hints)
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
        buttons.forEach {
            $0.cancelTracking(with: nil)
            $0.isHidden = true
        }
        suggestions.isHidden = true
        settingsButton.isHidden = true
        dismissButton.isHidden = true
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

    private func prepareHaptics() {
        guard let style = preferences.haptics.impact else {
            impact = nil
            return
        }
        // Avoid the view-bound initializer, which drops haptics in remote keyboard extension scenes.
        if impact == nil { impact = UIImpactFeedbackGenerator(style: style) }
        impact?.prepare()
    }

    private func keyFeedback() {
        if preferences.clicks { UIDevice.current.playInputClick() }
        if let style = preferences.haptics.impact {
            if impact == nil { impact = UIImpactFeedbackGenerator(style: style) }
            impact?.prepare()
            impact?.impactOccurred(intensity: preferences.haptics.intensity)
            impact?.prepare()
        }
    }

    func showSettings() {
        reloadPreferences()
        dismissPanel()
        let settings = KeyboardSettings(preferences: preferences, preview: host?.isPreview == true,
                                        fullAccess: host?.hasFullAccess ?? true)
        settings.frame = bounds
        settings.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        settings.onChange = { [weak self] newValue in
            guard let self else { return }
            let old = self.preferences
            self.preferences = newValue
            newValue.save(syncShared: true)
            if old.height != newValue.height || old.numbers != newValue.numbers {
                self.host?.applyKeyboardSize(newValue)
            }
            if old.haptics != newValue.haptics || old.clicks != newValue.clicks {
                self.impact = nil
                self.keyFeedback()
            }
        }
        settings.onDone = { [weak self] in
            guard let self else { return }
            self.lastLayout = nil
            self.dismissPanel()
            self.host?.applyKeyboardSize(self.preferences)
            self.sync(cursorMoved: true)
            UIAccessibility.post(notification: .screenChanged, argument: self.settingsButton)
        }
        buttons.forEach {
            $0.cancelTracking(with: nil)
            $0.isHidden = true
        }
        suggestions.isHidden = true
        settingsButton.isHidden = true
        dismissButton.isHidden = true
        addSubview(settings)
        panel = settings
        UIAccessibility.post(notification: .screenChanged, argument: settings)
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

/// Immediate, forgiving icon button for the top toolbar so settings and dismiss trigger reliably on one tap.
private final class ToolbarActionButton: UIControl {
    var onTap: (() -> Void)?
    private let iconView = UIImageView()
    private var cancelled = false

    init(systemImage: String, label: String, identifier: String? = nil) {
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = label
        accessibilityIdentifier = identifier
        iconView.image = UIImage(systemName: systemImage)
        iconView.tintColor = .secondaryLabel
        iconView.contentMode = .center
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 18, weight: .medium)
        iconView.isUserInteractionEnabled = false
        addSubview(iconView)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pointSize = min(15.5, max(13, bounds.height * 0.48))
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        iconView.frame = bounds
    }

    override var isHighlighted: Bool {
        didSet { iconView.alpha = isHighlighted ? 0.35 : 1 }
    }

    override func accessibilityActivate() -> Bool {
        onTap?()
        return true
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        cancelled = false
        isHighlighted = true
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        if !bounds.insetBy(dx: -22, dy: -22).contains(point) {
            cancelled = true
            isHighlighted = false
            return false
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        let shouldFire = !cancelled
        cancelled = false
        isHighlighted = false
        if shouldFire { onTap?() }
    }

    override func cancelTracking(with event: UIEvent?) {
        cancelled = true
        isHighlighted = false
    }
}
