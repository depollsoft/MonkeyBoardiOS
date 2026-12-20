import UIKit

/// Native-feeling on-device dictation panel hosted directly inside KeyboardView.
final class DictationPanel: UIView {
    var onCancel: (() -> Void)?
    var onInsert: (() -> Void)?
    var onToggleSmartCleanup: ((Bool) -> Void)?
    var onErrorAction: ((DictationController.ErrorAction) -> Void)?

    private static let tealAccent = UIColor.monkeyTeal

    private static let cardBackground = UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.23, alpha: 1)
            : UIColor.white.withAlphaComponent(0.92)
    }

    private var smartCleanup: Bool
    private var currentErrorAction: DictationController.ErrorAction?

    private let contentStack = UIStackView()
    private let topRow = UIStackView()
    private let cancelButton = UIButton(type: .system)
    private let statusDot = UIView()
    private let statusLabel = UILabel()
    private let modeButton = UIButton(type: .system)

    private let transcriptCard = UIView()
    private let transcriptView = UITextView()
    private var displayedTranscript: SpeechTranscriptUpdate?
    private let placeholderLabel = UILabel()

    private let bottomRow = UIStackView()
    let microphoneView = UIView()
    private let waveform = AudioWaveformView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let primaryButton = UIButton(type: .system)

    init(smartCleanup: Bool) {
        self.smartCleanup = smartCleanup
        super.init(frame: .zero)
        accessibilityIdentifier = "dictation.panel"
        accessibilityViewIsModal = true
        setupViews()
        updateModeButton()
        apply(state: .starting)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupViews() {
        contentStack.axis = .vertical
        contentStack.spacing = 8
        contentStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(contentStack)

        // Top row: Cancel | Status | Clean/Raw mode toggle
        topRow.axis = .horizontal
        topRow.alignment = .center
        topRow.spacing = 8

        var cancelConfig = UIButton.Configuration.plain()
        cancelConfig.image = UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .semibold))
        cancelConfig.baseForegroundColor = .secondaryLabel
        cancelButton.configuration = cancelConfig
        cancelButton.accessibilityLabel = "Cancel dictation"
        cancelButton.accessibilityIdentifier = "dictation.cancel"
        cancelButton.addAction(UIAction { [weak self] _ in self?.onCancel?() }, for: .touchUpInside)

        statusDot.layer.cornerRadius = 4
        statusDot.backgroundColor = Self.tealAccent
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusDot.widthAnchor.constraint(equalToConstant: 8),
            statusDot.heightAnchor.constraint(equalToConstant: 8)
        ])

        statusLabel.font = .preferredFont(forTextStyle: .subheadline)
        statusLabel.adjustsFontForContentSizeCategory = true
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.lineBreakMode = .byTruncatingTail

        let statusPill = UIStackView(arrangedSubviews: [statusDot, statusLabel])
        statusPill.axis = .horizontal
        statusPill.alignment = .center
        statusPill.spacing = 6
        statusPill.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let leftSpacer = UIView()
        let rightSpacer = UIView()
        leftSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)
        rightSpacer.setContentHuggingPriority(.fittingSizeLevel, for: .horizontal)

        modeButton.accessibilityIdentifier = "dictation.mode"
        modeButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.smartCleanup.toggle()
            self.updateModeButton()
            self.onToggleSmartCleanup?(self.smartCleanup)
        }, for: .touchUpInside)

        topRow.addArrangedSubview(cancelButton)
        topRow.addArrangedSubview(leftSpacer)
        topRow.addArrangedSubview(statusPill)
        topRow.addArrangedSubview(rightSpacer)
        topRow.addArrangedSubview(modeButton)

        // Middle transcript card
        transcriptCard.backgroundColor = Self.cardBackground
        transcriptCard.layer.cornerCurve = .continuous
        transcriptCard.layer.cornerRadius = 14
        transcriptCard.translatesAutoresizingMaskIntoConstraints = false

        transcriptView.backgroundColor = .clear
        transcriptView.isEditable = false
        transcriptView.isSelectable = false
        transcriptView.showsHorizontalScrollIndicator = false
        transcriptView.textContainerInset = UIEdgeInsets(top: 10, left: 12, bottom: 10, right: 12)
        transcriptView.textContainer.lineFragmentPadding = 0
        transcriptView.font = .preferredFont(forTextStyle: .body)
        transcriptView.adjustsFontForContentSizeCategory = true
        transcriptView.accessibilityIdentifier = "dictation.transcript"
        transcriptView.translatesAutoresizingMaskIntoConstraints = false

        placeholderLabel.text = "Speak naturally. Pause, ramble, or self-correct."
        placeholderLabel.font = .preferredFont(forTextStyle: .subheadline)
        placeholderLabel.adjustsFontForContentSizeCategory = true
        placeholderLabel.textColor = .secondaryLabel
        placeholderLabel.numberOfLines = 0
        placeholderLabel.textAlignment = .center
        placeholderLabel.translatesAutoresizingMaskIntoConstraints = false

        transcriptCard.addSubview(transcriptView)
        transcriptCard.addSubview(placeholderLabel)

        // Bottom controls: waveform + spinner + primary action
        bottomRow.axis = .horizontal
        bottomRow.alignment = .center
        bottomRow.spacing = 12

        waveform.tintColor = Self.tealAccent
        waveform.setContentHuggingPriority(.defaultLow, for: .horizontal)
        waveform.translatesAutoresizingMaskIntoConstraints = false

        spinner.hidesWhenStopped = true
        spinner.color = Self.tealAccent

        primaryButton.accessibilityIdentifier = "dictation.action"
        primaryButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let errorAction = self.currentErrorAction {
                self.onErrorAction?(errorAction)
            } else {
                self.onInsert?()
            }
        }, for: .touchUpInside)

        microphoneView.isHidden = true
        microphoneView.translatesAutoresizingMaskIntoConstraints = false
        let micWidth = microphoneView.widthAnchor.constraint(equalToConstant: 24)
        micWidth.priority = .defaultHigh
        micWidth.isActive = true
        microphoneView.heightAnchor.constraint(equalToConstant: 30).isActive = true
        bottomRow.addArrangedSubview(microphoneView)
        bottomRow.addArrangedSubview(waveform)
        bottomRow.addArrangedSubview(spinner)
        bottomRow.addArrangedSubview(primaryButton)

        contentStack.addArrangedSubview(topRow)
        contentStack.addArrangedSubview(transcriptCard)
        contentStack.addArrangedSubview(bottomRow)

        let maxWidth = contentStack.widthAnchor.constraint(equalToConstant: 680)
        maxWidth.priority = .defaultHigh

        NSLayoutConstraint.activate([
            maxWidth,
            contentStack.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -24),
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            contentStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),

            cancelButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 40),
            cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 36),
            modeButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),

            transcriptView.topAnchor.constraint(equalTo: transcriptCard.topAnchor),
            transcriptView.bottomAnchor.constraint(equalTo: transcriptCard.bottomAnchor),
            transcriptView.leadingAnchor.constraint(equalTo: transcriptCard.leadingAnchor),
            transcriptView.trailingAnchor.constraint(equalTo: transcriptCard.trailingAnchor),

            placeholderLabel.leadingAnchor.constraint(equalTo: transcriptCard.leadingAnchor, constant: 16),
            placeholderLabel.trailingAnchor.constraint(equalTo: transcriptCard.trailingAnchor, constant: -16),
            placeholderLabel.centerYAnchor.constraint(equalTo: transcriptCard.centerYAnchor),

            waveform.heightAnchor.constraint(equalToConstant: 30),
            primaryButton.heightAnchor.constraint(equalToConstant: 40),
            primaryButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 108)
        ])
    }

    func updateSmartCleanup(_ enabled: Bool) {
        guard smartCleanup != enabled else { return }
        smartCleanup = enabled
        updateModeButton()
    }

    private func updateModeButton() {
        var config = UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.imagePadding = 5
        config.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 10, bottom: 5, trailing: 10)
        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        if smartCleanup {
            config.title = "Clean"
            config.image = UIImage(systemName: "sparkles", withConfiguration: symbolConfig)
            config.baseForegroundColor = Self.tealAccent
            config.baseBackgroundColor = Self.tealAccent
            modeButton.accessibilityLabel = "Smart cleanup on"
            modeButton.accessibilityHint = "Removes fillers, fixes punctuation, and resolves self-corrections"
        } else {
            config.title = "Raw"
            config.image = UIImage(systemName: "text.quote", withConfiguration: symbolConfig)
            config.baseForegroundColor = .secondaryLabel
            config.baseBackgroundColor = .systemGray3
            modeButton.accessibilityLabel = "Raw dictation mode"
            modeButton.accessibilityHint = "Inserts spoken words without cleanup"
        }
        var titleAttr = AttributeContainer()
        titleAttr.font = UIFont.systemFont(ofSize: 13, weight: .semibold)
        config.attributedTitle = AttributedString(config.title ?? "", attributes: titleAttr)
        modeButton.configuration = config
    }

    func apply(state: DictationController.State) {
        switch state {
        case .starting, .listening:
            modeButton.isEnabled = true
        default:
            modeButton.isEnabled = false
            microphoneView.isHidden = true
        }
        currentErrorAction = nil
        switch state {
        case .idle:
            displayedTranscript = nil
            stopPulse()
            spinner.stopAnimating()
            waveform.reset()

        case .starting:
            statusLabel.text = "Starting on-device mic…"
            statusDot.backgroundColor = Self.tealAccent
            statusDot.isHidden = false
            startPulse()
            displayedTranscript = nil
            transcriptView.attributedText = nil
            placeholderLabel.text = "Preparing on-device speech recognition…"
            placeholderLabel.isHidden = false
            waveform.isHidden = false
            waveform.reset()
            spinner.startAnimating()
            configurePrimaryButton(title: "Insert", symbol: "checkmark", enabled: false, prominent: true)

        case let .listening(update):
            waveform.push(level: update.audioLevel)
            // Avoid laying out text or rebuilding buttons on every audio buffer.
            if let displayedTranscript, displayedTranscript.finalizedText == update.finalizedText,
               displayedTranscript.volatileText == update.volatileText, displayedTranscript.source == update.source {
                return
            }
            displayedTranscript = update
            statusLabel.text = "Listening on device"
            statusDot.backgroundColor = Self.tealAccent
            statusDot.isHidden = false
            startPulse()
            spinner.stopAnimating()
            waveform.isHidden = false

            let text = update.fullText
            let hasText = !text.isEmpty
            placeholderLabel.text = "Speak naturally. Pause, ramble, or self-correct."
            placeholderLabel.isHidden = hasText
            displayTranscript(text, finalized: update.finalizedText)
            configurePrimaryButton(
                title: hasText ? "Insert" : "Done",
                symbol: hasText ? "arrow.up.circle.fill" : "stop.fill",
                enabled: true,
                prominent: true
            )

        case let .cleaning(raw):
            statusLabel.text = smartCleanup ? "Cleaning up…" : "Finishing…"
            statusDot.backgroundColor = Self.tealAccent
            statusDot.isHidden = false
            stopPulse()
            waveform.isHidden = true
            spinner.startAnimating()
            placeholderLabel.text = "Finishing dictation…"
            placeholderLabel.isHidden = !raw.isEmpty
            displayTranscript(DictationSpacing.normalize(raw))
            configurePrimaryButton(title: smartCleanup ? "Polishing…" : "Finishing…",
                                   symbol: smartCleanup ? "sparkles" : "checkmark", enabled: false, prominent: true)

        case let .error(title, message, action):
            statusLabel.text = title
            statusDot.backgroundColor = .systemOrange
            statusDot.isHidden = false
            stopPulse()
            spinner.stopAnimating()
            waveform.isHidden = true
            displayedTranscript = nil
            transcriptView.attributedText = nil
            placeholderLabel.text = message
            placeholderLabel.isHidden = false
            currentErrorAction = action
            switch action {
            case .openSettings:
                configurePrimaryButton(title: "Settings", symbol: "gear", enabled: true, prominent: true)
            case .dismiss:
                configurePrimaryButton(title: "Done", symbol: "checkmark", enabled: true, prominent: true)
            case .retry:
                configurePrimaryButton(title: "Try Again", symbol: "arrow.clockwise", enabled: true, prominent: true)
            }
        }
    }

    private func configurePrimaryButton(title: String, symbol: String, enabled: Bool, prominent: Bool) {
        var config = prominent ? UIButton.Configuration.filled() : UIButton.Configuration.tinted()
        config.cornerStyle = .capsule
        config.baseBackgroundColor = Self.tealAccent
        config.baseForegroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(white: 0.08, alpha: 1) : .white
        }
        config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold))
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)
        var attrs = AttributeContainer()
        attrs.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        config.attributedTitle = AttributedString(title, attributes: attrs)
        primaryButton.configuration = config
        primaryButton.isEnabled = enabled
        primaryButton.accessibilityLabel = title
    }

    private func displayTranscript(_ text: String, finalized: String? = nil) {
        let result = NSMutableAttributedString(
            string: text,
            attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.label]
        )
        if let finalized {
            // Measure the stable prefix. Spacing inside a tentative suffix can
            // depend on a URL or a quote that started in an earlier segment.
            let start = min(result.length, DictationSpacing.normalize(finalized).utf16.count)
            result.addAttribute(.foregroundColor, value: UIColor.secondaryLabel,
                                range: NSRange(location: start, length: result.length - start))
        }
        transcriptView.attributedText = result
        scrollTranscriptToBottom()
    }

    private func scrollTranscriptToBottom() {
        let length = transcriptView.textStorage.length
        guard length > 0 else { return }
        transcriptView.scrollRangeToVisible(NSRange(location: max(0, length - 1), length: 1))
    }

    private func startPulse() {
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        guard statusDot.layer.animation(forKey: "pulse") == nil else { return }
        let anim = CABasicAnimation(keyPath: "opacity")
        anim.fromValue = 1.0
        anim.toValue = 0.28
        anim.duration = 0.75
        anim.autoreverses = true
        anim.repeatCount = .infinity
        statusDot.layer.add(anim, forKey: "pulse")
    }

    private func stopPulse() {
        statusDot.layer.removeAnimation(forKey: "pulse")
        statusDot.alpha = 1
    }
}

/// Compact multi-bar live audio level meter.
final class AudioWaveformView: UIView {
    private let barCount = 15
    private var bars = [UIView]()
    private var levels: [CGFloat]

    override init(frame: CGRect) {
        levels = Array(repeating: 0.14, count: barCount)
        super.init(frame: frame)
        isAccessibilityElement = false
        for _ in 0..<barCount {
            let bar = UIView()
            bar.layer.cornerCurve = .continuous
            bar.backgroundColor = tintColor
            addSubview(bar)
            bars.append(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        for bar in bars {
            bar.backgroundColor = tintColor
        }
    }

    func reset() {
        levels = Array(repeating: 0.14, count: barCount)
        setNeedsLayout()
    }

    func push(level: Float) {
        if UIAccessibility.isReduceMotionEnabled {
            let clamped = CGFloat(min(1, max(0.18, level)))
            levels = (0..<barCount).map { i in
                let centerWeight = 1 - abs(CGFloat(i) - CGFloat(barCount - 1) / 2) / CGFloat(barCount)
                return max(0.16, clamped * centerWeight)
            }
            setNeedsLayout()
            return
        }
        levels.removeFirst()
        let shaped = CGFloat(max(0.14, min(1.0, pow(Double(level), 0.75))))
        levels.append(shaped)
        UIView.animate(withDuration: 0.08, delay: 0, options: [.beginFromCurrentState, .curveEaseOut]) {
            self.layoutBars()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutBars()
    }

    private func layoutBars() {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let barWidth: CGFloat = 3.5
        let spacing: CGFloat = 4
        let totalWidth = CGFloat(barCount) * barWidth + CGFloat(barCount - 1) * spacing
        let startX = max(0, (bounds.width - totalWidth) / 2)
        let maxHeight = max(6, bounds.height - 4)
        for (index, bar) in bars.enumerated() {
            let ratio = levels[index]
            let height = max(4, maxHeight * ratio)
            let x = startX + CGFloat(index) * (barWidth + spacing)
            let y = (bounds.height - height) / 2
            bar.frame = CGRect(x: x, y: y, width: barWidth, height: height)
            bar.layer.cornerRadius = barWidth / 2
            bar.alpha = 0.45 + 0.55 * ratio
        }
    }
}
