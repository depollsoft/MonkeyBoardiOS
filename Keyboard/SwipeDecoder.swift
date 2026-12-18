import CoreGraphics
import Foundation

// The app, extension and test bundle each ship the same ordered list. Loading it
// once off the touch path also keeps input and gesture data entirely on-device.
private final class SwipeResources: NSObject {}

struct SwipeLexicon: Sendable {
    struct Entry: Sendable {
        let word: String
        let keys: [UInt8]
        let prior: Double
    }

    static let shared: SwipeLexicon = {
        let resource = Bundle(for: SwipeResources.self).url(forResource: "English", withExtension: "txt")
        guard let resource, let text = try? String(contentsOf: resource, encoding: .utf8) else {
            assertionFailure("Missing swipe vocabulary")
            return SwipeLexicon("")
        }
        return SwipeLexicon(text)
    }()

    // Broken contraction stems split out of OpenSubtitles (e.g. "didn't" -> "didn").
    private static let excludedTokens: Set<String> = [
        "didn", "doesn", "couldn", "wouldn", "shouldn", "isn", "aren",
        "wasn", "weren", "hasn", "hadn", "ain"
    ]

    private(set) var buckets = Array(repeating: [Entry](), count: 26 * 26)

    // Share the most frequent spellings with tap correction and completions. No history
    // from the host text field is stored in the lexicon.
    private(set) var commonWords = [String: Int]()
    private var completionsByFirstLetter = Array(repeating: [(word: String, lower: String, rank: Int)](), count: 26)

    init(_ text: String) {
        for (rank, token) in text.split(separator: "\n").enumerated() {
            let word = String(token)
            let lowerWord = word.lowercased()
            if Self.excludedTokens.contains(lowerWord) { continue }
            if rank < 12_000 { commonWords[lowerWord] = rank }
            if rank < 15_000, let firstByte = lowerWord.utf8.first, (97...122).contains(firstByte) {
                completionsByFirstLetter[Int(firstByte - 97)].append((word, lowerWord, rank))
            }
            var keys = [UInt8]()
            for byte in token.utf8 {
                let lower = byte | 32
                guard (97...122).contains(lower), keys.last != lower - 97 else { continue }
                keys.append(lower - 97)
            }
            guard keys.count >= 2, let start = keys.first, let end = keys.last else { continue }
            // Keep the slope gentle across everyday words so geometry decides between common
            // neighbors ("the"/"there", "is"/"its", "people"/"purple"), with a steeper tail
            // so rare subtitle tokens ("ita", "yiu", "thr") don't beat everyday words.
            var prior = 0.08 * log(Double(rank + 150) / 150.0)
            let tailStart = keys.count <= 3 ? 2_000 : 4_000
            if rank >= tailStart {
                let tail = log(Double(rank) / Double(tailStart))
                prior += (keys.count <= 3 ? 0.38 : 0.18) * tail
            }
            let entry = Entry(word: word, keys: keys, prior: prior)
            buckets[Int(start) * 26 + Int(end)].append(entry)
        }
    }

    func completions(forPrefix prefix: String, limit: Int = 5) -> [(word: String, rank: Int)] {
        guard limit > 0, let firstByte = prefix.utf8.first, (97...122).contains(firstByte) else { return [] }
        var result = [(word: String, rank: Int)]()
        result.reserveCapacity(limit)
        for item in completionsByFirstLetter[Int(firstByte - 97)] {
            if item.lower.hasPrefix(prefix), item.lower != prefix {
                result.append((item.word, item.rank))
                if result.count >= limit { break }
            }
        }
        return result
    }
}

/// Compares the finger's path to polylines through the displayed letters.
/// Coordinates use key widths and row heights. Only the empty split gap shrinks.
struct SwipeDecoder: Sendable {
    private struct Point: Sendable {
        let x, y: Double
        func squaredDistance(_ other: Point) -> Double {
            let dx = x - other.x, dy = y - other.y
            return dx * dx + dy * dy
        }
        func toward(_ other: Point, by t: Double) -> Point {
            Point(x: x + (other.x - x) * t, y: y + (other.y - y) * t)
        }
    }

    private let pitch: CGSize
    private let gapStart, gapEnd: Double
    private let topRowY, bottomRowY: Double
    private var centers = Array(repeating: [Point](), count: 26)

    init(keys: [(String, CGRect)]) {
        pitch = keys.first?.1.size ?? CGSize(width: 1, height: 1)
        // The two G centers delimit the thumb groups. Collapsing the empty split gap
        // keeps cross-gap swipes close to standard QWERTY proportions.
        let g = keys.filter { $0.0 == "g" }.map { $0.1.midX }
        gapStart = g.min() ?? 0
        gapEnd = g.max() ?? 0
        let ys = keys.map { Double($0.1.midY) }
        topRowY = ys.min() ?? 0
        bottomRowY = ys.max() ?? 0
        for (letter, frame) in keys {
            guard let byte = letter.utf8.first, (97...122).contains(byte) else { continue }
            let center = normalize(CGPoint(x: frame.midX, y: frame.midY))
            centers[Int(byte - 97)].append(center)
        }
    }

    private func normalize(_ p: CGPoint) -> Point {
        let span = gapEnd - gapStart
        // Keep a small offset between duplicated left/right G and V while collapsing
        // the wide split gap so cross-gap turns match standard QWERTY geometry.
        let compressed = max(0, span - 0.35 * pitch.width)
        let progress = min(1, max(0, (p.x - gapStart) / max(span, 1)))
        let rawY = Double(p.y)
        let adjustedY: Double
        if rawY < topRowY && rawY >= topRowY - 1.45 * pitch.height {
            // Overshooting upward onto the number row projects onto the top letter row
            // so swiping across numbers does not distort path length or letter proximity.
            adjustedY = topRowY
        } else if rawY > bottomRowY && rawY <= bottomRowY + 1.1 * pitch.height {
            // Softly compress mild downward overshoot onto Space, Comma or Period.
            adjustedY = bottomRowY + (rawY - bottomRowY) * 0.35
        } else {
            adjustedY = rawY
        }
        return Point(x: (p.x - compressed * progress) / pitch.width, y: adjustedY / pitch.height)
    }

    private func nearby(_ p: Point, radiusSq: Double = 2.4, limit: Int = 6) -> [Int] {
        var found = [(index: Int, dist: Double)]()
        found.reserveCapacity(8)
        for index in centers.indices {
            var best = Double.infinity
            for center in centers[index] {
                let d = p.squaredDistance(center)
                if d < best { best = d }
            }
            if best < radiusSq { found.append((index, best)) }
        }
        found.sort { $0.dist < $1.dist }
        if found.count > limit { found.removeSubrange(limit...) }
        return found.map(\.index)
    }

    private func closestKey(_ p: Point) -> Int? {
        var bestIndex: Int?
        var bestDistance = Double.infinity
        for index in centers.indices {
            for center in centers[index] {
                let d = p.squaredDistance(center)
                if d < bestDistance {
                    bestDistance = d
                    bestIndex = index
                }
            }
        }
        return bestIndex
    }

    private static let intervals = 24

    // Uniform arc-length samples make recognition independent of finger speed.
    private static func sample(_ path: [Point], length: Double, into result: inout [Point]) {
        result.removeAll(keepingCapacity: true)
        var segment = 1
        var start = 0.0
        var distance = path[0].squaredDistance(path[1]).squareRoot()
        for i in 0...intervals {
            let position = Double(i) * length / Double(intervals)
            while start + distance < position && segment < path.count - 1 {
                start += distance
                segment += 1
                distance = path[segment - 1].squaredDistance(path[segment]).squareRoot()
            }
            result.append(path[segment - 1].toward(path[segment], by: (position - start) / max(0.0001, distance)))
        }
    }

    private static func pointToSegmentSquaredDistance(_ p: Point, _ a: Point, _ b: Point) -> Double {
        let abx = b.x - a.x, aby = b.y - a.y
        let abLenSq = abx * abx + aby * aby
        if abLenSq < 1e-8 { return p.squaredDistance(a) }
        let t = min(1.0, max(0.0, ((p.x - a.x) * abx + (p.y - a.y) * aby) / abLenSq))
        return p.squaredDistance(Point(x: a.x + abx * t, y: a.y + aby * t))
    }

    private static func normalizeShape(_ points: [Point], into result: inout [Point]) {
        result.removeAll(keepingCapacity: true)
        var cx = 0.0, cy = 0.0
        for p in points { cx += p.x; cy += p.y }
        let count = Double(points.count)
        cx /= count; cy /= count
        var variance = 0.0
        for p in points {
            let dx = p.x - cx, dy = p.y - cy
            variance += dx * dx + dy * dy
        }
        let scale = max(0.5, (variance / count).squareRoot())
        for p in points {
            result.append(Point(x: (p.x - cx) / scale, y: (p.y - cy) / scale))
        }
    }

    private static func softSquared(_ squaredDistance: Double, deadZone: Double, cap: Double) -> Double {
        let distance = squaredDistance.squareRoot()
        if distance <= deadZone { return 0 }
        let excess = distance - deadZone
        return min(excess * excess, cap)
    }

    func candidates(for input: [CGPoint], lexicon: SwipeLexicon = .shared) -> [String] {
        guard let first = input.first, let last = input.last else { return [] }
        let origin = normalize(first), end = normalize(last)
        let starts = nearby(origin), ends = nearby(end)
        guard !starts.isEmpty, !ends.isEmpty else { return [] }
        var trace = [origin]
        var length = 0.0
        for touch in input.dropFirst() {
            let point = normalize(touch)
            let distance = trace[trace.count - 1].squaredDistance(point).squareRoot()
            guard distance > 0.08 else { continue }
            trace.append(point)
            length += distance
        }
        guard trace.count > 1, length > 0.36 else { return [] }
        // Ignore short wiggles that stay on a single key while allowing short adjacent-key swipes.
        if length <= 0.52 && closestKey(origin) == closestKey(end) { return [] }

        var samples = [Point]()
        Self.sample(trace, length: length, into: &samples)
        var sampleShape = [Point]()
        Self.normalizeShape(samples, into: &sampleShape)

        // Segment-based proximity lets fast swipes pass over a key without landing a sample
        // right on its center, and a small dead zone forgives grazing a key's edge.
        let misses = centers.map { locations in
            locations.map { target -> Double in
                var best = 4.0
                for i in 0..<(trace.count - 1) {
                    let d = Self.pointToSegmentSquaredDistance(target, trace[i], trace[i + 1])
                    if d < best { best = d }
                }
                return Self.softSquared(best, deadZone: 0.30, cap: 2.2)
            }
        }

        let sampleCount = samples.count
        let band = 3
        var dtwPrev = Array(repeating: Double.infinity, count: sampleCount)
        var dtwCurr = Array(repeating: Double.infinity, count: sampleCount)

        var best = [(word: String, score: Double)]()
        var ideal = [Point]()
        var template = [Point]()
        var templateShape = [Point]()
        ideal.reserveCapacity(24)
        template.reserveCapacity(sampleCount)
        templateShape.reserveCapacity(sampleCount)

        for start in starts {
            for finish in ends {
                for entry in lexicon.buckets[start * 26 + finish] {
                    // For the repeated G and V keys, compare both routes. Bound
                    // the search even for unusual words with many repetitions.
                    var variants = 1
                    var variant = 0
                    var bestScore = best.count == 3 ? best[2].score : 4.2
                    var matches = false
                    repeat {
                        ideal.removeAll(keepingCapacity: true)
                        var bit = 1
                        var distance = 0.0, miss = 0.0
                        for code in entry.keys {
                            let locations = centers[Int(code)]
                            guard !locations.isEmpty else { break }
                            let side = locations.count > 1 && variant & bit != 0 ? 1 : 0
                            let point = locations[side]
                            if !ideal.isEmpty && ideal.count < entry.keys.count - 1 {
                                miss += misses[Int(code)][side]
                            }
                            if locations.count > 1 { bit <<= 1 }
                            if let previous = ideal.last {
                                distance += point.squaredDistance(previous).squareRoot()
                            }
                            ideal.append(point)
                        }
                        variants = min(bit, 16)
                        variant += 1
                        guard ideal.count == entry.keys.count,
                              distance < 2.4 * length + 1.8, length < 2.1 * distance + 1.8 else { continue }
                        let startError = Self.softSquared(origin.squaredDistance(ideal[0]), deadZone: 0.12, cap: 3.0)
                        let endError = Self.softSquared(end.squaredDistance(ideal[ideal.count - 1]), deadZone: 0.12, cap: 3.0)
                        let anchors = startError + endError
                        let mismatch = abs(distance - length) / max(distance, length)
                        let interiorCount = max(1, entry.keys.count - 2)
                        let missTerm = entry.keys.count > 2 ? 0.85 * miss / Double(interiorCount) : 0.0
                        var score = entry.prior + missTerm + 0.52 * anchors + 0.65 * mismatch * mismatch
                        guard score < bestScore else { continue }

                        Self.sample(ideal, length: distance, into: &template)
                        Self.normalizeShape(template, into: &templateShape)

                        // Banded monotonic DTW aligns rounded turns while preserving letter order,
                        // blending absolute keyboard position with scale-invariant stroke shape.
                        for j in 0..<sampleCount { dtwPrev[j] = Double.infinity }
                        let loc0 = min(samples[0].squaredDistance(template[0]), 3.0)
                        let shp0 = min(sampleShape[0].squaredDistance(templateShape[0]), 2.5)
                        dtwPrev[0] = 1.05 * loc0 + 0.35 * shp0

                        var pruned = false
                        let budget = (bestScore - score) * Double(sampleCount)
                        for i in 1..<sampleCount {
                            let jLo = max(0, i - band)
                            let jHi = min(sampleCount - 1, i + band)
                            for j in max(0, jLo - 1)...min(sampleCount - 1, jHi + 1) { dtwCurr[j] = Double.infinity }
                            var rowMin = Double.infinity
                            let si = samples[i], ssi = sampleShape[i]
                            for j in jLo...jHi {
                                var prev = dtwPrev[j] + 0.03
                                if j > 0 {
                                    let diag = dtwPrev[j - 1]
                                    if diag < prev { prev = diag }
                                    let left = dtwCurr[j - 1] + 0.03
                                    if left < prev { prev = left }
                                }
                                let loc = min(si.squaredDistance(template[j]), 3.0)
                                let shp = min(ssi.squaredDistance(templateShape[j]), 2.5)
                                let cost = prev + 1.05 * loc + 0.35 * shp
                                dtwCurr[j] = cost
                                if cost < rowMin { rowMin = cost }
                            }
                            swap(&dtwPrev, &dtwCurr)
                            if rowMin >= budget { pruned = true; break }
                        }
                        if !pruned {
                            score += dtwPrev[sampleCount - 1] / Double(sampleCount)
                            if score < bestScore {
                                matches = true
                                bestScore = score
                            }
                        }
                    } while variant < variants
                    if matches {
                        best.append((entry.word, bestScore))
                        best.sort { $0.score < $1.score }
                        if best.count > 3 { best.removeLast() }
                    }
                }
            }
        }
        return best.map(\.word)
    }
}
