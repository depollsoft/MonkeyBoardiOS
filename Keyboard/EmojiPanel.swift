import UIKit

final class EmojiPanel: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    var onFeedback: (() -> Void)?
    var onClose: (() -> Void)?
    var onDelete: (() -> Void)?
    var onInsert: ((String) -> Void)?

    private static let categories = [
        ("Recently used", "clock"), ("Smileys & Emotion", "face.smiling"),
        ("People & Body", "hand.wave"), ("Animals & Nature", "pawprint"),
        ("Food & Drink", "fork.knife"), ("Travel & Places", "car"),
        ("Activities", "soccerball"), ("Objects", "lightbulb"),
        ("Symbols", "heart"), ("Flags", "flag")
    ]

    private let preferences: KeyboardPreferences
    private let recent = RecentEmoji()
    private let catalog = EmojiCatalog.shared
    private let back = UIButton(type: .system)
    private let search = UIButton(type: .system)
    private let clear = UIButton(type: .system)
    private let trailing = UIButton(type: .system)
    private let tabs = UIScrollView()
    private var categories = [UIButton]()
    private let grid = UICollectionView(frame: .zero, collectionViewLayout: UICollectionViewFlowLayout())
    private let empty = UILabel()
    private let keys = EmojiSearchKeys()
    private var category = 1
    private var query: String?
    private var variants: [String]?
    private var glyphs = [String]()
    private var searching: Bool { query != nil && variants == nil }
    private var layoutSize: CGSize = .zero
    private var previousOffset: CGPoint = .zero

    init(preferences: KeyboardPreferences) {
        self.preferences = preferences
        super.init(frame: .zero)
        back.setTitle("ABC", for: .normal)
        back.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        back.accessibilityLabel = "Back to keyboard"
        back.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        search.accessibilityIdentifier = "emoji.search"
        search.addAction(UIAction { [weak self] _ in
            self?.query = ""
            self?.refresh()
        }, for: .touchUpInside)
        clear.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if self.searching { self.query = "" }
            else { self.recent.clear() }
            self.refresh()
        }, for: .touchUpInside)
        trailing.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onFeedback?()
            if self.variants != nil {
                self.dismissVariants()
                return
            } else if self.searching {
                self.query = nil
            } else {
                self.onDelete?()
                return
            }
            self.refresh()
        }, for: .touchUpInside)
        tabs.contentInsetAdjustmentBehavior = .never
        tabs.showsHorizontalScrollIndicator = false
        tabs.delaysContentTouches = false
        for (index, item) in Self.categories.enumerated() {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: item.1), for: .normal)
            button.accessibilityLabel = item.0
            button.accessibilityIdentifier = "emoji.category.\(index)"
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.onFeedback?()
                self.category = index
                self.refresh()
                self.tabs.scrollRectToVisible(self.categories[index].frame.insetBy(dx: -12, dy: 0),
                                              animated: !UIAccessibility.isReduceMotionEnabled)
            }, for: .touchUpInside)
            categories.append(button)
            tabs.addSubview(button)
        }
        grid.backgroundColor = .clear
        grid.contentInsetAdjustmentBehavior = .never
        grid.delaysContentTouches = false
        grid.register(EmojiCell.self, forCellWithReuseIdentifier: "emoji")
        grid.dataSource = self
        grid.delegate = self
        let hold = UILongPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.minimumPressDuration = Double(preferences.hold.milliseconds) / 1000
        grid.addGestureRecognizer(hold)
        empty.textAlignment = .center
        empty.font = .preferredFont(forTextStyle: .subheadline)
        empty.adjustsFontSizeToFitWidth = true
        empty.textColor = .secondaryLabel
        keys.onKey = { [weak self] key in
            guard let self, var text = self.query else { return }
            self.onFeedback?()
            if key == .backspace {
                if !text.isEmpty { text.removeLast() }
            } else if case .text(let value) = key, text.count < 40 {
                text += value
            }
            self.query = text
            self.refresh()
        }
        for view in [back, search, clear, trailing, grid, empty, tabs, keys] { addSubview(view) }
        category = recent.glyphs.isEmpty ? 1 : 0
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let text = query ?? ""
        let choosing = variants != nil
        let canClear = !choosing && (searching ? !text.isEmpty : category == 0 && !recent.glyphs.isEmpty)
        clear.isHidden = !canClear
        clear.setImage(UIImage(systemName: searching ? "xmark.circle.fill" : "trash"), for: .normal)
        clear.accessibilityLabel = searching ? "Clear search" : "Clear recent emoji"
        trailing.setImage(UIImage(systemName: choosing || searching ? "xmark" : "delete.left"), for: .normal)
        trailing.accessibilityLabel = choosing ? "Cancel skin tone" : searching ? "Cancel search" : "Delete"
        var config = UIButton.Configuration.plain()
        config.image = choosing ? nil : UIImage(systemName: "magnifyingglass")
        config.imagePadding = 7
        config.title = choosing ? "Choose skin tone" : text.isEmpty ? "Search emoji" : text
        config.titleLineBreakMode = .byTruncatingHead
        config.baseForegroundColor = searching || choosing ? .label : UIColor.label.withAlphaComponent(0.76)
        config.background.backgroundColor = choosing ? .clear : .tertiarySystemFill
        config.background.cornerRadius = 10
        config.background.backgroundInsets = .init(top: 6, leading: 0, bottom: 6, trailing: 0)
        search.configuration = config
        search.isUserInteractionEnabled = !searching && !choosing
        search.accessibilityTraits = search.isUserInteractionEnabled ? .button : .staticText
        keys.isHidden = !searching
        tabs.isHidden = searching || choosing
        for (index, button) in categories.enumerated() {
            let active = index == category
            button.tintColor = active ? .monkeyTeal : .secondaryLabel
            button.accessibilityTraits = active ? [.button, .selected] : .button
            button.setPreferredSymbolConfiguration(.init(weight: active ? .bold : .regular), forImageIn: .normal)
            button.backgroundColor = active ? UIColor.monkeyTeal.withAlphaComponent(0.13) : .clear
            button.layer.cornerRadius = 12
        }
        if let variants {
            glyphs = variants
        } else if searching && !text.trimmingCharacters(in: .whitespaces).isEmpty {
            glyphs = catalog.search(text)
        } else if category == 0 {
            glyphs = recent.glyphs
        } else {
            let group = Self.categories[category].0
            glyphs = catalog.entries.filter { $0.category == group }.map { $0.glyphs[0] }
        }
        empty.text = searching ? "No emoji found" : "Emoji you use will appear here."
        empty.isHidden = !glyphs.isEmpty
        grid.reloadData()
        grid.contentOffset = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Like the main keys, the folded Duo can use the full width below the side bar.
        let inset = bounds.width >= 640 ? max(8, safeAreaInsets.left, safeAreaInsets.right) : 8
        let width = max(0, bounds.width - 2 * inset)
        let split = preferences.split && bounds.width >= 640
        back.frame = CGRect(x: inset, y: 0, width: 54, height: 44)
        trailing.frame = CGRect(x: bounds.width - inset - 48, y: 0, width: 48, height: 44)
        clear.frame = trailing.frame.offsetBy(dx: -44, dy: 0)
        let right = clear.isHidden ? trailing.frame.minX : clear.frame.minX
        let searchWidth = min(420, max(0, right - back.frame.maxX - 8))
        search.frame = CGRect(x: (right + back.frame.maxX - searchWidth) / 2, y: 0, width: searchWidth, height: 44)
        tabs.frame = CGRect(x: inset, y: bounds.height - 44, width: width, height: 44)
        let gap: CGFloat = split ? 52 : 0
        let step = max(44, (width - gap) / CGFloat(categories.count))
        tabs.contentSize = CGSize(width: step * CGFloat(categories.count) + gap, height: 44)
        for (index, button) in categories.enumerated() {
            let x = CGFloat(index) * step + (index >= categories.count / 2 ? gap : 0)
            button.frame = CGRect(x: x, y: 0, width: step, height: 44)
        }
        let singleRow = variants?.count == 6
        let height: CGFloat
        if searching {
            height = min(56, max(38, (bounds.height - 44) / 4))
        } else if singleRow {
            height = 64
        } else {
            height = max(0, bounds.height - (tabs.isHidden ? 44 : 88))
        }
        let gridWidth = singleRow ? min(width, 6 * 64 + gap) : width
        let top = singleRow ? (bounds.height + 44 - height) / 2 : 44
        grid.frame = CGRect(x: (bounds.width - gridWidth) / 2, y: top, width: gridWidth, height: height)
        empty.frame = grid.frame
        keys.frame = CGRect(x: 0, y: grid.frame.maxY, width: bounds.width, height: max(0, bounds.height - grid.frame.maxY))
        keys.split = split
        guard layoutSize != grid.bounds.size, width > 0, height > 0 else { return }
        layoutSize = grid.bounds.size
        if searching {
            let flow = UICollectionViewFlowLayout()
            flow.sectionInsetReference = .fromContentInset
            flow.scrollDirection = .horizontal
            flow.minimumLineSpacing = 0
            flow.itemSize = CGSize(width: 48, height: height)
            grid.setCollectionViewLayout(flow, animated: false)
        } else {
            let sides = split ? 2 : 1
            let sideWidth = (gridWidth - gap) / CGFloat(sides)
            let columns = singleRow ? 6 / sides : max(1, Int(sideWidth / 44))
            let rowHeight = height / max(1, floor(height / 44))
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .fractionalWidth(1 / CGFloat(columns)),
                                                               heightDimension: .absolute(rowHeight)))
            let side = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .absolute(sideWidth), heightDimension: .absolute(rowHeight)),
                repeatingSubitem: item, count: columns)
            let row = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(rowHeight)),
                subitems: split ? [side, side] : [side])
            row.interItemSpacing = .fixed(gap)
            // The keyboard has already accounted for the Duo bar. Applying
            // the safe area again makes a full row wider than its container.
            let config = UICollectionViewCompositionalLayoutConfiguration()
            config.contentInsetsReference = .none
            let section = NSCollectionLayoutSection(group: row)
            grid.setCollectionViewLayout(UICollectionViewCompositionalLayout(section: section, configuration: config),
                                         animated: false)
        }
        grid.contentOffset = .zero
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int { glyphs.count }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "emoji", for: indexPath) as! EmojiCell
        let glyph = glyphs[indexPath.item]
        cell.label.text = glyph
        cell.label.backgroundColor = variants == nil ? .clear : .tertiarySystemFill
        cell.accessibilityLabel = glyph
        cell.accessibilityIdentifier = "emoji.\(glyph)"
        let hasTones = variants == nil && (catalog[glyph]?.glyphs.count ?? 0) > 1
        cell.accessibilityHint = hasTones ? "Hold to choose a skin tone" : nil
        cell.accessibilityCustomActions = hasTones ? [
            UIAccessibilityCustomAction(name: "Choose skin tone") { [weak self] _ in
                self?.showVariants(for: glyph)
                return true
            }
        ] : nil
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: false)
        let glyph = glyphs[indexPath.item]
        onFeedback?()
        onInsert?(glyph)
        recent.record(glyph)
        if variants != nil { dismissVariants() }
    }

    private func dismissVariants() {
        variants = nil
        refresh()
        layoutIfNeeded()
        grid.contentOffset = previousOffset
    }

    @objc private func held(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began, variants == nil,
              let index = grid.indexPathForItem(at: gesture.location(in: grid)) else { return }
        showVariants(for: glyphs[index.item])
    }

    private func showVariants(for glyph: String) {
        guard let choices = catalog[glyph]?.glyphs, choices.count > 1 else { return }
        onFeedback?()
        previousOffset = grid.contentOffset
        variants = choices
        refresh()
        UIAccessibility.post(notification: .layoutChanged, argument: grid)
    }
}

private final class EmojiCell: UICollectionViewCell {
    let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isAccessibilityElement = true
        accessibilityTraits = .button
        label.font = .preferredFont(forTextStyle: .title1)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.45
        label.layer.cornerRadius = 10
        label.clipsToBounds = true
        label.textAlignment = .center
        label.frame = bounds.insetBy(dx: 2, dy: 2)
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(label)
        let highlight = UIView()
        highlight.layer.cornerRadius = 12
        highlight.backgroundColor = UIColor.monkeyTeal.withAlphaComponent(0.16)
        selectedBackgroundView = highlight
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Keep the host field focused. These keys edit only the picker's local query.
private final class EmojiSearchKeys: UIView {
    var onKey: ((Key) -> Void)?
    var split = false { didSet { if split != oldValue { setNeedsLayout() } } }
    private var buttons = [UIButton]()

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let layout = KeyboardLayout(size: CGSize(width: bounds.width, height: 39 + bounds.height * 4 / 3),
                                    layer: .letters, showsGlobe: false,
                                    safeInset: max(safeAreaInsets.left, safeAreaInsets.right),
                                    splitEnabled: split, numberRow: false)
        let placements = layout.placements().filter { $0.key.isLetter || $0.key == .shift || $0.key == .backspace }
        if buttons.count != placements.count {
            buttons.forEach { $0.removeFromSuperview() }
            buttons = placements.map { placement in
                let key = placement.key == .shift ? Key.text(" ") : placement.key
                let button = UIButton(type: .system)
                if case .text(let text) = key, text != " " {
                    button.setTitle(text, for: .normal)
                    button.titleLabel?.font = .preferredFont(forTextStyle: .title3)
                    button.titleLabel?.adjustsFontSizeToFitWidth = true
                    button.accessibilityIdentifier = "emoji.search.\(text)"
                } else {
                    let delete = key == .backspace
                    button.setImage(UIImage(systemName: delete ? "delete.left" : "space"), for: .normal)
                    button.accessibilityLabel = delete ? "Delete search character" : "Space"
                }
                button.tintColor = .label
                button.backgroundColor = KeyButton.classicCapColor
                button.layer.cornerRadius = 8
                button.addAction(UIAction { [weak self] _ in self?.onKey?(key) }, for: .touchUpInside)
                addSubview(button)
                return button
            }
        }
        let top = placements.first?.frame.minY ?? 0
        for (button, placement) in zip(buttons, placements) {
            button.frame = placement.frame.offsetBy(dx: 0, dy: -top).insetBy(dx: 2, dy: 2)
        }
    }
}
