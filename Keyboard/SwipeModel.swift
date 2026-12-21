import Accelerate
import Foundation

/// Predicts letter and blank probabilities along an English QWERTY stroke.
/// Only the weights survive a decode. See Scripts/train-swipe-model.py.
final class SwipeModel: Sendable {
    private static let steps = 48
    private static let width = 64
    private static let depth = 8
    private static let features = 32
    private static let symbols = 27
    private let parameters: [Float]

    static func load() -> SwipeModel? {
        guard let url = Bundle(for: SwipeModel.self).url(forResource: "SwipeModel", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return SwipeModel(data: data)
    }

    // Fixed shapes. Each three-frame convolution and the final pointwise
    // projection store their matrix followed by one bias per output channel.
    init?(data: Data) {
        let count = (Self.features * 3 + 1) * Self.width
            + (Self.depth - 1) * (Self.width * 3 + 1) * Self.width
            + (Self.width + 1) * Self.symbols
        guard data.count == count * 4 + 4, data.starts(with: "MKS1".utf8) else { return nil }
        var parameters = [Float](repeating: 0, count: count)
        _ = parameters.withUnsafeMutableBytes { data.dropFirst(4).copyBytes(to: $0) }
        guard parameters.allSatisfy(\.isFinite) else { return nil }
        self.parameters = parameters
    }

    private static let centers: [SIMD2<Float>] = {
        var centers = [SIMD2<Float>](repeating: .zero, count: 26)
        for (row, keys) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            for (column, letter) in keys.utf8.enumerated() {
                let x = Float(column) + Float(10 - keys.count) / 2 + 0.5
                centers[Int(letter - 97)] = SIMD2(x, Float(row) + 0.5)
            }
        }
        return centers
    }()

    // Sample uniformly by arc length. Relative sampling density preserves
    // evidence of slowing down at a turn without depending on the touch rate.
    func predict(_ points: [CGPoint], split: Bool) -> Prediction? {
        guard points.count >= 2 else { return nil }
        var length = [Double](repeating: 0, count: points.count)
        for i in 1..<points.count {
            length[i] = length[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)
        }
        guard let total = length.last, total > 0.3, total.isFinite else { return nil }
        let step = total / Double(Self.steps - 1)
        var samples = [SIMD2<Float>](repeating: .zero, count: Self.steps)
        var density = [Float](repeating: 0, count: Self.steps)
        var lastIndex = 0.0
        var j = 1
        for i in samples.indices {
            let position = Double(i) * step
            while j + 1 < points.count && length[j] < position { j += 1 }
            let t = (position - length[j - 1]) / max(1e-6, length[j] - length[j - 1])
            // Collapsing the empty split gap bunches up samples in the
            // middle. Use the neutral density seen in split training.
            if !split {
                let index = (Double(j - 1) + t) * Double(Self.steps - 1) / Double(points.count - 1)
                density[i] = Float(log(min(6, max(0.15, index - lastIndex))))
                lastIndex = index
            }
            let a = points[j - 1], b = points[j]
            samples[i] = SIMD2(Float(a.x + t * (b.x - a.x)), Float(a.y + t * (b.y - a.y)))
        }

        // The first and last rows are zero padding for the temporal filters.
        var input = [Float](repeating: 0, count: (Self.steps + 2) * Self.width)
        var meanStep: Float = 0
        for i in samples.indices {
            let p = samples[i]
            let offset = (i + 1) * Self.features
            for c in Self.centers.indices {
                let d = p - Self.centers[c]
                input[offset + c] = max(0, 1 - 0.65 * (d * d).sum())
            }
            let delta = i == 0 ? samples[1] - p : p - samples[i - 1]
            input[offset + 26] = (p.x - 5) * 0.2
            input[offset + 27] = (p.y - 1.5) * 0.66
            input[offset + 28] = delta.x * 3
            input[offset + 29] = delta.y * 3
            input[offset + 30] = density[max(1, i)]
            meanStep += (delta * delta).sum().squareRoot()
        }
        meanStep /= Float(Self.steps)
        for i in samples.indices { input[(i + 1) * Self.features + 31] = meanStep * 3 }
        let logits = project(&input)
        guard logits.allSatisfy(\.isFinite) else { return nil }
        return Prediction(logits: logits)
    }

    private func project(_ input: inout [Float]) -> [Float] {
        let steps = Self.steps, width = Self.width
        var next = [Float](repeating: 0, count: input.count)
        var windows = [Float](repeating: 0, count: steps * width * 3)
        var channels = Self.features
        return parameters.withUnsafeBufferPointer { weights in
            var w = weights.baseAddress!
            for _ in 0..<Self.depth {
                // Stack overlapping triples so one multiply evaluates all positions.
                let columns = 3 * channels
                input.withUnsafeBufferPointer { source in
                    windows.withUnsafeMutableBufferPointer { destination in
                        for i in 0..<steps {
                            (destination.baseAddress! + i * columns)
                                .update(from: source.baseAddress! + i * channels, count: columns)
                        }
                    }
                }
                next.withUnsafeMutableBufferPointer { buffer in
                    // The first input was packed with narrower rows.
                    for i in 0..<width { buffer[i] = 0 }
                    let values = buffer.baseAddress! + width
                    vDSP_mmul(windows, 1, w, 1, values, 1, vDSP_Length(steps), vDSP_Length(width), vDSP_Length(columns))
                    w += columns * width
                    for i in 0..<(steps * width) { values[i] = max(0, values[i] + w[i % width]) }
                    w += width
                }
                channels = width
                swap(&input, &next)
            }
            var scores = [Float](repeating: 0, count: steps * Self.symbols)
            input.withUnsafeBufferPointer { buffer in
                vDSP_mmul(buffer.baseAddress! + width, 1, w, 1, &scores, 1,
                          vDSP_Length(steps), vDSP_Length(Self.symbols), vDSP_Length(width))
            }
            w += width * Self.symbols
            for i in scores.indices { scores[i] += w[i % Self.symbols] }
            return scores
        }
    }

    struct Prediction {
        private let probabilities: [Double]
        private let letterCosts: [Double]

        fileprivate init(logits: [Float]) {
            var probabilities = [Double](repeating: 0, count: logits.count)
            var absent = [Double](repeating: 1, count: 26)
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
            var last = [Double](repeating: 0, count: 26)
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
                let key = keyAt(i)
                let bit = UInt32(1) << key
                if seen & bit == 0 { cost += letterCosts[Int(key)] }
                seen |= bit
            }
            return cost
        }

        // CTC forward sum for the shortlist. State j covers all alignments
        // emitting j keys. Only a nonblank ending can extend the same key.
        // Adjacent repeats already share one key, as in the lexicon.
        func cost(for word: String) -> Double {
            var keys = [Int]()
            for raw in word.utf8 {
                let byte = raw | 32
                if (97...122).contains(byte), keys.last != Int(byte - 96) { keys.append(Int(byte - 96)) }
            }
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
            return -log(max(1e-100, state.last!))
        }
    }
}
