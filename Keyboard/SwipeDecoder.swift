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

    struct PrefixPrediction: Sendable {
        let letterProbabilities: [Double]
        let endOfWordProbability: Double

        func probability(for letter: Character) -> Double {
            guard let ascii = letter.asciiValue else { return 0 }
            let lower = ascii | 32
            guard (97...122).contains(lower) else { return 0 }
            return letterProbabilities[Int(lower - 97)]
        }
    }

    private struct PrefixEntry: Sendable {
        let word: String
        let weight: Double
    }

    private static let contractionFragments: Set<String> = [
        "didn", "doesn", "isn", "wasn", "wouldn", "couldn",
        "aren", "ain", "shouldn", "weren", "hasn", "hadn"
    ]

    static let shared: SwipeLexicon = {
        let resource = Bundle(for: SwipeResources.self).url(forResource: "English", withExtension: "txt")
        guard let resource, let text = try? String(contentsOf: resource, encoding: .utf8) else {
            assertionFailure("Missing swipe vocabulary")
            return SwipeLexicon("")
        }
        return SwipeLexicon(text)
    }()

    private(set) var buckets = Array(repeating: [Entry](), count: 26 * 26)

    // Share the most frequent spellings with tap correction. No history from
    // the host text field is stored in the lexicon.
    private(set) var commonWords = [String: Int]()

    private let prefixEntries: [PrefixEntry]
    private let initialPrediction: PrefixPrediction
    private let bigramPredictions: [PrefixPrediction]

    init(_ text: String) {
        var prefixWeights = [String: Double]()
        prefixWeights.reserveCapacity(20_000)
        var initialCounts = Array(repeating: 0.0, count: 26)
        var initialTotal = 0.0
        var bigramCounts = Array(repeating: Array(repeating: 0.0, count: 26), count: 26)
        var bigramTotals = Array(repeating: 0.0, count: 26)

        for (rank, token) in text.split(separator: "\n").enumerated() {
            let lowerWord = token.lowercased()
            let isFragment = Self.contractionFragments.contains(lowerWord)
            if rank < 12_000 && !isFragment { commonWords[lowerWord] = rank }
            if rank < 20_000 && !isFragment {
                var cleanBytes = [UInt8]()
                cleanBytes.reserveCapacity(lowerWord.utf8.count)
                for byte in lowerWord.utf8 {
                    let lower = byte | 32
                    if (97...122).contains(lower) {
                        cleanBytes.append(lower)
                    }
                }
                if !cleanBytes.isEmpty {
                    let clean = String(decoding: cleanBytes, as: UTF8.self)
                    let weight = 1.0 / pow(Double(rank + 20), 0.85)
                    prefixWeights[clean, default: 0] += weight
                    let first = Int(cleanBytes[0] - 97)
                    initialCounts[first] += weight
                    initialTotal += weight
                    if cleanBytes.count >= 2 {
                        for i in 0..<(cleanBytes.count - 1) {
                            let a = Int(cleanBytes[i] - 97)
                            let b = Int(cleanBytes[i + 1] - 97)
                            bigramCounts[a][b] += weight
                            bigramTotals[a] += weight
                        }
                    }
                }
            }
            var keys = [UInt8]()
            for byte in token.utf8 {
                let lower = byte | 32
                guard (97...122).contains(lower), keys.last != lower - 97 else { continue }
                keys.append(lower - 97)
            }
            guard keys.count >= 2, let start = keys.first, let end = keys.last else { continue }
            let entry = Entry(word: String(token), keys: keys, prior: 0.036 * log(Double(rank + 25)))
            buckets[Int(start) * 26 + Int(end)].append(entry)
        }

        prefixEntries = prefixWeights
            .map { PrefixEntry(word: $0.key, weight: $0.value) }
            .sorted { $0.word < $1.word }
        if initialTotal > 0 {
            initialPrediction = PrefixPrediction(
                letterProbabilities: initialCounts.map { $0 / initialTotal },
                endOfWordProbability: 0
            )
        } else {
            initialPrediction = PrefixPrediction(letterProbabilities: Array(repeating: 0, count: 26), endOfWordProbability: 0)
        }
        bigramPredictions = (0..<26).map { i in
            let total = bigramTotals[i]
            if total > 0 {
                return PrefixPrediction(letterProbabilities: bigramCounts[i].map { $0 / total }, endOfWordProbability: 0)
            }
            return PrefixPrediction(letterProbabilities: Array(repeating: 0, count: 26), endOfWordProbability: 0)
        }
    }

    /// Predicts next-letter and end-of-word probabilities for the lowercase ASCII prefix being typed.
    func nextKeyPrediction(for prefix: String) -> PrefixPrediction {
        var cleanBytes = [UInt8]()
        cleanBytes.reserveCapacity(prefix.utf8.count)
        for byte in prefix.utf8 {
            let lower = byte | 32
            if (97...122).contains(lower) { cleanBytes.append(lower) }
        }
        guard !cleanBytes.isEmpty else { return initialPrediction }
        let clean = String(decoding: cleanBytes, as: UTF8.self)
        let prefixLength = cleanBytes.count

        // Binary search for the first word >= clean.
        var lo = 0
        var hi = prefixEntries.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if prefixEntries[mid].word < clean {
                lo = mid + 1
            } else {
                hi = mid
            }
        }

        var counts = Array(repeating: 0.0, count: 26)
        var endWeight = 0.0
        var total = 0.0
        var index = lo
        while index < prefixEntries.count {
            let entry = prefixEntries[index]
            let utf8 = entry.word.utf8
            guard entry.word.hasPrefix(clean) else { break }
            total += entry.weight
            if utf8.count == prefixLength {
                endWeight += entry.weight
            } else {
                let nextByte = utf8[utf8.index(utf8.startIndex, offsetBy: prefixLength)]
                if (97...122).contains(nextByte) {
                    counts[Int(nextByte - 97)] += entry.weight
                }
            }
            index += 1
        }

        if total > 0 {
            return PrefixPrediction(
                letterProbabilities: counts.map { $0 / total },
                endOfWordProbability: endWeight / total
            )
        }
        // Prefix not found (likely already contains a typo): fall back to English character bigrams.
        if let last = cleanBytes.last {
            return bigramPredictions[Int(last - 97)]
        }
        return initialPrediction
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
    private let topRowY: Double
    private var centers = Array(repeating: [Point](), count: 26)

    init(keys: [(String, CGRect)]) {
        pitch = keys.first?.1.size ?? CGSize(width: 1, height: 1)
        // The two G centers delimit the thumb groups. Long tablet crossings
        // otherwise outweigh the turns that distinguish two words.
        let g = keys.filter { $0.0 == "g" }.map { $0.1.midX }
        gapStart = g.min() ?? 0
        gapEnd = g.max() ?? 0
        topRowY = keys.map { Double($0.1.midY) }.min() ?? 0
        for (letter, frame) in keys {
            guard let byte = letter.utf8.first, (97...122).contains(byte) else { continue }
            let center = normalize(CGPoint(x: frame.midX, y: frame.midY))
            centers[Int(byte - 97)].append(center)
        }
    }

    private func normalize(_ p: CGPoint) -> Point {
        let span = gapEnd - gapStart
        let compressed = max(0, span - 1.9 * pitch.width)
        let progress = min(1, max(0, (p.x - gapStart) / max(span, 1)))
        // Overshooting upward onto the number row projects onto the top letter row
        // so swiping across numbers does not distort path length or letter proximity.
        let clampedY = max(Double(p.y), topRowY)
        return Point(x: (p.x - compressed * progress) / pitch.width, y: clampedY / pitch.height)
    }

    private func nearby(_ p: Point) -> [Int] {
        centers.indices.filter { index in
            centers[index].contains { p.squaredDistance($0) < 1.25 }
        }
    }

    private static let intervals = 28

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
            guard distance > 0.09 else { continue }
            trace.append(point)
            length += distance
        }
        guard length > 0.58, trace.count > 1 else { return [] }
        var samples = [Point]()
        Self.sample(trace, length: length, into: &samples)
        // A word should pass close to its intermediate letters, even on
        // strokes that have almost identical overall shape and length.
        let misses = centers.map { locations in
            locations.map { target in
                trace.reduce(3.0) { min($0, target.squaredDistance($1)) }
            }
        }
        var best = [(word: String, score: Double)]()
        var ideal = [Point]()
        var template = [Point]()
        ideal.reserveCapacity(24)
        template.reserveCapacity(Self.intervals + 1)
        for start in starts {
            for finish in ends {
                for entry in lexicon.buckets[start * 26 + finish] {
                    // For the repeated G and V keys, compare both routes. Bound
                    // the search even for unusual words with many repetitions.
                    var variants = 1
                    var variant = 0
                    var bestScore = best.count == 3 ? best[2].score : 1.85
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
                              distance < 1.85 * length + 1.2, length < 1.65 * distance + 1.3 else { continue }
                        let anchors = origin.squaredDistance(ideal[0]) + end.squaredDistance(ideal[ideal.count - 1])
                        let mismatch = abs(distance - length) / max(distance, length)
                        var score = entry.prior + 1.5 * miss / Double(entry.keys.count) + 0.54 * anchors + 0.85 * mismatch * mismatch
                        guard score < bestScore else { continue }
                        Self.sample(ideal, length: distance, into: &template)
                        // Allow small deviations near corners from rounding off turns.
                        let step = distance / Double(Self.intervals)
                        for i in samples.indices {
                            var error = samples[i].squaredDistance(template[i])
                            if step <= 0.9 && i > 0 && i < Self.intervals {
                                error = min(error, samples[i].squaredDistance(template[i - 1]) + 0.04,
                                            samples[i].squaredDistance(template[i + 1]) + 0.04)
                            }
                            score += 1.7 * min(error, 3) / Double(samples.count)
                            if score >= bestScore { break }
                        }
                        if score < bestScore {
                            matches = true
                            bestScore = score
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
