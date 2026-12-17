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

    var isLetter: Bool {
        guard case let .text(value) = self else { return false }
        return value.first?.isLetter == true
    }
}

enum Layer {
    case letters, symbols, more

    var rows: [String] {
        switch self {
        case .letters: ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .symbols: ["-/:;()$&@\"", ".,?!'[]#%+", "_\\|=*<>"]
        case .more: ["[]{}#%^*+=", "_\\|~<>€£¥•", ".,?!'§`"]
        }
    }
}

enum ToolPlacement: String, CaseIterable {
    case sides = "Outer edges"
    case inline = "Bottom row"
    case toolbar = "Toolbar"

    var icon: String {
        switch self {
        case .sides: "rectangle.split.3x1"
        case .inline: "rectangle.bottomthird.inset.filled"
        case .toolbar: "rectangle.topthird.inset.filled"
        }
    }

    static var current: Self {
        get { Self(rawValue: UserDefaults.standard.string(forKey: "toolPlacement") ?? "") ?? .sides }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "toolPlacement") }
    }
}

struct KeyboardLayout {
    struct Placement {
        let key: Key
        let frame: CGRect
    }

    static func preferredHeight(width: CGFloat, compactHeight: Bool, tools: ToolPlacement) -> CGFloat {
        (compactHeight ? 212 : (width >= 640 ? 278 : 266)) + 44
    }

    let size: CGSize
    let layer: Layer
    let showsGlobe: Bool
    var tools: ToolPlacement = .sides
    var split: Bool { size.width >= 640 }

    // Hit areas tile each row. KeyButton draws the cap inside the hit area.
    func placements() -> [Placement] {
        let width = size.width
        let margin = split ? min(80, max(6, (width - 640) * 0.26)) : 0
        let pitch = split ? min(57, (width - 2 * margin - 48) / 11) : min(54, width / 10)
        let left = split ? margin : (width - 10 * pitch) / 2
        let right = width - left - 5 * pitch
        let toolbar: CGFloat = 44
        let rowHeight = (size.height - toolbar - 19) / 4.85
        var result: [Placement] = []

        func place(_ key: Key, _ row: Int, _ column: CGFloat, span: CGFloat = 1, onRight: Bool = false) {
            let x = (onRight ? right : left) + column * pitch
            let y = toolbar + 5 + max(0, CGFloat(row) - 0.15) * rowHeight
            let frame = CGRect(x: x, y: y, width: pitch * span, height: rowHeight * (row == 0 ? 0.85 : 1))
            result.append(Placement(key: key, frame: frame))
        }

        for (row, letters) in (["1234567890"] + layer.rows).enumerated() {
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

        place(layer == .letters ? .shift : .more, 3, 0, span: 1.5)
        place(.backspace, 3, split ? 3.5 : 8.5, span: 1.5, onRight: split)
        // Beside the thumb groups when there is room, in the last row on a narrow display.
        let atEdges = tools == .sides && split && margin >= pitch + 10
        let inline = tools != .toolbar && !atEdges
        if atEdges {
            place(.paste, 4, -1)
            place(.voice, 4, 5, onRight: true)
        } else if tools == .toolbar {
            let toolWidth: CGFloat = split ? 108 : 50
            let inset = split ? max(12, left) : 4
            result.append(Placement(key: .paste, frame: CGRect(x: inset, y: 4, width: toolWidth, height: 44)))
            result.append(Placement(key: .voice, frame: CGRect(x: split ? inset + 116 : width - toolWidth - inset, y: 4, width: toolWidth, height: 44)))
        }
        let modeWidth: CGFloat = split ? 1 : 1.3
        place(layer == .letters ? .symbols : .letters, 4, 0, span: modeWidth)
        var column = modeWidth
        if showsGlobe {
            place(.globe, 4, column)
            column += 1
        }
        if inline {
            place(.paste, 4, column)
            column += 1
        }
        place(.text(","), 4, column)
        let start = column + 1
        let end: CGFloat = split ? 3.5 : 8.6
        let period = end - (inline ? 2 : 1)
        if split {
            place(.space, 4, start, span: 5.5 - start)
            place(.space, 4, -0.5, span: period + 0.5, onRight: true)
        } else {
            place(.space, 4, start, span: period - start)
        }
        place(.text("."), 4, period, onRight: split)
        if inline { place(.voice, 4, end - 1, onRight: split) }
        place(.enter, 4, end, span: split ? 1.5 : 1.4, onRight: split)
        return result
    }
}
