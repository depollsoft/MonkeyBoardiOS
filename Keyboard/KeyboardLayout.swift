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

    var alternatePicker: [[String]]? {
        guard case .text(".") = self else { return nil }
        return [
            ["(", ")", "/", "-", ":", ";"],
            ["…", "\"", "'", ",", "?", "!"]
        ]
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

    var isNumber: Bool {
        guard case let .text(value) = self else { return false }
        return value.first?.isASCII == true && value.first?.isNumber == true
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

enum ToolPlacement: String, CaseIterable, Codable {
    case sides = "Outer edges"
    case inline = "Bottom row"
    case toolbar = "Toolbar"
}

struct KeyboardLayout {
    struct Placement {
        let key: Key
        let frame: CGRect
    }

    // iOS adds its own top and bottom insets around the extension. On an open
    // Duo a 255-point content area gives a 278-point system keyboard panel.
    static func preferredHeight(width: CGFloat, compactHeight: Bool,
                                height: KeyboardPreferences.Height = .standard,
                                numberRow: Bool = true) -> CGFloat {
        let base: CGFloat
        switch height {
        case .short: base = compactHeight ? 184 : 226
        case .standard: base = compactHeight ? 208 : 255
        case .tall: base = compactHeight ? 256 : (width >= 640 ? 322 : 310)
        }
        return numberRow ? base : base - (compactHeight ? 26 : 34)
    }

    let size: CGSize
    let layer: Layer
    let showsGlobe: Bool
    var tools: ToolPlacement = .toolbar
    var safeInset: CGFloat = 0
    var splitEnabled = true
    var numberRow = true
    var bottomPadding: CGFloat = 0
    var wide: Bool { size.width >= 640 }
    var split: Bool { wide && splitEnabled }

    // iOS already insets the Duo extension. Keep each split thumb cluster
    // comfortably near the outer edges with a wide center gap across the fold.
    private var atEdges: Bool { tools == .sides && size.width - 2 * safeInset >= 720 }
    private var inset: CGFloat { wide ? max(5, safeInset) : 0 }
    private var pitch: CGFloat {
        if !split { return (size.width - 2 * inset) / 10 }
        let columns: CGFloat = atEdges ? 12 : 10
        let minGap: CGFloat = size.width - 2 * inset >= 720 ? 140 : 88
        return min(56, (size.width - 2 * inset - minGap) / columns)
    }
    private var left: CGFloat { inset + (atEdges ? pitch : 0) }
    var toolbarInset: CGFloat { wide ? left : 4 }
    private var toolbarHeight: CGFloat {
        min(44, (size.height - bottomPadding) * 0.18)
    }
    var settingsFrame: CGRect {
        let width: CGFloat = wide ? 44 : 40
        let toolWidth: CGFloat = wide ? 96 : (size.width < 360 ? 44 : 48)
        let offset: CGFloat = tools == .toolbar ? (wide ? toolWidth * 2 + 10 : toolWidth) : 0
        return CGRect(x: toolbarInset + offset, y: 0, width: width, height: toolbarHeight)
    }
    var dismissFrame: CGRect {
        let width: CGFloat = wide ? 44 : 40
        return CGRect(x: size.width - toolbarInset - width, y: 0, width: width, height: toolbarHeight)
    }
    var suggestionFrame: CGRect {
        if wide {
            let rightEdge = dismissFrame.minX - 4
            let target = split ? max(240, 5 * pitch - 48) : size.width / 2 - toolbarInset - 66
            let width = min(340, target, rightEdge - settingsFrame.maxX - 4)
            return CGRect(x: rightEdge - width, y: 0, width: max(0, width), height: toolbarHeight)
        }
        let toolWidth: CGFloat = size.width < 360 ? 44 : 48
        let rightEdge = tools == .toolbar ? dismissFrame.minX - toolWidth : dismissFrame.minX - 2
        return CGRect(x: settingsFrame.maxX, y: 0, width: max(0, rightEdge - settingsFrame.maxX), height: toolbarHeight)
    }

    // Hit areas tile each row. KeyButton draws the cap inside the hit area.
    func placements() -> [Placement] {
        let width = size.width
        let pitch = self.pitch
        let right = width - left - 5 * pitch
        let rows = layer == .letters && !numberRow ? Array(layer.rows.dropFirst()) : layer.rows
        let bottom = rows.count
        let toolbar = toolbarHeight
        let topAdjustment: CGFloat = rows.first == "1234567890" ? 0.15 : 0
        let rowHeight = (size.height - bottomPadding - toolbar - 4) / (CGFloat(bottom + 1) - topAdjustment)
        var result: [Placement] = []

        func place(_ key: Key, _ row: Int, _ column: CGFloat, span: CGFloat = 1, onRight: Bool = false) {
            let x = (onRight ? right : left) + column * pitch
            let y = toolbar + 1 + max(0, CGFloat(row) - topAdjustment) * rowHeight
            let frame = CGRect(x: x, y: y, width: pitch * span, height: rowHeight * (row == 0 ? 1 - topAdjustment : 1))
            result.append(Placement(key: key, frame: frame))
        }

        for (row, letters) in rows.enumerated() {
            let chars = Array(letters)
            if split {
                switch chars.count {
                case 10:
                    for i in 0..<5 { place(.text(String(chars[i])), row, CGFloat(i)) }
                    for i in 5..<10 { place(.text(String(chars[i])), row, CGFloat(i - 5), onRight: true) }
                case 9:
                    // Keep the home row's subtle outer stagger while aligning both inner edges
                    // cleanly to the 5-column thumb blocks (duplicating G on both sides).
                    let homeSpan: CGFloat = 0.95
                    for i in 0..<5 { place(.text(String(chars[i])), row, 0.25 + CGFloat(i) * homeSpan, span: homeSpan) }
                    for i in 4..<9 { place(.text(String(chars[i])), row, CGFloat(i - 4) * homeSpan, span: homeSpan, onRight: true) }
                default:
                    // Seven-key row: Shift/More + 4 keys on left, 4 keys + Backspace on right
                    // (duplicating the middle key, V on letters), all aligned to 0...5.
                    let half = (chars.count + 1) / 2
                    for i in 0..<half { place(.text(String(chars[i])), row, 1 + CGFloat(i)) }
                    for i in (chars.count - half)..<chars.count {
                        place(.text(String(chars[i])), row, CGFloat(i - (chars.count - half)), onRight: true)
                    }
                }
            } else {
                let inset = CGFloat(10 - chars.count) / 2
                for (i, letter) in chars.enumerated() {
                    place(.text(String(letter)), row, CGFloat(i) + inset)
                }
            }
        }

        if split {
            place(layer == .letters ? .shift : .more, bottom - 1, 0, span: 1)
            place(.backspace, bottom - 1, 4, span: 1, onRight: true)
        } else {
            place(layer == .letters ? .shift : .more, bottom - 1, 0, span: 1.5)
            place(.backspace, bottom - 1, 8.5, span: 1.5)
        }
        // Beside the thumb groups when there is room, in the last row on a narrow display.
        let inline = tools != .toolbar && !atEdges
        if atEdges {
            place(.paste, bottom, -1)
            place(.voice, bottom, 5, onRight: true)
        } else if tools == .toolbar {
            let toolWidth: CGFloat = wide ? 96 : (width < 360 ? 44 : 48)
            let inset = toolbarInset
            result.append(Placement(key: .paste, frame: CGRect(x: inset, y: 0, width: toolWidth, height: toolbarHeight)))
            let voiceX = wide ? inset + toolWidth + 6 : dismissFrame.minX - toolWidth
            result.append(Placement(key: .voice, frame: CGRect(x: voiceX, y: 0, width: toolWidth, height: toolbarHeight)))
        }
        if split {
            let leftMode: CGFloat = (inline && showsGlobe) ? 0.95 : 1.0
            let auxSpan: CGFloat = inline ? (showsGlobe ? 0.85 : 0.9) : 1.0
            place(layer == .letters ? .symbols : .letters, bottom, 0, span: leftMode)
            var column = leftMode
            if showsGlobe {
                place(.globe, bottom, column, span: auxSpan)
                column += auxSpan
            }
            if inline {
                place(.paste, bottom, column, span: auxSpan)
                column += auxSpan
            }
            place(.text(layer == .more ? "<" : ","), bottom, column, span: auxSpan)
            let leftSpaceStart = column + auxSpan
            place(.space, bottom, leftSpaceStart, span: 5 - leftSpaceStart)

            let returnSpan: CGFloat = 1.0
            let voiceSpan: CGFloat = inline ? 0.95 : 0
            let periodSpan: CGFloat = inline ? 0.9 : 1.0
            let periodStart = 5 - returnSpan - voiceSpan - periodSpan
            place(.space, bottom, 0, span: periodStart, onRight: true)
            place(.text(layer == .more ? ">" : "."), bottom, periodStart, span: periodSpan, onRight: true)
            if inline { place(.voice, bottom, 5 - returnSpan - voiceSpan, span: voiceSpan, onRight: true) }
            place(.enter, bottom, 5 - returnSpan, span: returnSpan, onRight: true)
        } else {
            let modeWidth: CGFloat = 1.3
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
            let end: CGFloat = 8.6
            let period = end - (inline ? 2 : 1)
            place(.space, bottom, start, span: period - start)
            place(.text(layer == .more ? ">" : "."), bottom, period)
            if inline { place(.voice, bottom, end - 1) }
            place(.enter, bottom, end, span: 1.4)
        }
        return result
    }
}
