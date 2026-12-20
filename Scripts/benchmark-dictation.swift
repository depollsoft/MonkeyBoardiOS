import Foundation

/// Run against the same examples and OS on both revisions. See README.md.
@main
struct DictationBenchmark {
    private struct Score {
        var exact = 0
        var total = 0

        mutating func record(_ match: Bool) {
            total += 1
            if match { exact += 1 }
        }
    }

    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count >= 2 else {
            print("Usage: benchmark-dictation examples.tsv [--model] [--verbose]")
            exit(2)
        }
        let model = arguments.contains("--model")
        if model && !DictationCleaner.shared.supportsLocalLLM {
            print("Apple's on-device model is unavailable. Run without --model to score the local rules.")
            exit(2)
        }

        let samples = try String(contentsOfFile: arguments[1], encoding: .utf8)
        var scores = [String: Score]()
        var inputs = Set<String>()
        var accepted = 0
        for (index, line) in samples.split(whereSeparator: \.isNewline).enumerated() where !line.hasPrefix("#") {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, !fields[0].isEmpty, !fields[1].isEmpty else {
                print("Malformed example on line \(index + 1)")
                exit(2)
            }
            let group = String(fields[0])
            let input = fields[1].replacingOccurrences(of: "\\n", with: "\n")
            let target = fields[2].replacingOccurrences(of: "\\n", with: "\n")
            guard inputs.insert(input).inserted, (group == "keep") == (input == target) else {
                print("Duplicate or misclassified example on line \(index + 1)")
                exit(2)
            }
            let output: String
            if model {
                let result = await DictationCleaner.shared.clean(input, mode: .smart)
                output = result.text
                if result.usedLocalLLM { accepted += 1 }
            } else {
                output = RuleBasedDictationCleaner.cleanSmart(input)
            }

            let match = output == target
            scores[group, default: Score()].record(match)
            if group != "keep" { scores["all edits", default: Score()].record(match) }
            scores["overall", default: Score()].record(match)
            if arguments.contains("--verbose") && !match {
                print("\(index + 1) \(group) \(input.debugDescription) → \(output.debugDescription) expected \(target.debugDescription)")
            }
        }
        if model { print("Accepted model outputs: \(accepted)/\(inputs.count)") }
        for group in scores.keys.sorted() {
            let score = scores[group]!
            print("\(group): \(score.exact)/\(score.total) exact, \(score.total - score.exact) errors")
        }
    }
}
