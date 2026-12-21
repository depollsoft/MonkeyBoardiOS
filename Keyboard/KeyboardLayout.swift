import UIKit

enum Key: Equatable, Hashable {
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
        case .enter: "\n"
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

    // A local UIInputView covers the whole panel. The keyboard service gives an
    // extension only the inner rectangle. Keep iOS's outer margins out of the
    // keyboard's bounds, so hit testing and swipe coordinates match as well.
    static func playgroundInsets(display: CGSize, compactHeight: Bool, showsGlobe: Bool,
                                  safeArea: UIEdgeInsets) -> UIEdgeInsets {
        // Measured on iOS 27. The landscape keyboard is centered between the
        // side controls, even on the wide Duo where the height class is regular.
        if display.width > display.height {
            let side = max(75, safeArea.left, safeArea.right)
            return UIEdgeInsets(top: compactHeight ? 0 : 7, left: side,
                                bottom: compactHeight ? safeArea.bottom : 16, right: side)
        }
        if showsGlobe {
            // Both Duo displays carry the globe in the bottom key row. The
            // upright inner display also leaves room below it for the home bar.
            return UIEdgeInsets(top: 5, left: 7, bottom: display.width >= 640 ? 70 : 32, right: 7)
        }
        // A regular phone puts the system switcher in a separate dock.
        return UIEdgeInsets(top: 17, left: 0, bottom: safeArea.bottom + 41, right: 0)
    }

    let size: CGSize
    let layer: Layer
    let showsGlobe: Bool
    var tools: ToolPlacement = .toolbar
    var safeInset: CGFloat = 0
    var leftSafeInset: CGFloat?
    var rightSafeInset: CGFloat?
    var splitEnabled = true
    var numberRow = true
    var bottomPadding: CGFloat = 0
    var emojiSearch = false
    var oneHanded: KeyboardPreferences.OneHanded = .off
    var showsHistory = true
    var wide: Bool { size.width >= 640 }
    var activeOneHanded: KeyboardPreferences.OneHanded { size.width >= 300 ? oneHanded : .off }
    var split: Bool { wide && splitEnabled && activeOneHanded == .off }

    // Match Apple's stock split Duo geometry: 57 pt pitch, 0.5-key home-row
    // stagger, and a 221 pt top/bottom center hit gap.
    var atEdges: Bool { activeOneHanded == .off && tools == .sides && size.width - 2 * safeInset >= 720 }
    /// Keep Paste and Dictate in the toolbar unless compact one-handed width needs that room for readable suggestions.
    var usesToolbarTools: Bool { tools == .toolbar && !(activeOneHanded != .off && contentFrame.width < 296) }
    private var usesWideToolbar: Bool { wide && activeOneHanded == .off }
    private var inset: CGFloat { wide ? max(5, safeInset) : 0 }
    private var oneHandedLeftEdge: CGFloat { wide ? max(5, leftSafeInset ?? safeInset) : 0 }
    private var oneHandedRightEdge: CGFloat { wide ? max(5, rightSafeInset ?? safeInset) : 0 }

    /// Horizontal region occupied by the active keyboard (full width normally, docked in one-handed mode).
    var contentFrame: CGRect {
        guard activeOneHanded != .off else {
            return CGRect(x: 0, y: 0, width: size.width, height: size.height)
        }
        let leftEdge = oneHandedLeftEdge
        let rightEdge = oneHandedRightEdge
        let usable = max(0, size.width - leftEdge - rightEdge)
        let minGutter: CGFloat = 56
        let maxWidth: CGFloat = 336
        let availableForKeys = max(0, usable - minGutter)
        let targetWidth = min(maxWidth, floor(usable * 0.80))
        let contentWidth = min(availableForKeys, max(min(264, availableForKeys), targetWidth))
        let originX = activeOneHanded == .left ? leftEdge : size.width - rightEdge - contentWidth
        return CGRect(x: originX, y: 0, width: contentWidth, height: size.height)
    }

    /// Empty side gutter beside the docked one-handed keyboard, below the toolbar strip.
    var oneHandedGutterFrame: CGRect {
        guard activeOneHanded != .off else { return .zero }
        let leftEdge = oneHandedLeftEdge
        let rightEdge = oneHandedRightEdge
        let content = contentFrame
        let top = keyGridTop
        let height = max(0, size.height - bottomPadding - top)
        if activeOneHanded == .left {
            return CGRect(x: content.maxX, y: top, width: max(0, size.width - rightEdge - content.maxX), height: height)
        }
        return CGRect(x: leftEdge, y: top, width: max(0, content.minX - leftEdge), height: height)
    }

    /// Frames for the expand and switch-side buttons inside the one-handed gutter.
    var oneHandedRailFrames: (expand: CGRect, switchSide: CGRect)? {
        guard activeOneHanded != .off else { return nil }
        let gutter = oneHandedGutterFrame
        guard gutter.width >= 40, gutter.height >= 88 else { return nil }
        let railWidth = min(gutter.width, wide ? 48 : 52)
        let railX: CGFloat
        if gutter.width <= 84 {
            railX = gutter.minX + (gutter.width - railWidth) / 2
        } else {
            let gap: CGFloat = wide ? 4 : 8
            railX = activeOneHanded == .left ? gutter.minX + gap : gutter.maxX - gap - railWidth
        }
        let buttonHeight = min(52, max(44, floor((gutter.height - 16) / 2)))
        let spacing = min(14, max(6, floor((gutter.height - 2 * buttonHeight) * 0.25)))
        let totalHeight = 2 * buttonHeight + spacing
        let topY = gutter.minY + (gutter.height - totalHeight) / 2
        let expand = CGRect(x: railX, y: topY, width: railWidth, height: buttonHeight)
        let switchSide = CGRect(x: railX, y: topY + buttonHeight + spacing, width: railWidth, height: buttonHeight)
        return (expand, switchSide)
    }

    private var pitch: CGFloat {
        if activeOneHanded != .off { return contentFrame.width / 10 }
        if !split { return (size.width - 2 * inset) / 10 }
        let columns: CGFloat = atEdges ? 13 : 11
        let minInnerGap: CGFloat = size.width - 2 * inset >= 720 ? 64 : 52
        return min(57, (size.width - 2 * inset - minInnerGap) / columns)
    }
    var columnPitch: CGFloat { pitch }
    private var left: CGFloat {
        if activeOneHanded != .off { return contentFrame.minX }
        return inset + (atEdges ? pitch : 0)
    }
    var toolbarInset: CGFloat { usesWideToolbar ? left : (contentFrame.width >= 360 ? 8 : 4) }
    private var toolbarTop: CGFloat { 0 }
    private var toolbarHeight: CGFloat { 40 }
    var keyGridTop: CGFloat { toolbarTop + toolbarHeight }
    private var toolbarButtonWidth: CGFloat {
        usesWideToolbar ? 44 : min(40, max(32, floor((contentFrame.width - 190) / 5)))
    }
    private var toolbarSpacing: CGFloat { usesWideToolbar ? 4 : 0 }
    private var pasteWidth: CGFloat { max(40, toolbarButtonWidth) }
    var settingsFrame: CGRect {
        let width = toolbarButtonWidth
        let offset: CGFloat = usesToolbarTools ? (usesWideToolbar ? (width + toolbarSpacing) * 2 : pasteWidth) : 0
        return CGRect(x: contentFrame.minX + toolbarInset + offset, y: toolbarTop, width: width, height: toolbarHeight)
    }
    var clipboardFrame: CGRect {
        // Give both new tools 44 points unless a very narrow screen needs
        // that space for three suggestions and the system Paste control.
        let available = dismissFrame.minX - settingsFrame.maxX - (usesToolbarTools && !usesWideToolbar ? toolbarButtonWidth : 0)
        let width = min(44, max(32, floor((available - 108) / 2)))
        return CGRect(x: settingsFrame.maxX + toolbarSpacing, y: toolbarTop, width: width, height: toolbarHeight)
    }
    var emojiFrame: CGRect {
        showsHistory ? clipboardFrame.offsetBy(dx: clipboardFrame.width + toolbarSpacing, dy: 0) : clipboardFrame
    }
    var dismissFrame: CGRect {
        let width = toolbarButtonWidth
        return CGRect(x: contentFrame.maxX - toolbarInset - width, y: toolbarTop, width: width, height: toolbarHeight)
    }
    var suggestionFrame: CGRect {
        if usesWideToolbar {
            let rightEdge = dismissFrame.minX - 4
            let target = split ? max(240, 5 * pitch - 48) : size.width / 2 - toolbarInset - 66
            let width = min(340, target, rightEdge - emojiFrame.maxX - 4)
            return CGRect(x: rightEdge - width, y: toolbarTop, width: max(0, width), height: toolbarHeight)
        }
        let rightEdge = usesToolbarTools ? dismissFrame.minX - toolbarButtonWidth : dismissFrame.minX - 2
        return CGRect(x: emojiFrame.maxX, y: toolbarTop, width: max(0, rightEdge - emojiFrame.maxX), height: toolbarHeight)
    }

    // Hit areas tile each row. KeyButton draws the cap inside the hit area.
    func placements() -> [Placement] {
        let width = size.width
        let pitch = self.pitch
        let right = width - left - 5 * pitch
        let rows = layer == .letters && !numberRow ? Array(layer.rows.dropFirst()) : layer.rows
        let bottom = rows.count
        let topAdjustment: CGFloat = rows.first == "1234567890" ? 0.30 : 0
        let rowHeight = (size.height - bottomPadding - keyGridTop - 2) / (CGFloat(bottom + 1) - topAdjustment)
        var result: [Placement] = []

        func place(_ key: Key, _ row: Int, _ column: CGFloat, span: CGFloat = 1, onRight: Bool = false) {
            let x = (onRight ? right : left) + column * pitch
            let y = keyGridTop + max(0, CGFloat(row) - topAdjustment) * rowHeight
            let frame = CGRect(x: x, y: y, width: pitch * span, height: rowHeight * (row == 0 ? 1 - topAdjustment : 1))
            result.append(Placement(key: key, frame: frame))
        }

        for (row, letters) in rows.enumerated() {
            let chars = Array(letters)
            let rowInset = CGFloat(10 - chars.count) / 2
            for (i, letter) in chars.enumerated() {
                let column = CGFloat(i) + rowInset
                let key = Key.text(String(letter))
                if !split || column < 5 {
                    place(key, row, column)
                }
                // Duplicate the center key (G or V) so either thumb can reach it,
                // matching the stock Duo's 0.5-key stagger on rows 2 and 3.
                if split && column >= 4.5 {
                    place(key, row, column - 5, onRight: true)
                }
            }
        }

        place(layer == .letters ? .shift : .more, bottom - 1, 0, span: 1.5)
        place(.backspace, bottom - 1, split ? 3.5 : 8.5, span: 1.5, onRight: split)
        // Beside the thumb groups when there is room, in the last row on a narrow display.
        let inline = !usesToolbarTools && !atEdges
        // Preserve the user's thumb positions. The search strip replaces the
        // toolbar, and inline tools become punctuation used in emoji names.
        let leftTool: Key = emojiSearch ? .text("-") : .paste
        let rightTool: Key = emojiSearch ? .text("'") : .voice
        if atEdges {
            place(leftTool, bottom, -1)
            place(rightTool, bottom, 5, onRight: true)
        } else if usesToolbarTools && !emojiSearch {
            let toolWidth = toolbarButtonWidth
            let inset = contentFrame.minX + toolbarInset
            result.append(Placement(key: .paste, frame: CGRect(x: inset, y: toolbarTop, width: pasteWidth, height: toolbarHeight)))
            let voiceX = usesWideToolbar ? inset + toolWidth + toolbarSpacing : dismissFrame.minX - toolWidth
            result.append(Placement(key: .voice, frame: CGRect(x: voiceX, y: toolbarTop, width: toolWidth, height: toolbarHeight)))
        }
        if split {
            // Keep the bottom row aligned to the 0...5 outer columns (under Q...T and Y...P),
            // matching the stock Duo's bottom row alignment and wider Return key.
            let leftMode: CGFloat = (inline && showsGlobe) ? 0.90 : 0.97
            let auxSpan: CGFloat = inline ? (showsGlobe ? 0.85 : 0.92) : 0.97
            place(layer == .letters ? .symbols : .letters, bottom, 0, span: leftMode)
            var column = leftMode
            if showsGlobe {
                place(.globe, bottom, column, span: auxSpan)
                column += auxSpan
            }
            if inline {
                place(leftTool, bottom, column, span: auxSpan)
                column += auxSpan
            }
            place(.text(layer == .more ? "<" : ","), bottom, column, span: auxSpan)
            let leftSpaceStart = column + auxSpan
            place(.space, bottom, leftSpaceStart, span: 5 - leftSpaceStart)

            let returnSpan: CGFloat = 1.47
            let voiceSpan: CGFloat = inline ? 0.97 : 0
            let periodSpan: CGFloat = 0.97
            let periodStart = 5 - returnSpan - voiceSpan - periodSpan
            place(.space, bottom, 0, span: periodStart, onRight: true)
            place(.text(layer == .more ? ">" : "."), bottom, periodStart, span: periodSpan, onRight: true)
            if inline { place(rightTool, bottom, 5 - returnSpan - voiceSpan, span: voiceSpan, onRight: true) }
            place(.enter, bottom, 5 - returnSpan, span: returnSpan, onRight: true)
        } else {
            let compactInlinePaste = inline && activeOneHanded != .off && pitch < 36
            let modeWidth: CGFloat = compactInlinePaste ? 1.2 : 1.3
            let pasteSpan: CGFloat = compactInlinePaste ? min(1.5, max(1.0, ceil(36 / max(1, pitch) * 10) / 10)) : 1.0
            let punctSpan: CGFloat = compactInlinePaste ? 0.9 : 1.0
            let enterSpan: CGFloat = compactInlinePaste ? 1.3 : 1.4
            place(layer == .letters ? .symbols : .letters, bottom, 0, span: modeWidth)
            var column = modeWidth
            if showsGlobe {
                place(.globe, bottom, column)
                column += 1
            }
            if inline {
                place(leftTool, bottom, column, span: pasteSpan)
                column += pasteSpan
            }
            place(.text(layer == .more ? "<" : ","), bottom, column, span: punctSpan)
            let start = column + punctSpan
            let end: CGFloat = 10 - enterSpan
            let period = end - (inline ? 1 + punctSpan : punctSpan)
            place(.space, bottom, start, span: period - start)
            place(.text(layer == .more ? ">" : "."), bottom, period, span: punctSpan)
            if inline { place(rightTool, bottom, end - 1) }
            place(.enter, bottom, end, span: enterSpan)
        }
        return result
    }
}
