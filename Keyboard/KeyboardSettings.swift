import UIKit

struct KeyboardPreferences: Equatable {
    enum Height: String, CaseIterable {
        case short = "Short", standard = "Standard", tall = "Tall"
    }

    enum Haptics: String, CaseIterable {
        case off = "Off", light = "Light", medium = "Medium", firm = "Firm"

        var impact: UIImpactFeedbackGenerator.FeedbackStyle? {
            switch self {
            case .off: nil
            case .light: .light
            case .medium: .medium
            case .firm: .heavy
            }
        }
    }

    enum Hold: String, CaseIterable {
        case fast = "Fast", normal = "Normal", slow = "Slow"

        var milliseconds: Int {
            switch self {
            case .fast: 200
            case .normal: 300
            case .slow: 450
            }
        }
    }

    var height: Height
    var tools: ToolPlacement
    var swipe: Bool
    var autoCorrect: Bool
    var autoCapitalize: Bool
    var doubleSpace: Bool
    var numbers: Bool
    var hints: Bool
    var split: Bool
    var haptics: Haptics
    var clicks: Bool
    var hold: Hold

    init(defaults: UserDefaults = .standard) {
        func enabled(_ name: String) -> Bool {
            defaults.object(forKey: name) == nil || defaults.bool(forKey: name)
        }
        height = Height(rawValue: defaults.string(forKey: "keyboardHeight") ?? "") ?? .standard
        tools = ToolPlacement(rawValue: defaults.string(forKey: "toolPlacement") ?? "") ?? .toolbar
        swipe = enabled("swipeTyping")
        autoCorrect = enabled("autoCorrect")
        autoCapitalize = enabled("autoCapitalize")
        doubleSpace = enabled("doubleSpacePeriod")
        numbers = enabled("numberRow")
        hints = enabled("symbolHints")
        split = enabled("splitKeyboard")
        haptics = Haptics(rawValue: defaults.string(forKey: "keyHaptics") ?? "") ?? .light
        clicks = enabled("keyClicks")
        hold = Hold(rawValue: defaults.string(forKey: "symbolHold") ?? "") ?? .normal
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(height.rawValue, forKey: "keyboardHeight")
        defaults.set(tools.rawValue, forKey: "toolPlacement")
        defaults.set(swipe, forKey: "swipeTyping")
        defaults.set(autoCorrect, forKey: "autoCorrect")
        defaults.set(autoCapitalize, forKey: "autoCapitalize")
        defaults.set(doubleSpace, forKey: "doubleSpacePeriod")
        defaults.set(numbers, forKey: "numberRow")
        defaults.set(hints, forKey: "symbolHints")
        defaults.set(split, forKey: "splitKeyboard")
        defaults.set(haptics.rawValue, forKey: "keyHaptics")
        defaults.set(clicks, forKey: "keyClicks")
        defaults.set(hold.rawValue, forKey: "symbolHold")
    }
}

/// Lives in the keyboard itself so installed settings work without Full Access.
final class KeyboardSettings: UIView {
    var onChange: ((KeyboardPreferences) -> Void)?
    var onDone: (() -> Void)?
    private var preferences: KeyboardPreferences
    private let tabs = UISegmentedControl(items: ["Layout", "Typing", "Feedback"])
    private let scroll = UIScrollView()
    private let columns = UIStackView()
    private let first = UIStackView()
    private let second = UIStackView()

    init(preferences: KeyboardPreferences, preview: Bool) {
        self.preferences = preferences
        super.init(frame: .zero)
        accessibilityViewIsModal = true
        let done = UIButton(type: .system)
        done.setTitle("Done", for: .normal)
        done.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        done.addAction(UIAction { [weak self] _ in self?.onDone?() }, for: .touchUpInside)
        tabs.selectedSegmentIndex = 0
        tabs.addAction(UIAction { [weak self] _ in self?.showPage() }, for: .valueChanged)
        tabs.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let header = UIStackView(arrangedSubviews: [tabs, done])
        header.spacing = 10
        header.alignment = .center
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        done.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        let footnote = UILabel()
        footnote.text = preview ? "Preview only. Use the gear in another app to change the installed keyboard." : "Applies to this keyboard in all apps."
        footnote.font = .preferredFont(forTextStyle: .footnote)
        footnote.textColor = .label.withAlphaComponent(0.7)
        footnote.numberOfLines = 0
        footnote.textAlignment = .center
        let content = UIStackView(arrangedSubviews: [header, scroll, footnote])
        content.axis = .vertical
        content.spacing = 6
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        for column in [first, second] {
            column.axis = .vertical
            column.spacing = 2
            columns.addArrangedSubview(column)
        }
        columns.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(columns)
        let width = content.widthAnchor.constraint(equalToConstant: 704)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,
            content.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
            content.centerXAnchor.constraint(equalTo: centerXAnchor),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            columns.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            columns.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            columns.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            columns.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            columns.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        showPage()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        let wide = bounds.width >= 640
        columns.axis = wide ? .horizontal : .vertical
        columns.distribution = wide ? .fillEqually : .fill
        columns.alignment = wide ? .top : .fill
        columns.spacing = wide ? 52 : 2
        super.layoutSubviews()
    }

    private func showPage() {
        for column in [first, second] {
            column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
        scroll.setContentOffset(.zero, animated: false)
        switch tabs.selectedSegmentIndex {
        case 0:
            select(first, "Keyboard height", KeyboardPreferences.Height.allCases, \.height)
            select(first, "Tool placement", ToolPlacement.allCases, \.tools)
            toggle(second, "Number row", \.numbers)
            toggle(second, "Symbol hints", \.hints)
            toggle(second, "Split on wide screens", \.split)
        case 1:
            toggle(first, "Auto-Correction", \.autoCorrect)
            toggle(first, "Auto-Capitalization", \.autoCapitalize)
            toggle(second, "Swipe typing", \.swipe)
            toggle(second, "Double-space period", \.doubleSpace)
        default:
            select(first, "Key haptics", KeyboardPreferences.Haptics.allCases, \.haptics)
            select(second, "Hold for symbols", KeyboardPreferences.Hold.allCases, \.hold)
            toggle(second, "Key clicks", \.clicks)
        }
    }

    private func label(_ text: String) -> UILabel {
        let title = UILabel()
        title.text = text
        title.numberOfLines = 0
        title.font = .preferredFont(forTextStyle: .body)
        return title
    }

    private func toggle(_ column: UIStackView, _ name: String, _ path: WritableKeyPath<KeyboardPreferences, Bool>) {
        let control = UISwitch()
        control.accessibilityLabel = name
        control.isOn = preferences[keyPath: path]
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            self.preferences[keyPath: path] = control.isOn
            self.onChange?(self.preferences)
        }, for: .valueChanged)
        let row = UIStackView(arrangedSubviews: [label(name), control])
        row.alignment = .center
        row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        column.addArrangedSubview(row)
    }

    private func select<Option: RawRepresentable & Equatable>(
        _ column: UIStackView, _ name: String, _ options: [Option], _ path: WritableKeyPath<KeyboardPreferences, Option>
    ) where Option.RawValue == String {
        let control = UISegmentedControl(items: options.map(\.rawValue))
        control.accessibilityLabel = name
        control.selectedSegmentIndex = options.firstIndex(of: preferences[keyPath: path]) ?? 0
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control, options.indices.contains(control.selectedSegmentIndex) else { return }
            self.preferences[keyPath: path] = options[control.selectedSegmentIndex]
            self.onChange?(self.preferences)
        }, for: .valueChanged)
        let group = UIStackView(arrangedSubviews: [label(name), control])
        group.axis = .vertical
        group.spacing = 5
        group.isLayoutMarginsRelativeArrangement = true
        group.directionalLayoutMargins = .init(top: 4, leading: 0, bottom: 6, trailing: 0)
        column.addArrangedSubview(group)
    }
}
