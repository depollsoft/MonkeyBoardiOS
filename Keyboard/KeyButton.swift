import UIKit

final class KeyButton: UIControl {
    let key: Key
    var onPress: ((Key) -> Void)?
    enum Stroke {
        case drawing([CGPoint])
        case ended([CGPoint])
        case cancelled
    }

    var onStroke: ((Stroke) -> Void)?
    private var stroke = [CGPoint]()
    private var swiping = false
    var onSettings: (() -> Void)?
    var onFeedback: (() -> Void)?
    var holdMilliseconds = 300
    var onPaste: ((String) -> Void)?
    private var pasteControl: UIPasteControl?
    private let inToolbar: Bool
    var onMoveCursor: ((Int) -> Void)?

    private static let capColor = UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 0.33, alpha: 1) : .white
    }
    private let cap = UIView()
    private let title = UILabel()
    private let hint = UILabel()
    private let icon = UIImageView()
    private var preview: UILabel?
    private var pending: Task<Void, Never>?
    private var cursorAnchor: CGFloat = 0
    private var dragging = false
    private var cancelled = false
    private var isAction = false
    private var isNumber = false

    init(key: Key, inToolbar: Bool) {
        self.inToolbar = inToolbar
        self.key = key
        super.init(frame: .zero)
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        cap.isUserInteractionEnabled = false
        cap.layer.cornerCurve = .continuous
        addSubview(cap)
        title.textAlignment = .center
        title.adjustsFontSizeToFitWidth = true
        title.minimumScaleFactor = 0.65
        cap.addSubview(title)
        icon.contentMode = .center
        cap.addSubview(icon)
        if key == .paste {
            pasteConfiguration = UIPasteConfiguration(forAccepting: NSString.self)
            let config = UIPasteControl.Configuration()
            config.displayMode = inToolbar ? .iconAndLabel : .iconOnly
            config.baseForegroundColor = .label
            config.baseBackgroundColor = Self.capColor
            config.cornerRadius = 12
            let control = UIPasteControl(configuration: config)
            // The icon-only control occupies a fixed key, independent of text size.
            if !inToolbar { control.traitOverrides.preferredContentSizeCategory = .large }
            control.target = self
            control.accessibilityLabel = "Paste"
            control.accessibilityIdentifier = "pasteText"
            addSubview(control)
            pasteControl = control
            isAccessibilityElement = false
        }
        if key == .symbols {
            accessibilityHint = "Hold for keyboard settings"
            accessibilityCustomActions = [UIAccessibilityCustomAction(name: "Keyboard settings") { [weak self] _ in
                self?.onSettings?()
                return true
            }]
        }
        if let alternate = key.alternate {
            hint.text = alternate
            hint.textColor = .label.withAlphaComponent(0.74)
            hint.textAlignment = .center
            cap.addSubview(hint)
            accessibilityHint = "Hold for \(alternate)"
            accessibilityCustomActions = [
                UIAccessibilityCustomAction(name: "Insert \(alternate)") { [weak self] _ in
                    self?.onPress?(.text(alternate))
                    return true
                }
            ]
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func configure(shift: TypingState.Shift, layer: Layer, returnType: UIReturnKeyType, showHints: Bool) {
        hint.isHidden = !showHints
        var label: String
        var symbol: String?
        isAction = false
        switch key {
        case .text(let value):
            label = key.isLetter && shift != .off ? value.uppercased() : value
            isNumber = value.first?.isNumber == true
        case .space:
            label = "Space"
        case .shift:
            label = shift == .locked ? "Caps Lock" : "Shift"
            symbol = shift == .locked ? "capslock.fill" : (shift == .once ? "shift.fill" : "shift")
            accessibilityValue = shift == .off ? "Off" : "On"
        case .globe:
            label = "Next keyboard"
            symbol = "globe"
        case .paste:
            label = "Paste"
        case .voice:
            label = "Dictate"
            symbol = "mic"
            accessibilityHint = "Use dictation"
        case .backspace:
            label = "Delete"
            symbol = "delete.left"
        case .symbols:
            label = "?123"
        case .letters:
            label = "ABC"
        case .more:
            label = layer == .more ? "?123" : "=\\<"
        case .enter:
            switch returnType {
            case .search, .google, .yahoo: label = "Search"
            case .send: label = "Send"
            case .go: label = "Go"
            case .next: label = "Next"
            case .done: label = "Done"
            case .join: label = "Join"
            case .continue: label = "Continue"
            default:
                label = "Return"
                symbol = "return"
            }
            isAction = symbol == nil
        }
        title.text = symbol == nil && key != .space && key != .paste ? label : nil
        if inToolbar && key == .voice { title.text = label }
        title.textColor = isAction ? .white : .label
        icon.image = symbol.flatMap { UIImage(systemName: $0) }
        icon.tintColor = .label
        accessibilityLabel = label
        let identifier = label == "?123" ? "123" : (key == .more ? "#+=" : label.lowercased())
        accessibilityIdentifier = "key." + identifier
        updateColor()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let gap = min(5.5, max(2, (bounds.height - 29) * 0.2))
        cap.frame = bounds.insetBy(dx: bounds.width < 44 ? 3 : 4.5, dy: gap)
        if let pasteControl {
            let width = min(bounds.width, max(44, cap.bounds.width))
            let height = min(bounds.height, max(44, cap.bounds.height))
            pasteControl.frame = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                        width: width, height: height)
        }
        let width = cap.bounds.width
        let height = cap.bounds.height
        cap.layer.cornerRadius = min(height * 0.31, width * 0.31)
        let letterSize: CGFloat = min(22, min(height * 0.56, width * 0.63))
        let size: CGFloat
        if case .text = key {
            size = key.isLetter ? letterSize : (isNumber ? 18 : 22)
        } else {
            size = 16
        }
        title.font = .systemFont(ofSize: size, weight: key.isLetter ? .regular : .medium)
        let offset: CGFloat = hint.text == nil || hint.isHidden ? 0 : (width < 34 ? 2.5 : 1.5)
        title.frame = cap.bounds.insetBy(dx: 2, dy: 0).offsetBy(dx: -offset / 2, dy: offset)
        hint.font = .systemFont(ofSize: min(12, height * 0.31), weight: .semibold)
        hint.frame = CGRect(x: width - 16, y: height > 34 ? 1 : 0, width: 14, height: 14)
        icon.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: min(20, height * 0.55))
        icon.frame = cap.bounds
        if key == .voice && inToolbar {
            icon.frame.size.width = 26
            title.frame = cap.bounds.insetBy(dx: 14, dy: 0).offsetBy(dx: 11, dy: 0)
        }
    }

    override var isHighlighted: Bool {
        didSet { updateColor() }
    }

    private func updateColor() {
        if key == .paste || (inToolbar && !isHighlighted) {
            cap.backgroundColor = .clear
        } else if isHighlighted {
            cap.backgroundColor = .systemGray3
        } else if isAction {
            cap.backgroundColor = .systemBlue
        } else {
            cap.backgroundColor = Self.capColor
        }
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: NSString.self) }) else { return }
        provider.loadObject(ofClass: NSString.self) { [weak self] object, _ in
            let value = object as? String
            Task { @MainActor in
                guard let self, self.window != nil, let value, !value.isEmpty else { return }
                self.onPaste?(value)
            }
        }
    }

    override func accessibilityActivate() -> Bool {
        if key == .globe { return super.accessibilityActivate() }
        onPress?(key)
        return true
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        if key == .globe { return true }
        cancelled = false
        dragging = false
        if onStroke != nil { stroke = [touch.location(in: superview)] }
        cursorAnchor = touch.location(in: self).x
        isHighlighted = true
        onFeedback?()
        if key == .backspace {
            onPress?(key)
            pending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                while !Task.isCancelled {
                    self?.onPress?(.backspace)
                    try? await Task.sleep(for: .milliseconds(80))
                }
            }
        } else if key == .symbols {
            pending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(420))
                guard !Task.isCancelled else { return }
                self?.resetTracking()
                self?.onSettings?()
            }
        } else if let alternate = key.alternate {
            let delay = holdMilliseconds
            pending = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled else { return }
                self?.showAlternate(alternate)
            }
        }
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let point = touch.location(in: self)
        if key == .globe { return true }
        // The initial key keeps the touch even over the gap between thumb groups.
        // Once the hold preview opens, moving away only cancels the alternate.
        if !stroke.isEmpty, preview == nil {
            trace(touch, event: event)
            if swiping { return true }
        }
        if key == .space {
            let delta = point.x - cursorAnchor
            if abs(delta) >= (dragging ? 9 : 14) {
                dragging = true
                let steps = Int(delta / 9)
                cursorAnchor += CGFloat(steps) * 9
                onMoveCursor?(steps)
            }
        } else if !bounds.insetBy(dx: -12, dy: -18).contains(point) {
            resetTracking()
            return false
        }
        return true
    }

    private func trace(_ touch: UITouch, event: UIEvent?) {
        guard let start = stroke.first else { return }
        for sample in event?.coalescedTouches(for: touch) ?? [touch] {
            let point = sample.location(in: superview)
            if let last = stroke.last, hypot(last.x - point.x, last.y - point.y) < 2 { continue }
            // Limit retained samples even if the user keeps tracing indefinitely.
            if stroke.count >= 512 { stroke = stride(from: 0, to: stroke.count, by: 2).map { stroke[$0] } }
            stroke.append(point)
            if !swiping, hypot(start.x - point.x, start.y - point.y) > min(bounds.width, bounds.height) * 0.48 {
                swiping = true
                pending?.cancel()
                isHighlighted = false
            }
        }
        if swiping { onStroke?(.drawing(stroke)) }
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        if let touch, !stroke.isEmpty, preview == nil { trace(touch, event: event) }
        if swiping {
            let points = stroke
            swiping = false
            resetTracking()
            onStroke?(.ended(points))
            return
        }
        let output = preview?.text.map(Key.text) ?? key
        let shouldInsert = !cancelled && !dragging && key != .globe && key != .backspace
        resetTracking()
        if shouldInsert { onPress?(output) }
    }

    override func cancelTracking(with event: UIEvent?) {
        resetTracking()
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        if newWindow == nil { resetTracking() }
        super.willMove(toWindow: newWindow)
    }

    private func resetTracking() {
        if swiping { onStroke?(.cancelled) }
        swiping = false
        stroke.removeAll()
        pending?.cancel()
        pending = nil
        cancelled = true
        isHighlighted = false
        preview?.removeFromSuperview()
        preview = nil
        layer.zPosition = 0
    }

    private func showAlternate(_ value: String) {
        let size = max(44, cap.bounds.height + 6)
        let label = UILabel(frame: CGRect(x: bounds.midX - size / 2, y: -size, width: size, height: size))
        if let container = superview {
            label.frame.origin.x = min(max(label.frame.minX, 2 - frame.minX), container.bounds.width - size - frame.minX - 2)
        }
        label.text = value
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 29, weight: .medium)
        label.backgroundColor = UIColor(red: 0, green: 0.43, blue: 0.39, alpha: 1)
        label.textColor = .white
        label.layer.cornerRadius = 14
        label.layer.masksToBounds = true
        layer.zPosition = 1
        addSubview(label)
        preview = label
        if !UIAccessibility.isReduceMotionEnabled {
            label.transform = CGAffineTransform(translationX: 0, y: 7).scaledBy(x: 0.86, y: 0.86)
            UIView.animate(withDuration: 0.12, delay: 0, options: .curveEaseOut) { label.transform = .identity }
        }
        onFeedback?()
        UIAccessibility.post(notification: .announcement, argument: value)
    }
}
