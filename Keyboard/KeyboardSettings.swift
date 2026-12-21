import Security
import UIKit

struct KeyboardPreferences: Equatable, Codable {
    enum Height: String, CaseIterable, Codable {
        case short = "Short", standard = "Standard", tall = "Tall"
    }

    enum Haptics: String, CaseIterable, Codable {
        case off = "Off", light = "Light", medium = "Medium", firm = "Firm"

        var impact: UIImpactFeedbackGenerator.FeedbackStyle? {
            switch self {
            case .off: nil
            case .light: .light
            case .medium: .medium
            case .firm: .heavy
            }
        }

        var intensity: CGFloat {
            switch self {
            case .off: 0
            case .light: 0.75
            case .medium: 0.9
            case .firm: 1.0
            }
        }
    }

    enum Hold: String, CaseIterable, Codable {
        case fast = "Fast", normal = "Normal", slow = "Slow"

        var milliseconds: Int {
            switch self {
            case .fast: 200
            case .normal: 300
            case .slow: 450
            }
        }
    }

    enum Theme: String, CaseIterable, Codable {
        case adaptive = "Adaptive", classic = "Classic"

        @MainActor
        var usesAdaptiveMaterial: Bool {
            self == .adaptive && !UIAccessibility.isReduceTransparencyEnabled
        }
    }

    enum OneHanded: String, CaseIterable, Codable {
        case left = "Left", off = "Off", right = "Right"

        /// Moves one notch along the left <-> off <-> right rail (-1 = left, +1 = right).
        func shifted(by direction: Int) -> OneHanded {
            switch (self, direction) {
            case (.off, ..<0): .left
            case (.right, ..<0): .off
            case (.off, 1...): .right
            case (.left, 1...): .off
            default: self
            }
        }
    }

    var height: Height
    var tools: ToolPlacement
    var theme: Theme
    var oneHanded: OneHanded
    var swipe: Bool
    var smartDictation: Bool
    var autoCorrect: Bool
    var autoCapitalize: Bool
    var doubleSpace: Bool
    var numbers: Bool
    var hints: Bool
    var split: Bool
    var haptics: Haptics
    var clicks: Bool
    var keyPreview: Bool
    var hold: Hold

    init(defaults: UserDefaults = .standard) {
        func enabled(_ name: String) -> Bool {
            defaults.object(forKey: name) == nil || defaults.bool(forKey: name)
        }
        height = Height(rawValue: defaults.string(forKey: "keyboardHeight") ?? "") ?? .standard
        tools = ToolPlacement(rawValue: defaults.string(forKey: "toolPlacement") ?? "") ?? .toolbar
        theme = Theme(rawValue: defaults.string(forKey: "keyboardTheme") ?? "") ?? .adaptive
        oneHanded = OneHanded(rawValue: defaults.string(forKey: "oneHandedMode") ?? "") ?? .off
        swipe = enabled("swipeTyping")
        smartDictation = enabled("smartDictation")
        autoCorrect = enabled("autoCorrect")
        autoCapitalize = enabled("autoCapitalize")
        doubleSpace = enabled("doubleSpacePeriod")
        numbers = enabled("numberRow")
        hints = enabled("symbolHints")
        split = enabled("splitKeyboard")
        haptics = Haptics(rawValue: defaults.string(forKey: "keyHaptics") ?? "") ?? .light
        clicks = enabled("keyClicks")
        keyPreview = enabled("keyPreview")
        hold = Hold(rawValue: defaults.string(forKey: "symbolHold") ?? "") ?? .normal
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        height = try container.decodeIfPresent(Height.self, forKey: .height) ?? .standard
        tools = try container.decodeIfPresent(ToolPlacement.self, forKey: .tools) ?? .toolbar
        theme = try container.decodeIfPresent(Theme.self, forKey: .theme) ?? .adaptive
        oneHanded = try container.decodeIfPresent(OneHanded.self, forKey: .oneHanded) ?? .off
        swipe = try container.decodeIfPresent(Bool.self, forKey: .swipe) ?? true
        smartDictation = try container.decodeIfPresent(Bool.self, forKey: .smartDictation) ?? true
        autoCorrect = try container.decodeIfPresent(Bool.self, forKey: .autoCorrect) ?? true
        autoCapitalize = try container.decodeIfPresent(Bool.self, forKey: .autoCapitalize) ?? true
        doubleSpace = try container.decodeIfPresent(Bool.self, forKey: .doubleSpace) ?? true
        numbers = try container.decodeIfPresent(Bool.self, forKey: .numbers) ?? true
        hints = try container.decodeIfPresent(Bool.self, forKey: .hints) ?? true
        split = try container.decodeIfPresent(Bool.self, forKey: .split) ?? true
        haptics = try container.decodeIfPresent(Haptics.self, forKey: .haptics) ?? .light
        clicks = try container.decodeIfPresent(Bool.self, forKey: .clicks) ?? true
        keyPreview = try container.decodeIfPresent(Bool.self, forKey: .keyPreview) ?? true
        hold = try container.decodeIfPresent(Hold.self, forKey: .hold) ?? .normal
    }

    private static let updatedAtKey = "settingsUpdatedAt"

    func save(to defaults: UserDefaults = .standard, syncShared: Bool = false) {
        defaults.set(height.rawValue, forKey: "keyboardHeight")
        defaults.set(tools.rawValue, forKey: "toolPlacement")
        defaults.set(theme.rawValue, forKey: "keyboardTheme")
        defaults.set(oneHanded.rawValue, forKey: "oneHandedMode")
        defaults.set(swipe, forKey: "swipeTyping")
        defaults.set(smartDictation, forKey: "smartDictation")
        defaults.set(autoCorrect, forKey: "autoCorrect")
        defaults.set(autoCapitalize, forKey: "autoCapitalize")
        defaults.set(doubleSpace, forKey: "doubleSpacePeriod")
        defaults.set(numbers, forKey: "numberRow")
        defaults.set(hints, forKey: "symbolHints")
        defaults.set(split, forKey: "splitKeyboard")
        defaults.set(haptics.rawValue, forKey: "keyHaptics")
        defaults.set(clicks, forKey: "keyClicks")
        defaults.set(keyPreview, forKey: "keyPreview")
        defaults.set(hold.rawValue, forKey: "symbolHold")
        if syncShared {
            let now = Date().timeIntervalSince1970
            defaults.set(now, forKey: Self.updatedAtKey)
            SharedPreferencesStore.write(self, updatedAt: now)
        }
    }

    /// Loads preferences, syncing with the shared keychain store between the companion app
    /// and keyboard extension while preserving launch-argument overrides for testing.
    static func load(defaults: UserDefaults = .standard,
                     arguments: [String: Any]? = nil) -> KeyboardPreferences {
        let local = KeyboardPreferences(defaults: defaults)
        let localUpdated = defaults.double(forKey: updatedAtKey)
        var resolved = local
        if let shared = SharedPreferencesStore.read() {
            if shared.updatedAt > localUpdated {
                resolved = shared.preferences
                resolved.save(to: defaults)
                defaults.set(shared.updatedAt, forKey: updatedAtKey)
            } else if localUpdated > shared.updatedAt {
                SharedPreferencesStore.write(local, updatedAt: localUpdated)
            }
        } else if localUpdated > 0 {
            SharedPreferencesStore.write(local, updatedAt: localUpdated)
        }
        resolved.applyArgumentOverrides(arguments ?? defaults.volatileDomain(forName: UserDefaults.argumentDomain))
        return resolved
    }

    private mutating func applyArgumentOverrides(_ args: [String: Any]) {
        guard !args.isEmpty else { return }
        func boolArg(_ key: String) -> Bool? {
            guard let raw = args[key] else { return nil }
            if let value = raw as? Bool { return value }
            if let value = raw as? NSNumber { return value.boolValue }
            if let value = raw as? String { return (value as NSString).boolValue }
            return nil
        }
        func stringArg(_ key: String) -> String? { args[key] as? String }
        if let v = stringArg("keyboardHeight").flatMap(Height.init(rawValue:)) { height = v }
        if let v = stringArg("toolPlacement").flatMap(ToolPlacement.init(rawValue:)) { tools = v }
        if let v = stringArg("keyboardTheme").flatMap(Theme.init(rawValue:)) { theme = v }
        if let v = stringArg("oneHandedMode").flatMap(OneHanded.init(rawValue:)) { oneHanded = v }
        if let v = boolArg("swipeTyping") { swipe = v }
        if let v = boolArg("smartDictation") { smartDictation = v }
        if let v = boolArg("autoCorrect") { autoCorrect = v }
        if let v = boolArg("autoCapitalize") { autoCapitalize = v }
        if let v = boolArg("doubleSpacePeriod") { doubleSpace = v }
        if let v = boolArg("numberRow") { numbers = v }
        if let v = boolArg("symbolHints") { hints = v }
        if let v = boolArg("splitKeyboard") { split = v }
        if let v = stringArg("keyHaptics").flatMap(Haptics.init(rawValue:)) { haptics = v }
        if let v = boolArg("keyClicks") { clicks = v }
        if let v = boolArg("keyPreview") { keyPreview = v }
        if let v = stringArg("symbolHold").flatMap(Hold.init(rawValue:)) { hold = v }
    }
}

/// Syncs preferences between the app and keyboard extension using the shared keychain access group.
private enum SharedPreferencesStore {
    struct Record: Codable {
        let preferences: KeyboardPreferences
        let updatedAt: Double
    }

    private static let service = "xyz.depollsoft.monkeykeyboard.preferences"
    private static let account = "preferences"

    static func read() -> Record? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(Record.self, from: data)
    }

    static func write(_ preferences: KeyboardPreferences, updatedAt: Double) {
        guard let data = try? JSONEncoder().encode(Record(preferences: preferences, updatedAt: updatedAt)) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }
}

struct AppVersion: Equatable {
    let version: String
    let build: String

    init(version: String?, build: String?) {
        let trimmedVersion = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedBuild = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.version = trimmedVersion.isEmpty ? "Unknown" : trimmedVersion
        self.build = trimmedBuild.isEmpty ? "Unknown" : trimmedBuild
    }

    init(bundle: Bundle = .main) {
        self.init(
            version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        )
    }

    static var current: AppVersion { AppVersion() }

    var displayString: String {
        switch (version == "Unknown", build == "Unknown") {
        case (false, false): "Version \(version) (\(build))"
        case (false, true): "Version \(version)"
        case (true, false): "Build \(build)"
        case (true, true): "Version Unknown"
        }
    }
}

extension UIColor {
    static let monkeyTeal = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.27, green: 0.85, blue: 0.76, alpha: 1)
            : UIColor(red: 0, green: 0.43, blue: 0.39, alpha: 1)
    }
}

/// Lives in the keyboard itself so installed settings work without Full Access.
final class KeyboardSettings: UIView {
    var onChange: ((KeyboardPreferences) -> Void)?
    var onDone: (() -> Void)?
    private var preferences: KeyboardPreferences
    private let phraseLearning: PhraseLearning
    private let preview: Bool
    private let hasProAccess: Bool
    private let tabs = UISegmentedControl(items: ["Layout", "Typing", "Feedback"])
    private let scroll = UIScrollView()
    private let columns = UIStackView()
    private let first = UIStackView()
    private let second = UIStackView()
    private var inlineSelectRows = [(row: UIStackView, control: UISegmentedControl)]()

    init(
        preferences: KeyboardPreferences,
        preview: Bool,
        fullAccess: Bool = true,
        hasProAccess: Bool = true,
        phraseLearning: PhraseLearning = .shared,
        appVersion: AppVersion = .current
    ) {
        self.preferences = preferences
        self.phraseLearning = phraseLearning
        self.preview = preview
        self.hasProAccess = hasProAccess
        super.init(frame: .zero)
        tintColor = .monkeyTeal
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
        if preview {
            footnote.text = "Changes sync to the installed keyboard when Allow Full Access is on."
        } else if fullAccess {
            footnote.text = "Applies to this keyboard in all apps."
        } else {
            footnote.text = "Applies in all apps. Turn on Allow Full Access in iOS Settings for haptics and app sync."
        }
        footnote.font = .preferredFont(forTextStyle: .footnote)
        footnote.textColor = .label.withAlphaComponent(0.7)
        footnote.numberOfLines = 0
        footnote.textAlignment = .center
        let content = UIStackView(arrangedSubviews: [header, scroll, footnote])
        content.axis = .vertical
        content.spacing = 4
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        for column in [first, second] {
            column.axis = .vertical
            column.spacing = 2
            columns.addArrangedSubview(column)
        }
        let versionLabel = UILabel()
        versionLabel.text = appVersion.displayString
        versionLabel.font = .preferredFont(forTextStyle: .footnote)
        versionLabel.adjustsFontForContentSizeCategory = true
        versionLabel.textColor = .secondaryLabel
        versionLabel.numberOfLines = 0
        versionLabel.textAlignment = .center
        versionLabel.accessibilityIdentifier = "settings.version"
        let scrollContent = UIStackView(arrangedSubviews: [columns, versionLabel])
        scrollContent.axis = .vertical
        scrollContent.spacing = 8
        scrollContent.isLayoutMarginsRelativeArrangement = true
        scrollContent.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 2, bottom: 0, trailing: 2)
        scrollContent.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(scrollContent)
        let width = content.widthAnchor.constraint(equalToConstant: 704)
        width.priority = .defaultHigh
        NSLayoutConstraint.activate([
            width,
            content.widthAnchor.constraint(lessThanOrEqualTo: safeAreaLayoutGuide.widthAnchor, constant: -32),
            content.centerXAnchor.constraint(equalTo: safeAreaLayoutGuide.centerXAnchor),
            content.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            header.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            done.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            scrollContent.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            scrollContent.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            scrollContent.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            scrollContent.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            scrollContent.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: KeyboardSettings, _: UITraitCollection) in
            view.setNeedsLayout()
        }
        showPage()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            flashScrollIndicatorsIfNeeded()
        }
    }

    override func layoutSubviews() {
        let safeWidth = max(0, bounds.width - safeAreaInsets.left - safeAreaInsets.right)
        let wide = safeWidth >= 640
        columns.axis = wide ? .horizontal : .vertical
        columns.distribution = wide ? .fillEqually : .fill
        columns.alignment = wide ? .top : .fill
        columns.spacing = wide ? 52 : 2
        let contentWidth = min(704, max(0, safeWidth - 32))
        let columnWidth = wide ? (contentWidth - 52) / 2 : contentWidth
        updateInlineSelectLayout(columnWidth: columnWidth)
        super.layoutSubviews()
    }

    private func updateInlineSelectLayout(columnWidth: CGFloat) {
        let stackVertically = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            || (columnWidth > 0 && columnWidth < 250)
        for entry in inlineSelectRows {
            entry.row.axis = stackVertically ? .vertical : .horizontal
            entry.row.alignment = stackVertically ? .fill : .center
            entry.row.spacing = stackVertically ? 4 : 8
            entry.control.setContentHuggingPriority(
                stackVertically ? .defaultLow : UILayoutPriority(749),
                for: .horizontal
            )
        }
    }

    private func flashScrollIndicatorsIfNeeded() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.layoutIfNeeded()
            if self.scroll.contentSize.height > self.scroll.bounds.height + 1 {
                self.scroll.flashScrollIndicators()
            }
        }
    }

    private func showPage() {
        for column in [first, second] {
            column.arrangedSubviews.forEach { $0.removeFromSuperview() }
        }
        inlineSelectRows.removeAll()
        scroll.setContentOffset(.zero, animated: false)
        switch tabs.selectedSegmentIndex {
        case 0:
            select(first, "Keyboard height", KeyboardPreferences.Height.allCases, \.height)
            select(first, "Tool placement", ToolPlacement.allCases, \.tools)
            inlineSelect(first, "One-handed", KeyboardPreferences.OneHanded.allCases, \.oneHanded)
            toggle(second, "Number row", \.numbers)
            toggle(second, "Symbol hints", \.hints)
            toggle(second, "Split on wide screens", \.split)
            inlineSelect(second, "Theme", KeyboardPreferences.Theme.allCases, \.theme)
        case 1:
            toggle(first, "Auto-Correction", \.autoCorrect)
            toggle(first, "Auto-Capitalization", \.autoCapitalize)
            if hasProAccess { toggle(first, "Smart dictation", \.smartDictation) }
            toggle(second, "Swipe typing", \.swipe)
            toggle(second, "Double-space period", \.doubleSpace)
            addPhraseLearningControl()
        default:
            select(first, "Key haptics", KeyboardPreferences.Haptics.allCases, \.haptics)
            toggle(first, "Key preview", \.keyPreview)
            select(second, "Hold for symbols", KeyboardPreferences.Hold.allCases, \.hold)
            toggle(second, "Key clicks", \.clicks)
        }
        setNeedsLayout()
        flashScrollIndicatorsIfNeeded()
    }

    private func label(_ text: String) -> UILabel {
        let title = UILabel()
        title.text = text
        title.numberOfLines = 0
        title.font = .preferredFont(forTextStyle: .body)
        return title
    }

    private func addPhraseLearningControl() {
        let control = UISwitch()
        let title = "Learn phrases"
        control.accessibilityLabel = title
        control.isOn = phraseLearning.enabled
        let explanation = preview
            ? "Save repeated phrases on this device for practice suggestions only. Turning this off erases them."
            : "Save repeated phrases on this device for suggestions across apps. Turning this off erases them."
        let detail = label(explanation)
        detail.font = .preferredFont(forTextStyle: .footnote)
        detail.textColor = .secondaryLabel
        control.addAction(UIAction { [weak self, weak control, weak detail] _ in
            guard let self, let control else { return }
            do {
                try self.phraseLearning.setEnabled(control.isOn)
                detail?.text = explanation
            } catch {
                control.isOn = self.phraseLearning.enabled
                detail?.text = "Couldn’t change phrase learning. Try again."
                UIAccessibility.post(notification: .announcement, argument: detail?.text)
            }
        }, for: .valueChanged)
        addToggle(second, title, control)
        second.addArrangedSubview(detail)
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
        addToggle(column, name, control)
    }

    private func addToggle(_ column: UIStackView, _ name: String, _ control: UISwitch) {
        let row = UIStackView(arrangedSubviews: [label(name), control])
        row.alignment = .center
        row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        column.addArrangedSubview(row)
    }

    private func makeSegmentedControl<Option: RawRepresentable & Equatable>(
        _ name: String, _ options: [Option], _ path: WritableKeyPath<KeyboardPreferences, Option>
    ) -> UISegmentedControl where Option.RawValue == String {
        let control = UISegmentedControl(items: options.map(\.rawValue))
        control.accessibilityLabel = name
        control.selectedSegmentIndex = options.firstIndex(of: preferences[keyPath: path]) ?? 0
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control, options.indices.contains(control.selectedSegmentIndex) else { return }
            self.preferences[keyPath: path] = options[control.selectedSegmentIndex]
            self.onChange?(self.preferences)
        }, for: .valueChanged)
        return control
    }

    private func select<Option: RawRepresentable & Equatable>(
        _ column: UIStackView, _ name: String, _ options: [Option], _ path: WritableKeyPath<KeyboardPreferences, Option>
    ) where Option.RawValue == String {
        let control = makeSegmentedControl(name, options, path)
        let group = UIStackView(arrangedSubviews: [label(name), control])
        group.axis = .vertical
        group.spacing = 4
        group.isLayoutMarginsRelativeArrangement = true
        group.directionalLayoutMargins = .init(top: 2, leading: 0, bottom: 4, trailing: 0)
        column.addArrangedSubview(group)
    }

    private func inlineSelect<Option: RawRepresentable & Equatable>(
        _ column: UIStackView, _ name: String, _ options: [Option], _ path: WritableKeyPath<KeyboardPreferences, Option>
    ) where Option.RawValue == String {
        let title = label(name)
        title.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let control = makeSegmentedControl(name, options, path)
        control.setContentHuggingPriority(UILayoutPriority(749), for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [title, control])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 8
        row.heightAnchor.constraint(greaterThanOrEqualToConstant: 40).isActive = true
        inlineSelectRows.append((row: row, control: control))
        column.addArrangedSubview(row)
    }
}
