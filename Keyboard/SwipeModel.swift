import Accelerate
import Foundation

/// Predicts letter and blank probabilities along a swipe stroke for any supported keyboard layout.
/// MKS2 packs a plain stack of convolutions for any layout. MKS3 (English) adds residual, dilated
/// layers that see the whole stroke, stored in half precision. MKS1 is the original QWERTY format.
/// Only the weights survive a decode. See Scripts/train-swipe-model.py and Scripts/train-language-models.py.
final class SwipeModel: Sendable {
    private static let steps = 48
    /// Frames between the three inputs of each layer. MKS3 layers after the first add to their input.
    private let dilations: [Int]
    private let residual: Bool
    private let width: Int
    private let padding: Int
    let keyCount: Int
    let columns: Int
    private let features: Int
    private let symbols: Int
    private let centers: [SIMD2<Float>]
    private let parameters: [Float]

    static func load(for language: KeyboardLanguage = .english) -> SwipeModel? {
        guard let url = KeyboardLanguage.resourceURL(
                forResource: language.swipeModelResource,
                withExtension: "bin",
                in: Bundle(for: SwipeModel.self)
              ),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SwipeModel(data: data)
    }

    private static let legacyQWERTYCenters: [SIMD2<Float>] = {
        var centers = [SIMD2<Float>](repeating: .zero, count: 26)
        for (row, keys) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (column, letter) in keys.utf8.enumerated() {
                let x = Float(column) + Float(10 - keys.count) / 2 + 0.5
                centers[Int(letter - 97)] = SIMD2(x, Float(row) + 0.5)
            }
        }
        return centers
    }()

    // Fixed shapes per header. Each three-frame convolution and the final pointwise
    // projection store their matrix followed by one bias per output channel.
    init?(data: Data) {
        guard data.count >= 12 else { return nil }
        func readUInt16(_ offset: Int) -> Int {
            let start = data.startIndex + offset
            return Int(data[start]) | (Int(data[start + 1]) << 8)
        }

        let depth: Int
        let parameterStart: Int
        if data.starts(with: "MKS1".utf8) {
            width = 64
            depth = 8
            keyCount = 26
            columns = 10
            centers = Self.legacyQWERTYCenters
            parameterStart = 4
            dilations = Array(repeating: 1, count: depth)
            residual = false
        } else if data.starts(with: "MKS2".utf8) {
            width = readUInt16(4)
            depth = readUInt16(6)
            keyCount = readUInt16(8)
            columns = readUInt16(10)
            guard (16...128).contains(width), (1...12).contains(depth),
                  (20...32).contains(keyCount), (10...12).contains(columns) else { return nil }
            parameterStart = 12 + keyCount * 2 * MemoryLayout<Float>.size
            guard data.count >= parameterStart else { return nil }
            var raw = [Float](repeating: 0, count: keyCount * 2)
            _ = raw.withUnsafeMutableBytes { data.dropFirst(12).prefix($0.count).copyBytes(to: $0) }
            guard raw.allSatisfy(\.isFinite) else { return nil }
            centers = (0..<keyCount).map { SIMD2(raw[2 * $0], raw[2 * $0 + 1]) }
            dilations = Array(repeating: 1, count: depth)
            residual = false
        } else if data.starts(with: "MKS3".utf8) {
            width = readUInt16(4)
            depth = readUInt16(6)
            keyCount = readUInt16(8)
            columns = readUInt16(10)
            parameterStart = 14 + 2 * depth
            guard (16...256).contains(width), (1...16).contains(depth), keyCount == 26, columns == 10,
                  data.count >= parameterStart, readUInt16(12) == Self.steps else { return nil }
            let offsets = (0..<depth).map { readUInt16(14 + 2 * $0) }
            guard offsets.allSatisfy({ (1..<Self.steps).contains($0) }) else { return nil }
            centers = Self.legacyQWERTYCenters
            dilations = offsets
            residual = true
        } else {
            return nil
        }

        padding = dilations.max()!
        features = keyCount + 6
        symbols = keyCount + 1
        let count = (features * 3 + 1) * width
            + (depth - 1) * (width * 3 + 1) * width
            + (width + 1) * symbols
        guard data.count == parameterStart + (residual ? 2 : 4) * count else { return nil }
        var values = [Float](repeating: 0, count: count)
        let payload = data.dropFirst(parameterStart)
        if residual {
            // Widen once during warm-up. Keep the same Float Accelerate path for every layout.
            var halves = [UInt16](repeating: 0, count: count)
            _ = halves.withUnsafeMutableBytes { payload.copyBytes(to: $0) }
            let status = halves.withUnsafeMutableBytes { source in
                values.withUnsafeMutableBytes { destination in
                    var from = vImage_Buffer(data: source.baseAddress, height: 1,
                                             width: vImagePixelCount(count), rowBytes: source.count)
                    var to = vImage_Buffer(data: destination.baseAddress, height: 1,
                                           width: vImagePixelCount(count), rowBytes: destination.count)
                    return vImageConvert_Planar16FtoPlanarF(&from, &to, 0)
                }
            }
            guard status == kvImageNoError else { return nil }
        } else {
            _ = values.withUnsafeMutableBytes { payload.copyBytes(to: $0) }
        }
        guard values.allSatisfy(\.isFinite) else { return nil }
        parameters = values
    }

    // Sample uniformly by arc length. Relative sampling density preserves
    // evidence of slowing down at a turn without depending on the touch rate.
    func predict(_ points: [CGPoint], split: Bool) -> Prediction? {
        guard points.count >= 2 else { return nil }
        var length = [Double](repeating: 0, count: points.count)
        for i in 1..<points.count {
            length[i] = length[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        guard let total = length.last, total > 0.3, total.isFinite else { return nil }
        let steps = Self.steps
        let step = total / Double(steps - 1)
        var samples = [SIMD2<Float>](repeating: .zero, count: steps)
        var density = [Float](repeating: 0, count: steps)
        var lastIndex = 0.0
        var j = 1
        for i in samples.indices {
            let position = Double(i) * step
            while j + 1 < points.count && length[j] < position { j += 1 }
            let t = (position - length[j - 1]) / max(1e-6, length[j] - length[j - 1])
            // Collapsing the empty split gap bunches up samples in the
            // middle. Use the neutral density seen in split training.
            if !split {
                let index = (Double(j - 1) + t) * Double(steps - 1) / Double(points.count - 1)
                density[i] = Float(log(min(6, max(0.15, index - lastIndex))))
                lastIndex = index
            }
            let a = points[j - 1], b = points[j]
            samples[i] = SIMD2(Float(a.x + t * (b.x - a.x)), Float(a.y + t * (b.y - a.y)))
        }

        // Extra rows on both ends are zero padding for the temporal filters.
        let halfCols = Float(columns) * 0.5
        let invHalfCols = 1.0 / halfCols
        var input = [Float](repeating: 0, count: (steps + 2 * padding) * max(width, features))
        var meanStep: Float = 0
        for i in samples.indices {
            let p = samples[i]
            let offset = (i + padding) * features
            for c in centers.indices {
                let d = p - centers[c]
                input[offset + c] = max(0, 1 - 0.65 * (d * d).sum())
            }
            let delta = i == 0 ? samples[1] - p : p - samples[i - 1]
            input[offset + keyCount] = (p.x - halfCols) * invHalfCols
            input[offset + keyCount + 1] = (p.y - 1.5) * 0.66
            input[offset + keyCount + 2] = delta.x * 3
            input[offset + keyCount + 3] = delta.y * 3
            input[offset + keyCount + 4] = density[max(1, i)]
            meanStep += (delta * delta).sum().squareRoot()
        }
        meanStep /= Float(steps)
        for i in samples.indices { input[(i + padding) * features + keyCount + 5] = meanStep * 3 }
        let logits = project(&input)
        guard logits.allSatisfy(\.isFinite) else { return nil }
        return Prediction(logits: logits, keyCount: keyCount)
    }

    private func project(_ input: inout [Float]) -> [Float] {
        let steps = Self.steps
        var next = [Float](repeating: 0, count: input.count)
        var windows = [Float](repeating: 0, count: steps * max(width, features) * 3)
        var channels = features
        return parameters.withUnsafeBufferPointer { weights in
            var w = weights.baseAddress!
            for (layer, dilation) in dilations.enumerated() {
                // Lay the three input frames side by side so one multiply evaluates all positions.
                let columns = 3 * channels
                input.withUnsafeBufferPointer { source in
                    windows.withUnsafeMutableBufferPointer { destination in
                        for i in 0..<steps {
                            let row = destination.baseAddress! + i * columns
                            let middle = source.baseAddress! + (i + padding) * channels
                            if dilation == 1 {
                                row.update(from: middle - channels, count: columns)
                            } else {
                                row.update(from: middle - dilation * channels, count: channels)
                                (row + channels).update(from: middle, count: channels)
                                (row + 2 * channels).update(from: middle + dilation * channels, count: channels)
                            }
                        }
                    }
                }
                next.withUnsafeMutableBufferPointer { buffer in
                    // When the original feature buffer becomes the destination, its row stride
                    // changes. Re-zero both margins so no input features bleed into padding.
                    if layer == 1 {
                        for i in 0..<(padding * width) { buffer[i] = 0 }
                        for i in ((padding + steps) * width)..<((2 * padding + steps) * width) { buffer[i] = 0 }
                    }
                    let values = buffer.baseAddress! + padding * width
                    vDSP_mmul(windows, 1, w, 1, values, 1, vDSP_Length(steps), vDSP_Length(width), vDSP_Length(columns))
                    w += columns * width
                    for i in 0..<steps {
                        let row = values + i * width
                        for j in 0..<width { row[j] = max(0, row[j] + w[j]) }
                    }
                    w += width
                    if residual && layer > 0 {
                        input.withUnsafeBufferPointer { source in
                            vDSP_vadd(values, 1, source.baseAddress! + padding * width, 1, values, 1,
                                      vDSP_Length(steps * width))
                        }
                    }
                }
                channels = width
                swap(&input, &next)
            }
            var scores = [Float](repeating: 0, count: steps * symbols)
            input.withUnsafeBufferPointer { buffer in
                vDSP_mmul(buffer.baseAddress! + padding * width, 1, w, 1, &scores, 1,
                          vDSP_Length(steps), vDSP_Length(symbols), vDSP_Length(width))
            }
            w += width * symbols
            for i in scores.indices { scores[i] += w[i % symbols] }
            return scores
        }
    }

    struct Prediction {
        private let probabilities: [Double]
        private let letterCosts: [Double]
        private let keyCount: Int
        private var symbols: Int { keyCount + 1 }

        fileprivate init(logits: [Float], keyCount: Int) {
            self.keyCount = keyCount
            let symbols = keyCount + 1
            var probabilities = [Double](repeating: 0, count: logits.count)
            var absent = [Double](repeating: 1, count: keyCount)
            for frame in stride(from: 0, to: logits.count, by: symbols) {
                let range = frame..<(frame + symbols)
                let peak = logits[range].max()!
                var sum = 0.0
                for i in range {
                    probabilities[i] = exp(Double(logits[i] - peak))
                    sum += probabilities[i]
                }
                for i in range { probabilities[i] /= sum }
                for c in absent.indices { absent[c] *= 1 - probabilities[frame + c + 1] }
            }
            self.probabilities = probabilities
            // Log odds of absence vs presence. The cost of omitting every
            // letter is the same for every word, so it can be dropped.
            letterCosts = absent.map { log(max($0, 1e-8) / max(1 - $0, 1e-8)) }
        }

        // Sum the probability of ending on each letter followed only
        // by blanks. This can recover a key passed just before lift-off.
        var likelyEnd: Int? {
            var last = [Double](repeating: 0, count: keyCount)
            var suffix = 1.0
            for frame in stride(from: probabilities.count - symbols, through: 0, by: -symbols) {
                for key in last.indices { last[key] += probabilities[frame + key + 1] * suffix }
                suffix *= probabilities[frame]
                if suffix < 0.005 { break }
            }
            guard let best = last.indices.max(by: { last[$0] < last[$1] }),
                  last[best] > 0.2 else { return nil }
            return best
        }

        // Cheap first pass over the lexicon. Count each distinct key once.
        func roughCost(count: Int, keyAt: (Int) -> UInt8) -> Double {
            var seen: UInt32 = 0
            var cost = 0.0
            for i in 0..<count {
                let key = Int(keyAt(i))
                guard key < keyCount else { continue }
                let bit = UInt32(1) << key
                if seen & bit == 0 { cost += letterCosts[key] }
                seen |= bit
            }
            return cost
        }

        // CTC forward sum for the shortlist. State j covers all alignments
        // emitting j keys. Only a nonblank ending can extend the same key.
        // Adjacent repeats already share one key, as in the lexicon.
        func cost(for word: String, alphabet: KeyboardAlphabet = KeyboardLanguage.english.alphabet,
                  lastKeyOverride: UInt8? = nil, keyBonus: Double = 0) -> Double {
            let rawKeys = alphabet.swipeKeys(for: word)
            var keys = [Int]()
            keys.reserveCapacity(rawKeys.count)
            for (idx, k) in rawKeys.enumerated() {
                let effective = (idx == rawKeys.count - 1 ? (lastKeyOverride ?? k) : k)
                guard Int(effective) < keyCount else { continue }
                keys.append(Int(effective) + 1)
            }
            guard !keys.isEmpty else { return 0 }
            var state = [Double](repeating: 0, count: keys.count + 1)
            var emitting = state
            state[0] = 1
            for frame in stride(from: 0, to: probabilities.count, by: symbols) {
                let blank = probabilities[frame]
                for j in keys.indices.reversed() {
                    emitting[j + 1] = (state[j] + emitting[j + 1]) * probabilities[frame + keys[j]]
                    state[j + 1] = state[j + 1] * blank + emitting[j + 1]
                }
                state[0] *= blank
            }
            // A repeated letter shares a key, so count emitted keys, not characters.
            return -log(max(1e-100, state.last!)) - keyBonus * Double(keys.count)
        }
    }
}
