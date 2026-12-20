---
version: 1
slug: "keyboard-keyboardview-swift"
primary_target: "Keyboard/KeyboardView.swift"
related_targets: ["Keyboard/EmojiPanel.swift","Keyboard/ClipboardPanel.swift"]
---

## Direction contract

**Thesis** Keep thumbs on the keyboard while choosing emoji or reusing pasted text. Both tools live in the existing keyboard panel.

**Own-world** Use San Francisco, SF Symbols and MonkeyBoard teal for the active selection. Preserve the keyboard backdrop and quiet margins in sunlight and in a dark terminal.

**Story** Tap a face, browse or search, and hold a hand to reveal its tones. Tap a saved clip to insert it. Once enabled, history automatically keeps the last 20 copied texts. Users can erase clips individually or all at once.

**First viewport** Two small tools share the top strip. ABC anchors the leading edge of the panel. The emoji grid sits between search and category controls. During search the query and matches share the toolbar above the regular keys. Search expands the results without editing the message. Clipboard history pairs its switch with either instructions or removable rows.

**Form** Local addition to the existing keyboard, seed: none (unavailable). PRODUCT.md and DESIGN.md define the layout and appearance. “One tap for each, keeping Paste in place” fixes the toolbar arrangement. Keep the fold clear and give immediate key feedback.

**Finish** unreviewed and undocumented is unfinished; this build ends with the finish review, the verdict, DESIGN.md, and every shipping raster carrying its provenance
