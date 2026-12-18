import UIKit

enum Key: Equatable {
    case text(String)
    case shift, backspace, space, enter, globe, paste, voice, symbols, more, letters

    private static let alternates = [
        "q": "%", "w": "\\", "e": "|", "r": "=", "t": "[", "y": "]", "u": "<", "i": ">", "o": "{", "p": "}",
        "a": "@", "s": "#", "d": "$", "f": "_", "g": "&", "h": "-", "j": "+", "k": "(", "l": ")",
        "z": "*", "x": "\"", "c": "'", "v": ":", "b": ";", "n": "!", "m": "?",
        ",": "/", ".": "…"
    ]

    var alternate: String? {
        guard case let .text(value) = self else { return nil }
        return Self.alternates[value]
    }

    var wordDelimiter: String? {
        switch self {
        case .space: " "
        case let .text(value) where [".", ",", "!", "?", ":", ";", "…"].contains(value): value
        default: nil
        }
    }

    var isLetter: Bool {
        guard case let .text(value) = self else { return false }
        return value.first?.isASCII == true && value.first?.isLetter == true
    }
}

enum Layer {
    case letters, symbols, more

    var rows: [String] {
        switch self {
        case .letters: ["1234567890", "qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .symbols: ["1234567890", "@#$_&-+()/", "*\"':;!?"]
        case .more: ["~`|•√π÷×¶∆", "£¢€¥^°={}\\", "%©®™✓[]"]
        }
    }
}

enum ToolPlacement: String, CaseIterable {
    case sides = "Outer edges"
    case inline = "Bottom row"
    case toolbar = "Toolbar"
}

struct KeyboardLayout {
    struct Placement {
        let key: Key
        let frame: CGRect
    }

    static func preferredHeight(width: CGFloat, compactHeight: Bool) -> CGFloat {
        (compactHeight ? 212 : (width >= 640 ? 278 : 266)) + 44
    }

    let size: CGSize
    let layer: Layer
    let showsGlobe: Bool
    var tools: ToolPlacement = .toolbar
    var safeInset: CGFloat = 0
    var splitEnabled = true
    var numberRow = true
    var wide: Bool { size.width >= 640 }
    var split: Bool { wide && splitEnabled }

    // iOS already insets the Duo extension. Only reserve an outer column
    // when the user puts the two tools outside the thumb groups.
    private var atEdges: Bool { tools == .sides && size.width - 2 * safeInset >= 720 }
    private var inset: CGFloat { wide ? max(5, safeInset) : 0 }
    private var pitch: CGFloat {
        if !split { return (size.width - 2 * inset) / 10 }
        let columns: CGFloat = atEdges ? 13 : 11
        return min(94, (size.width - 2 * inset - 52) / columns)
    }
    private var left: CGFloat { inset + (atEdges ? pitch : 0) }
    var toolbarInset: CGFloat { wide ? max(14, left) : 4 }
    var settingsFrame: CGRect {
        let offset: CGFloat = tools == .toolbar ? (wide ? 224 : 50) : 0
        return CGRect(x: toolbarInset + offset, y: 4, width: 44, height: 44)
    }
    var suggestionFrame: CGRect {
        if wide {
            let width = min(350, size.width / 2 - toolbarInset - 22, size.width - toolbarInset - settingsFrame.maxX - 4)
            return CGRect(x: size.width - width - toolbarInset, y: 4, width: width, height: 44)
        }
        let pad: CGFloat = tools == .toolbar ? 54 : 6
        return CGRect(x: settingsFrame.maxX, y: 4, width: size.width - settingsFrame.maxX - pad, height: 44)
    }

    // Hit areas tile each row. KeyButton draws the cap inside the hit area.
    func placements() -> [Placement] {
        let width = size.width
        let pitch = self.pitch
        let right = width - left - 5 * pitch
        let rows = layer == .letters && !numberRow ? Array(layer.rows.dropFirst()) : layer.rows
        let bottom = rows.count
        let toolbar: CGFloat = 44
        let topAdjustment: CGFloat = rows.first == "1234567890" ? 0.15 : 0
        let rowHeight = (size.height - toolbar - 19) / (CGFloat(bottom + 1) - topAdjustment)
        var result: [Placement] = []

        func place(_ key: Key, _ row: Int, _ column: CGFloat, span: CGFloat = 1, onRight: Bool = false) {
            let x = (onRight ? right : left) + column * pitch
            let y = toolbar + 5 + max(0, CGFloat(row) - topAdjustment) * rowHeight
            let frame = CGRect(x: x, y: y, width: pitch * span, height: rowHeight * (row == 0 ? 1 - topAdjustment : 1))
            result.append(Placement(key: key, frame: frame))
        }

        for (row, letters) in rows.enumerated() {
            let inset = CGFloat(10 - letters.count) / 2
            for (i, letter) in letters.enumerated() {
                let column = CGFloat(i) + inset
                let key = Key.text(String(letter))
                if !split || column < 5 {
                    place(key, row, column)
                }
                // Duplicate the center key (G or V) so either thumb can reach it.
                if split && column >= 4.5 {
                    place(key, row, column - 5, onRight: true)
                }
            }
        }

        place(layer == .letters ? .shift : .more, bottom - 1, 0, span: 1.5)
        place(.backspace, bottom - 1, split ? 3.5 : 8.5, span: 1.5, onRight: split)
        // Beside the thumb groups when there is room, in the last row on a narrow display.
        let inline = tools != .toolbar && !atEdges
        if atEdges {
            place(.paste, bottom, -1)
            place(.voice, bottom, 5, onRight: true)
        } else if tools == .toolbar {
            let toolWidth: CGFloat = wide ? 108 : 50
            let inset = toolbarInset
            result.append(Placement(key: .paste, frame: CGRect(x: inset, y: 4, width: toolWidth, height: 44)))
            result.append(Placement(key: .voice, frame: CGRect(x: wide ? inset + 116 : width - toolWidth - inset, y: 4, width: toolWidth, height: 44)))
        }
        let modeWidth: CGFloat = split ? 1 : 1.3
        place(layer == .letters ? .symbols : .letters, bottom, 0, span: modeWidth)
        var column = modeWidth
        if showsGlobe {
            place(.globe, bottom, column)
            column += 1
        }
        if inline {
            place(.paste, bottom, column)
            column += 1
        }
        place(.text(layer == .more ? "<" : ","), bottom, column)
        let start = column + 1
        let end: CGFloat = split ? 3.5 : 8.6
        let period = end - (inline ? 2 : 1)
        if split {
            place(.space, bottom, start, span: 5.5 - start)
            place(.space, bottom, -0.5, span: period + 0.5, onRight: true)
        } else {
            place(.space, bottom, start, span: period - start)
        }
        place(.text(layer == .more ? ">" : "."), bottom, period, onRight: split)
        if inline { place(.voice, bottom, end - 1, onRight: split) }
        place(.enter, bottom, end, span: split ? 1.5 : 1.4, onRight: split)
        return result
    }
}
