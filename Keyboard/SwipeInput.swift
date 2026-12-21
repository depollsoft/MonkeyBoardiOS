import UIKit

extension UITouch {
    /// Coalescing is optional. Always include the delivered position, even if the
    /// event has no samples or its last sample predates this move or lift.
    func keyboardSamples(in event: UIEvent?) -> [UITouch] {
        guard let samples = event?.coalescedTouches(for: self), let last = samples.last else { return [self] }
        return last.timestamp < timestamp ? samples + [self] : samples
    }
}

/// When and where a tracked touch last reported, used to spot touches whose lift never
/// arrived. iOS can keep such a touch "down" and append later taps to it as moves.
struct TouchActivity {
    /// A swipe silent for this long is abandoned once another finger lands.
    static let abandonedSwipeAge: TimeInterval = 1.5
    private static let restartPause: TimeInterval = 0.2

    private(set) var point: CGPoint
    private(set) var time: TimeInterval

    @MainActor
    init(_ touch: UITouch, in view: UIView?) {
        point = touch.location(in: view)
        time = touch.timestamp
    }

    /// Records a move or lift. Returns false when the touch paused and then teleported: a resting
    /// finger speeds up through nearby samples, so a distant one is a different contact.
    @MainActor
    mutating func follow(_ touch: UITouch, event: UIEvent?, in view: UIView?, keyPitch: CGFloat) -> Bool {
        let jump = max(48, keyPitch * 1.25)
        var continuous = true
        for sample in touch.keyboardSamples(in: event) {
            let next = TouchActivity(sample, in: view)
            if next.time - time >= Self.restartPause,
               hypot(next.point.x - point.x, next.point.y - point.y) >= jump {
                continuous = false
            }
            self = next
        }
        return continuous
    }

    /// The touch can hold a newer time than the last move handled here, because UIKit may
    /// deliver another finger's landing before this one's move in the same event.
    @MainActor
    func isAbandoned(_ touch: UITouch, at now: TimeInterval) -> Bool {
        now - max(time, touch.timestamp) >= Self.abandonedSwipeAge
    }
}

/// A swipe inserts one word. Alternatives and whole-word delete are valid only
/// while that insertion is still immediately before the unchanged cursor.
struct SwipeInsertion {
    let choices: [String]
    private let leading: String
    private let prior: String
    private let following: String
    private(set) var index = 0
    var text: String { leading + choices[index] }

    init?(words: [String], before: String?, after: String?, shift: TypingState.Shift, selected: Bool) {
        guard !words.isEmpty else { return nil }
        let previous = before ?? ""
        let needsSpace = previous.last.map { $0.isLetter || $0.isNumber || ".,?!;:…)]".contains($0) } ?? false
        leading = !selected && needsSpace ? " " : ""
        prior = String(previous.suffix(20))
        following = String((after ?? "").prefix(20))
        choices = words.map { word in
            switch shift {
            case .locked: word.uppercased()
            case .once: word.dropFirst().contains(where: \.isUppercase) ? word : word.prefix(1).uppercased() + word.dropFirst()
            case .off: word
            }
        }
    }

    func matches(before: String?, after: String?, selected: Bool) -> Bool {
        guard let before, !selected else { return false }
        return before.hasSuffix(prior + text) && (after ?? "").prefix(20) == following
    }

    mutating func select(_ position: Int) {
        index = position
    }
}

/// The position samples are kept by the initial key only for the gesture's lifetime.
@MainActor
final class SwipeTrail {
    private static let defaultStrokeColor = UIColor(red: 0.02, green: 0.63, blue: 0.57, alpha: 0.78)
    private let outline = CAShapeLayer()
    private let line = CAShapeLayer()

    init() {
        outline.strokeColor = nil
        outline.fillColor = nil
        outline.lineWidth = 9
        outline.lineCap = .round
        outline.lineJoin = .round
        outline.zPosition = 2.9
        outline.isHidden = true

        line.strokeColor = Self.defaultStrokeColor.cgColor
        line.fillColor = nil
        line.lineWidth = 6
        line.lineCap = .round
        line.lineJoin = .round
        line.zPosition = 3
    }

    func applyAppearance(_ appearance: KeyboardAppearance) {
        line.strokeColor = (appearance.palette?.swipeTrail ?? Self.defaultStrokeColor).cgColor
        if let outlineColor = appearance.palette?.swipeTrailOutline {
            outline.strokeColor = outlineColor.cgColor
            outline.isHidden = false
        } else {
            outline.strokeColor = nil
            outline.isHidden = true
            outline.path = nil
        }
    }

    func draw(_ points: [CGPoint], over view: UIView) {
        guard let first = points.first, let last = points.last else { return }
        let path = CGMutablePath()
        path.move(to: first)
        var previous = first
        for next in points.dropFirst() {
            let middle = CGPoint(x: (next.x + previous.x) / 2, y: (next.y + previous.y) / 2)
            path.addQuadCurve(to: middle, control: previous)
            previous = next
        }
        path.addLine(to: last)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !outline.isHidden {
            if outline.superlayer == nil { view.layer.addSublayer(outline) }
            outline.removeAllAnimations()
            outline.opacity = 1
            outline.path = path
        }
        if line.superlayer == nil { view.layer.addSublayer(line) }
        line.removeAllAnimations()
        line.opacity = 1
        line.path = path
        CATransaction.commit()
    }

    func clear(animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outline.opacity = 0
        line.opacity = 0
        if animated && !UIAccessibility.isReduceMotionEnabled {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            fade.duration = 0.18
            if !outline.isHidden {
                outline.add(fade, forKey: "fade")
            }
            line.add(fade, forKey: "fade")
        } else {
            outline.removeAllAnimations()
            outline.path = nil
            line.removeAllAnimations()
            line.path = nil
        }
        CATransaction.commit()
    }
}
