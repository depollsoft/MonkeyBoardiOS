import Foundation

/// A short, explicit calculation just before the cursor. Never evaluate host text as code.
/// Offer exact decimal results only, so accepting a suggestion can't insert a rounded value.
struct MathCompletion {
    private var input: Substring
    private var usedOperator = false

    static func result(before text: String, decimalSeparator: String = Locale.current.decimalSeparator ?? ".") -> String? {
        guard text.last == "=" else { return nil }
        let window = text.dropLast().suffix(65)
        let separator = decimalSeparator == "," ? "," : "."
        let allowed = "0123456789+-−*/×÷() " + separator
        let boundary = window.lastIndex { !allowed.contains($0) }
        let expression = boundary.map { window[window.index(after: $0)...] } ?? window
        // Don't interpret the tail of a long expression, identifier or grouped number.
        guard expression.count <= 64 else { return nil }
        if let boundary {
            let previous = window[boundary]
            guard previous.isNewline || (expression.first == " " && (previous.isLetter || ":?!".contains(previous))) else {
                return nil
            }
        }
        let normalized = expression.replacingOccurrences(of: separator, with: ".")
        var parser = MathCompletion(input: normalized[...])
        guard let value = parser.sum(), parser.usedOperator, parser.input.isEmpty else { return nil }
        let answer = NSDecimalNumber(decimal: value).stringValue
        guard answer.count <= 16 else { return nil }
        return answer.replacingOccurrences(of: ".", with: separator)
    }

    private mutating func take(_ tokens: String) -> Character? {
        while input.first == " " { input.removeFirst() }
        guard let first = input.first, tokens.contains(first) else { return nil }
        return input.removeFirst()
    }

    private mutating func sum() -> Decimal? {
        guard var value = product() else { return nil }
        while let op = take("+-−") {
            guard let operand = product() else { return nil }
            usedOperator = true
            value = op == "+" ? value + operand : value - operand
            guard Self.inRange(value) else { return nil }
        }
        return value
    }

    private mutating func product() -> Decimal? {
        guard var value = factor() else { return nil }
        while let op = take("*/×÷") {
            guard let operand = factor() else { return nil }
            usedOperator = true
            if op == "/" || op == "÷" {
                guard operand != 0 else { return nil }
                value /= operand
            } else {
                value *= operand
            }
            guard Self.inRange(value) else { return nil }
        }
        return value
    }

    private mutating func factor() -> Decimal? {
        let negative = take("-−") != nil
        let value: Decimal
        if take("(") != nil {
            guard let nested = sum(), take(")") != nil else { return nil }
            value = nested
        } else {
            let number = input.prefix { $0.isNumber || $0 == "." }
            guard number.count <= 16, number.last != ".", number.filter({ $0 == "." }).count <= 1,
                  let parsed = Decimal(string: String(number), locale: Locale(identifier: "en_US_POSIX")) else { return nil }
            input = input.dropFirst(number.count)
            value = parsed
        }
        return negative ? -value : value
    }

    // Bound intermediate precision, including divisions with repeating decimal expansions.
    private static func inRange(_ value: Decimal) -> Bool {
        !value.isNaN && NSDecimalNumber(decimal: value).stringValue.count <= 18
    }
}
