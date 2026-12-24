import UIKit

struct TypingState {
    enum Shift { case off, once, locked }
    enum Edit: Equatable {
        case insert(String)
        case delete
        case replaceSpaceWithPeriod
    }

    private static let literalContentTypes: Set<UITextContentType> = [
        .username, .password, .newPassword, .oneTimeCode,
        .emailAddress, .URL, .telephoneNumber, .postalCode,
        .creditCardNumber, .creditCardSecurityCode, .creditCardType,
        .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear,
        .creditCardName, .creditCardGivenName, .creditCardMiddleName, .creditCardFamilyName,
        .shipmentTrackingNumber, .flightNumber,
        .birthdate, .birthdateDay, .birthdateMonth, .birthdateYear,
        .cellularEID, .cellularIMEI
    ]

    static func allowsClipboardHistory(contentType: UITextContentType?, isSecure: Bool) -> Bool {
        guard !isSecure else { return false }
        switch contentType {
        case .username, .password, .newPassword, .oneTimeCode, .creditCardNumber, .creditCardSecurityCode,
             .creditCardExpiration, .creditCardExpirationMonth, .creditCardExpirationYear, .cellularEID, .cellularIMEI:
            return false
        default: return true
        }
    }

    static func allowsCorrection(
        autocorrectionType: UITextAutocorrectionType? = nil,
        keyboardType: UIKeyboardType? = nil,
        contentType: UITextContentType? = nil,
        isSecureTextEntry: Bool = false
    ) -> Bool {
        guard !isSecureTextEntry, autocorrectionType != .no else { return false }
        if let contentType, literalContentTypes.contains(contentType) { return false }
        switch keyboardType ?? .default {
        case .default, .twitter, .webSearch: return true
        default: return false
        }
    }

    private(set) var layer = Layer.letters
    private(set) var field = FieldLayout.standard
    var language: KeyboardLanguage = .english
    private(set) var shift = Shift.off
    private var lastShift: TimeInterval?
    private var lastSpace: TimeInterval?
    private var manualShift = false

    init(language: KeyboardLanguage = .english) {
        self.language = language
    }

    /// Starts a field on the layer it asks for.
    mutating func enterField(_ field: FieldLayout) {
        self.field = field
        layer = field.initialLayer
    }

    mutating func updateCapitalization(before: String?, style: UITextAutocapitalizationType) {
        guard language.hasCase else {
            if shift != .locked && !manualShift { shift = .off }
            return
        }
        guard shift != .locked, !manualShift else { return }
        switch style {
        case .allCharacters:
            shift = .once
        case .words:
            shift = before?.last?.isWhitespace != false ? .once : .off
        case .sentences:
            let line = (before ?? "").reversed().prefix { !$0.isNewline }
            let end = line.drop(while: { $0.isWhitespace }).drop(while: { "\"'”’)]»".contains($0) }).first
            let isBoundary = end.map { ".!?…؟".contains($0) || (language == .greek && $0 == ";") } == true
            let nextSentence = line.first?.isWhitespace == true && isBoundary
            shift = end == nil || nextSentence ? .once : .off
        default:
            shift = .off
        }
    }

    mutating func movedCursor() {
        manualShift = false
        lastSpace = nil
        lastShift = nil
    }

    mutating func returnToLetters() {
        layer = .letters
    }

    mutating func recordSpace(at time: TimeInterval) {
        lastSpace = time
    }

    mutating func press(_ key: Key, before: String?, smartPeriod: Bool, at time: TimeInterval) -> Edit? {
        let doubleShift = time - (lastShift ?? -.infinity) < 0.35
        let doubleSpace = time - (lastSpace ?? -.infinity) < 0.4
        movedCursor()
        switch key {
        case .shift:
            shift = doubleShift ? .locked : (shift == .off ? .once : .off)
            manualShift = true
            if !doubleShift { lastShift = time }
        case .letters:
            layer = .letters
        case .symbols:
            layer = field.usesPad ? .pad : .symbols
        case .more:
            layer = layer == .more ? .symbols : .more
        case .backspace:
            return .delete
        case .space:
            if !field.keepsLayer { layer = .letters }
            if smartPeriod, doubleSpace, let before, before.last == " ",
               let previous = before.dropLast().last, previous.isLetter || previous.isNumber {
                return .replaceSpaceWithPeriod
            }
            lastSpace = time
            return .insert(" ")
        case .enter:
            if !field.keepsLayer { layer = .letters }
            return .insert("\n")
        case .text(let value):
            let inserted: String
            if shift == .off || !key.isLetter(in: language) || !language.hasCase {
                inserted = value
            } else {
                inserted = language.uppercased(value)
            }
            if shift == .once { shift = .off }
            return .insert(inserted)
        case .globe, .paste, .voice:
            break
        }
        return nil
    }
}
