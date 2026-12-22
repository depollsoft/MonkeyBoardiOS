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

/// Remembers when each point of a stroke arrived so the trail can fade by age.
struct SwipeTrailStroke {
    private(set) var samples = [(point: CGPoint, time: TimeInterval)]()

    /// Takes the whole stroke so far. Points already seen keep their time, even after
    /// the caller thins a long stroke; a stroke with nothing in common starts over.
    mutating func update(_ points: [CGPoint], at now: TimeInterval) {
        while let last = samples.last {
            if let index = points.lastIndex(of: last.point) {
                samples += points[(index + 1)...].map { ($0, now) }
                return
            }
            samples.removeLast()
        }
        samples = points.map { ($0, now) }
    }

    /// Drops points older than the cutoff, keeping one before it to interpolate from.
    mutating func prune(before cutoff: TimeInterval) {
        guard let first = samples.firstIndex(where: { $0.time > cutoff }) else {
            samples = Array(samples.suffix(1))
            return
        }
        if first > 1 { samples.removeFirst(first - 1) }
    }

    /// The part of the stroke newer than the cutoff, starting partway along a segment when needed.
    func points(after cutoff: TimeInterval) -> [CGPoint] {
        guard let first = samples.firstIndex(where: { $0.time > cutoff }) else { return [] }
        let recent = samples[first...].map(\.point)
        guard first > 0 else { return recent }
        let old = samples[first - 1], new = samples[first]
        let progress = (cutoff - old.time) / (new.time - old.time)
        let start = CGPoint(x: old.point.x + (new.point.x - old.point.x) * progress,
                            y: old.point.y + (new.point.y - old.point.y) * progress)
        return [start] + recent
    }
}

/// Draws the active swipe, fading each stretch out soon after the finger passes.
/// With Reduce Motion the whole path stays until the lift. Points are kept only
/// for the gesture's lifetime.
@MainActor
final class SwipeTrail {
    /// How long a point takes to fade away.
    static let lifetime: TimeInterval = 0.6

    /// Stacked strokes that all end at the finger but reach back different distances.
    /// Their opacities add up to the full color at the finger, so the fade has no seams
    /// and a path crossing itself does not darken.
    @MainActor
    private final class FadingLine {
        private static let steps = 12
        let container = CALayer()
        private let layers = (0..<steps).map { _ in CAShapeLayer() }

        init(width: CGFloat, zPosition: CGFloat) {
            container.zPosition = zPosition
            for layer in layers {
                layer.fillColor = nil
                layer.lineWidth = width
                layer.lineCap = .round
                layer.lineJoin = .round
                container.addSublayer(layer)
            }
        }

        func setColor(_ color: CGColor?) {
            var below: CGFloat = 0
            for (index, layer) in layers.enumerated() {
                guard let color else { layer.strokeColor = nil; continue }
                let total = color.alpha * CGFloat(index + 1) / CGFloat(layers.count)
                layer.strokeColor = color.copy(alpha: 1 - (1 - total) / (1 - below))
                below = total
            }
        }

        func setPaths(_ paths: [CGPath?]) {
            for (layer, path) in zip(layers, paths) { layer.path = path }
        }

        func clearPaths() {
            layers.forEach { $0.path = nil }
        }

        static func paths(for stroke: SwipeTrailStroke, at now: TimeInterval, lifetime: TimeInterval) -> [CGPath?] {
            (0..<steps).map { step in
                let age = lifetime * Double(steps - step) / Double(steps)
                return SwipeTrail.path(through: stroke.points(after: now - age))
            }
        }
    }

    /// CADisplayLink retains its target, so it gets this instead of the trail.
    @MainActor
    private final class Ticker: NSObject {
        weak var trail: SwipeTrail?

        @objc func tick(_ link: CADisplayLink) {
            guard let trail else { return link.invalidate() }
            trail.render(at: CACurrentMediaTime())
        }
    }

    private static let defaultStrokeColor = UIColor(red: 0.02, green: 0.63, blue: 0.57, alpha: 0.78)
    private let outline = FadingLine(width: 9, zPosition: 2.9)
    private let line = FadingLine(width: 6, zPosition: 3)
    private var strokes = [ObjectIdentifier: SwipeTrailStroke]()
    private var current: ObjectIdentifier?
    private var displayLink: CADisplayLink?

    init() {
        outline.container.isHidden = true
        line.container.name = "swipeTrail"
        line.setColor(Self.defaultStrokeColor.cgColor)
    }

    func applyAppearance(_ appearance: KeyboardAppearance) {
        line.setColor((appearance.palette?.swipeTrail ?? Self.defaultStrokeColor).cgColor)
        let outlineColor = appearance.palette?.swipeTrailOutline
        outline.setColor(outlineColor?.cgColor)
        outline.container.isHidden = outlineColor == nil
        if outlineColor == nil { outline.clearPaths() }
    }

    func draw(_ points: [CGPoint], for source: ObjectIdentifier, over view: UIView,
              at now: TimeInterval = CACurrentMediaTime()) {
        guard !points.isEmpty else { return }
        strokes[source, default: SwipeTrailStroke()].update(points, at: now)
        current = source
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for container in [outline.container, line.container] {
            if container.superlayer == nil { view.layer.addSublayer(container) }
            container.removeAllAnimations()
            container.opacity = 1
        }
        CATransaction.commit()
        if render(at: now), displayLink == nil, !UIAccessibility.isReduceMotionEnabled {
            let ticker = Ticker()
            ticker.trail = self
            let link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    /// Forgets strokes that ended while another finger is still swiping.
    func keepOnly(_ sources: some Collection<ObjectIdentifier>) {
        strokes = strokes.filter { sources.contains($0.key) }
    }

    /// Returns false, and stops ticking, once a resting finger's trail has faded away.
    @discardableResult
    func render(at now: TimeInterval) -> Bool {
        guard let current, var stroke = strokes[current] else {
            stopTicking()
            return false
        }
        let lifetime = UIAccessibility.isReduceMotionEnabled ? .infinity : Self.lifetime
        stroke.prune(before: now - lifetime)
        strokes[current] = stroke
        let paths = FadingLine.paths(for: stroke, at: now, lifetime: lifetime)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if !outline.container.isHidden { outline.setPaths(paths) }
        line.setPaths(paths)
        CATransaction.commit()
        let visible = paths.contains { $0 != nil }
        if !visible { stopTicking() }
        return visible
    }

    private func stopTicking() {
        displayLink?.invalidate()
        displayLink = nil
    }

    private static func path(through points: [CGPoint]) -> CGPath? {
        guard let first = points.first, let last = points.last else { return nil }
        let path = CGMutablePath()
        path.move(to: first)
        var previous = first
        for next in points.dropFirst() {
            let middle = CGPoint(x: (next.x + previous.x) / 2, y: (next.y + previous.y) / 2)
            path.addQuadCurve(to: middle, control: previous)
            previous = next
        }
        path.addLine(to: last)
        return path
    }

    func clear(animated: Bool) {
        stopTicking()
        strokes.removeAll()
        current = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for fading in [outline, line] {
            fading.container.opacity = 0
            if animated && !UIAccessibility.isReduceMotionEnabled {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = 1
                fade.toValue = 0
                fade.duration = 0.18
                fading.container.add(fade, forKey: "fade")
            } else {
                fading.container.removeAllAnimations()
                fading.clearPaths()
            }
        }
        CATransaction.commit()
    }
}
