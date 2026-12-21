import Accelerate
import Foundation

private final class EnglishPredictorResource: NSObject {}

/// A small, fixed-window English word model. Input rows and output weights
/// stay in signed bytes. Neither past requests nor their predictions are cached.
final class EnglishPredictor: Sendable {
    static let shared: EnglishPredictor? = {
        guard let url = Bundle(for: EnglishPredictorResource.self)
                .url(forResource: "EnglishPredictor", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return EnglishPredictor(data: data)
    }()

    private let words: [String]
    private let index: [String: Int]
    private let aliases: [String: Int]
    private let byInitial: [[Int]]
    private let prior: [Float]
    private let historySize: Int
    private let embeddings: ByteMatrix
    private let first: Dense
    private let second: Dense
    private let output: ByteMatrix
    private let bias: [Float]

    // IDs 0...3 encode a sentence boundary, unknown word, number and
    // clause break respectively. Never offer these as words.
    private static let special = ["<bos>", "<unk>", "<num>", "<comma>"]

    init?(data: Data) {
        var reader = Reader(data: data)
        guard reader.string(4) == "MKWP", reader.integer() == 1,
              let history = reader.integer(), (1...8).contains(history),
              let embedding = reader.integer(), (1...128).contains(embedding),
              let hidden = reader.integer(), (1...512).contains(hidden),
              let features = reader.integer(), (1...256).contains(features),
              let count = reader.integer(), count > Self.special.count else { return nil }

        var words = [String]()
        var index = [String: Int]()
        words.reserveCapacity(count)
        index.reserveCapacity(count)
        for id in 0..<count {
            guard let size = reader.byte(), (1...32).contains(size),
                  let word = reader.string(size), index[word] == nil else { return nil }
            if id < Self.special.count {
                guard Self.special[id] == word else { return nil }
            } else {
                guard word.utf8.allSatisfy({ (97...122).contains($0) || $0 == 39 }) else { return nil }
            }
            index[word] = id
            words.append(word)
        }
        guard let prior = reader.floats(count),
              let embeddings = reader.matrix(count, embedding),
              let first = reader.dense(hidden, history * embedding),
              let second = reader.dense(features, hidden),
              let output = reader.matrix(count, features),
              let bias = reader.floats(count), reader.offset == data.count else { return nil }
        self.historySize = history
        self.words = words
        self.index = index
        self.prior = prior
        self.embeddings = embeddings
        self.first = first
        self.second = second
        self.output = output
        self.bias = bias

        var aliases = [String: Int]()
        var buckets = Array(repeating: [Int](), count: 26)
        for (id, word) in words.enumerated() where id >= Self.special.count {
            if let first = word.utf8.first, (97...122).contains(first) {
                buckets[Int(first - 97)].append(id)
            }
            if word.contains("'") {
                let bare = word.replacingOccurrences(of: "'", with: "")
                if (index[bare] == nil || bare == "wont"), aliases[bare] == nil {
                    aliases[bare] = id
                }
            }
        }
        self.aliases = aliases
        self.byInitial = buckets
    }

    /// Extract only the last few tokens in the current sentence. Never form
    /// fragments from an identifier, address or non-English word.
    static func history(in before: String) -> [String] {
        var result = [String]()
        var token = ""
        func finish() {
            guard !token.isEmpty else { return }
            let word = String(token.reversed()).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            token.removeAll(keepingCapacity: true)
            if !word.isEmpty {
                if word.allSatisfy(\.isNumber) { result.append("<num>") }
                else if word.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "'") }) {
                    result.append(word.lowercased())
                } else { result.append("<unk>") }
            }
        }
        for ch in before.suffix(160).reversed() {
            // Treat periods inside addresses as part of an unknown token.
            if ch.isNewline || "!?…".contains(ch) || (ch == "." && token.isEmpty) { break }
            if ch.isWhitespace || "[](){}“”\"".contains(ch) {
                finish()
            } else if ",:;—–".contains(ch) {
                finish()
                if result.last != "<comma>" { result.append("<comma>") }
            } else {
                token.append(ch == "’" ? "'" : ch)
            }
            if result.count >= 8 { break }
        }
        finish()
        return result.prefix(8).reversed()
    }

    func recognizes(_ token: String) -> Bool { index[token] != nil || aliases[token] != nil }

    var unconditioned: Prediction { Prediction(model: self, scores: prior, contracted: nil) }

    // The short phrase model can only see "will be" in "I will be".
    // When the subject is explicit, also consult its "I'll be" evidence.
    // This changes the lookup only, never the text around the cursor.
    private static func contractedPair(_ history: [String]) -> (String, String)? {
        guard history.count >= 3 else { return nil }
        let start = history.count - 3
        let subject = history[start]
        let suffix: String
        switch (subject, history[start + 1]) {
        case ("i", "am"):
            suffix = "'m"
        case ("you", "are"), ("we", "are"), ("they", "are"):
            suffix = "'re"
        case ("i", "have"), ("you", "have"), ("we", "have"), ("they", "have"):
            suffix = "'ve"
        case ("i", "will"), ("you", "will"), ("we", "will"), ("they", "will"),
             ("she", "will"), ("he", "will"), ("it", "will"):
            suffix = "'ll"
        default:
            return nil
        }
        return (subject + suffix, history[start + 2])
    }

    struct Prediction {
        fileprivate let model: EnglishPredictor
        fileprivate let scores: [Float]
        fileprivate let contracted: (String, String)?

        func probabilities(for lower: String) -> (context: Double, prior: Double)? {
            guard let i = model.index[lower] else { return nil }
            return (Double(scores[i]), Double(model.prior[i]))
        }

        // Log scores let the caller compare a spelling, an incomplete word
        // and a neighboring key using the same units. A word outside the
        // learned vocabulary falls back to the bundled frequency list.
        func languageScore(_ lower: String, rank: Int?, fit: Double) -> Double {
            let position = rank ?? (lower == "i" || lower == "a" ? 1 : 45_000)
            let frequency = -log(Double(position + 6) * 10)
            let evidence = probabilities(for: lower)
            let prior = evidence?.prior ?? (frequency - 1.2)
            let contextual = evidence?.context ?? prior
            return 0.60 * contextual + 0.10 * prior + 0.20 * frequency + 0.20 * fit
        }

        // While the prefix is short, either model can have decisive
        // evidence. Mix their probabilities before taking a logarithm.
        func continuationScore(_ lower: String, rank: Int?, fit: Double,
                               contextModel: ContextLanguageModel) -> Double {
            var phraseLogProbability = fit + contextModel.logMin
            if let contracted,
               let alternative = contextModel.trigramLogProbability(contracted.0, contracted.1, lower) {
                phraseLogProbability = max(phraseLogProbability, alternative)
            }
            let position = rank ?? (lower == "i" || lower == "a" ? 1 : 45_000)
            let frequency = -log(Double(position + 6) * 10)
            let neural = probabilities(for: lower)?.context ?? (frequency - 1.2)
            return log(0.65 * exp(neural) + 0.35 * exp(phraseLogProbability)) + 0.04 * frequency
        }

        func mostLikely(prefix: String = "", limit: Int) -> [String] {
            guard limit > 0 else { return [] }
            var best = [Int]()
            var cutoff = -Float.infinity
            func consider(_ id: Int) {
                guard scores[id] > cutoff else { return }
                let word = model.words[id]
                guard (prefix.isEmpty || (word != prefix && word.hasPrefix(prefix))),
                      !SwipeLexicon.isExcludedCompletion(word) else { return }
                let at = best.firstIndex(where: { scores[$0] < scores[id] }) ?? best.count
                best.insert(id, at: at)
                if best.count > limit { best.removeLast() }
                if best.count == limit { cutoff = scores[best[limit - 1]] }
            }
            if prefix.isEmpty {
                for id in EnglishPredictor.special.count..<scores.count { consider(id) }
            } else if let first = prefix.utf8.first, (97...122).contains(first) {
                for id in model.byInitial[Int(first - 97)] { consider(id) }
            }
            return best.map { model.words[$0] }
        }
    }

    func predict(history: [String]) -> Prediction {
        var x = [Float](repeating: 0, count: historySize * embeddings.columns)
        let prefix = history.suffix(historySize)
        for i in 0..<historySize {
            let pos = i - historySize + prefix.count
            let id: Int
            if pos < 0 {
                id = 0
            } else {
                let token = prefix[prefix.startIndex + pos]
                id = aliases[token] ?? index[token] ?? 1
            }
            let offset = id * embeddings.columns
            for j in 0..<embeddings.columns {
                x[i * embeddings.columns + j] = Float(embeddings.values[offset + j]) * embeddings.scales[id]
            }
        }
        var h = first.apply(x)
        for i in h.indices { h[i] = max(h[i], 0) }
        var z = second.apply(h)
        for i in z.indices { z[i] = tanh(z[i]) }
        var scores = output.apply(z, bias: bias)
        // Subtract log(sum(exp(logit))) for comparable probabilities.
        let peak = vDSP.maximum(scores)
        var normalized = vDSP.add(-peak, scores)
        var n = Int32(normalized.count)
        var exponentials = [Float](repeating: 0, count: normalized.count)
        vvexpf(&exponentials, &normalized, &n)
        let partition = peak + log(vDSP.sum(exponentials))
        for i in scores.indices { scores[i] -= partition }
        return Prediction(model: self, scores: scores, contracted: Self.contractedPair(history))
    }

    private struct Dense {
        let weights: [Float]
        let bias: [Float]
        func apply(_ x: [Float]) -> [Float] {
            var y = [Float](repeating: 0, count: bias.count)
            vDSP_mmul(weights, 1, x, 1, &y, 1, vDSP_Length(bias.count), 1, vDSP_Length(x.count))
            for i in y.indices { y[i] += bias[i] }
            return y
        }
    }

    private struct ByteMatrix {
        let columns: Int
        let values: [Int8]
        let scales: [Float]

        // Decode a small tile at a time instead of allocating a second
        // full-size floating-point word matrix inside the extension.
        func apply(_ x: [Float], bias: [Float]) -> [Float] {
            var y = [Float](repeating: 0, count: scales.count)
            let rows = 256
            var tile = [Float](repeating: 0, count: rows * columns)
            values.withUnsafeBufferPointer { source in
                y.withUnsafeMutableBufferPointer { destination in
                    for row in stride(from: 0, to: scales.count, by: rows) {
                        let count = min(rows, scales.count - row)
                        vDSP_vflt8(source.baseAddress! + row * columns, 1, &tile, 1, vDSP_Length(count * columns))
                        vDSP_mmul(tile, 1, x, 1, destination.baseAddress! + row, 1,
                                  vDSP_Length(count), 1, vDSP_Length(columns))
                    }
                }
            }
            for i in y.indices { y[i] = y[i] * scales[i] + bias[i] }
            return y
        }
    }

    // The bundled format is little-endian and tightly packed. Copy floats
    // to aligned storage and check dimensions before allocating each array.
    private struct Reader {
        let data: Data
        var offset = 0

        mutating func byte() -> Int? {
            guard offset < data.count else { return nil }
            defer { offset += 1 }
            return Int(data[data.startIndex + offset])
        }

        mutating func integer() -> Int? {
            guard let lo = byte(), let hi = byte() else { return nil }
            return lo | hi << 8
        }

        mutating func string(_ count: Int) -> String? {
            guard count <= data.count - offset else { return nil }
            let start = data.startIndex + offset
            offset += count
            return String(bytes: data[start..<(start + count)], encoding: .utf8)
        }

        mutating func floats(_ count: Int) -> [Float]? {
            let bytes = count * MemoryLayout<Float>.size
            guard bytes <= data.count - offset else { return nil }
            var values = [Float](repeating: 0, count: count)
            let start = data.startIndex + offset
            _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: start..<(start + bytes)) }
            offset += bytes
            guard values.allSatisfy(\.isFinite) else { return nil }
            return values
        }

        mutating func dense(_ rows: Int, _ columns: Int) -> Dense? {
            guard let weights = floats(rows * columns), let bias = floats(rows) else { return nil }
            return Dense(weights: weights, bias: bias)
        }

        mutating func matrix(_ rows: Int, _ columns: Int) -> ByteMatrix? {
            let count = rows * columns
            guard let scales = floats(rows), scales.allSatisfy({ $0 > 0 }),
                  count <= data.count - offset else { return nil }
            var values = [Int8](repeating: 0, count: count)
            let start = data.startIndex + offset
            _ = values.withUnsafeMutableBytes { data.copyBytes(to: $0, from: start..<(start + count)) }
            offset += count
            return ByteMatrix(columns: columns, values: values, scales: scales)
        }
    }
}
