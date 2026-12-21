import Foundation

/// Run against the same examples and OS on both revisions. See README.md.
@main
struct DictationBenchmark {
    private struct Sample {
        let group: String
        let input: String
        let target: String
    }

    private struct Score {
        var exact = 0
        var total = 0
        var wordErrors = 0
        var targetWords = 0

        mutating func record(output: String, target: String) {
            total += 1
            if output == target { exact += 1 }
            let reference = words(target)
            targetWords += reference.count
            wordErrors += distance(words(output), reference)
        }

        // Keep apostrophes, fold case, and ignore other punctuation for this
        // secondary metric. Exact matches above include formatting and case.
        private func words(_ text: String) -> [Substring] {
            text.lowercased().replacingOccurrences(of: "’", with: "'")
                .split { !$0.isLetter && !$0.isNumber && $0 != "'" && $0 != "_" }
        }

        private func distance(_ actual: [Substring], _ expected: [Substring]) -> Int {
            var previous = Array(0...expected.count)
            for word in actual {
                var row = [previous[0] + 1]
                for (i, wanted) in expected.enumerated() {
                    row.append(min(row[i] + 1, previous[i + 1] + 1, previous[i] + (word == wanted ? 0 : 1)))
                }
                previous = row
            }
            return previous[expected.count]
        }
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            print("Usage: benchmark-dictation examples.tsv [--speech] [--model] [--verbose]")
            exit(2)
        }
        let model = arguments.contains("--model")
        let speech = arguments.contains("--speech")
        if model && !DictationCleaner.shared.supportsLocalLLM {
            print("Apple's on-device model is unavailable. Run without --model to score the local rules.")
            exit(2)
        }
        let samples = try String(contentsOfFile: arguments[1], encoding: .utf8)
        var scores = [String: Score]()
        var ids = Set<String>()
        var accepted = 0
        for (index, line) in samples.split(whereSeparator: \.isNewline).enumerated() where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
                .map { $0.replacingOccurrences(of: "\\n", with: "\n") }
            guard fields.count == (speech ? 5 : 3), !fields[0].isEmpty, !fields[1].isEmpty,
                  ids.insert(fields[1]).inserted,
                  speech ? ["cleanup", "control"].contains(fields[0]) : ((fields[0] == "keep") == (fields[1] == fields[2])) else {
                print("Malformed, duplicate or misclassified example on line \(index + 1)")
                exit(2)
            }
            let examples = speech ? [
                Sample(group: "Samantha", input: fields[3], target: fields[2]),
                Sample(group: "Daniel", input: fields[4], target: fields[2])
            ] : [Sample(group: fields[0], input: fields[1], target: fields[2])]

            for sample in examples {
                let output: String
                if model {
                    let result = await DictationCleaner.shared.clean(sample.input, mode: .smart)
                    output = result.text
                    if result.usedLocalLLM { accepted += 1 }
                } else {
                    output = RuleBasedDictationCleaner.cleanSmart(sample.input)
                }
                var groups = [sample.group, "overall"]
                if speech { groups.append(fields[0]) }
                else if sample.group != "keep" { groups.append("all edits") }
                for group in groups {
                    scores[group, default: Score()].record(output: output, target: sample.target)
                }
                if arguments.contains("--verbose") && output != sample.target {
                    print("\(index + 1) \(sample.group) \(sample.input.debugDescription) → \(output.debugDescription) expected \(sample.target.debugDescription)")
                }
            }
        }
        guard let overall = scores["overall"] else {
            print("No examples")
            exit(2)
        }
        if model { print("Accepted model outputs: \(accepted)/\(overall.total)") }
        for group in scores.keys.sorted() {
            let score = scores[group]!
            print("\(group): \(score.exact)/\(score.total) exact, \(score.total - score.exact) errors, \(score.wordErrors)/\(score.targetWords) word edits")
        }
    }
}
