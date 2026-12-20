---
name: MonkeyBoard
description: Split-first iOS keyboard combining iPhone Duo geometry with Pixel-style alternate symbols and on-device dictation.
colors:
  monkey-teal: "#006e63"
  monkey-teal-dark: "#45d9c2"
  monkey-teal-deep: "#006359"
  swipe-trail: "#05a191"
  icon-teal: "#14756c"
  icon-teal-dark-top: "#35605f"
  icon-teal-dark-bottom: "#233d40"
  icon-green: "#7cff8a"
  icon-silhouette: "#121417"
  classic-canvas-light: "#dfe2e8"
  classic-canvas-dark: "#292929"
  classic-keycap-light: "#ffffff"
  classic-keycap-dark: "#545454"
  key-popup-dark: "#6b6b6b"
  dictation-card-dark: "#3b3b3b"
  picker-surface-dark: "#3d3d3d"
  dictation-primary-fg-dark: "#141414"
  system-blue: "#007aff"
typography:
  app-title-wide:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "28px"
    fontWeight: 700
    lineHeight: 1.2
  app-title-compact:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "20px"
    fontWeight: 700
    lineHeight: 1.25
  key-letter:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "22px"
    fontWeight: 400
    lineHeight: 1.0
  key-number:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "16px"
    fontWeight: 500
    lineHeight: 1.0
  key-alternate-hint:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "12px"
    fontWeight: 600
    lineHeight: 1.0
  key-alternate-popup:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "29px"
    fontWeight: 500
    lineHeight: 1.0
  key-press-popup:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "34px"
    fontWeight: 400
    lineHeight: 1.0
  suggestion:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.2
  body:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "17px"
    fontWeight: 400
    lineHeight: 1.35
  footnote:
    fontFamily: "SF Pro, -apple-system, BlinkMacSystemFont, sans-serif"
    fontSize: "13px"
    fontWeight: 400
    lineHeight: 1.35
rounded:
  keycap-max: "10.5px"
  popup-head: "13px"
  picker-panel: "14px"
  dictation-card: "14px"
  editor-card: "24px"
  keyboard-top: "30px"
  icon-mark: "10px"
  pill: "9999px"
spacing:
  key-gap-compact: "2px"
  key-gap-standard: "2.5px"
  edge-inset-wide: "5px"
  toolbar-spacing-wide: "4px"
  panel-gutter: "12px"
  app-padding-compact: "18px"
  app-padding-wide: "38px"
  split-gap-compact: "52px"
  split-gap-duo: "64px"
components:
  keycap-classic-light:
    backgroundColor: "{colors.classic-keycap-light}"
    rounded: "{rounded.keycap-max}"
  keycap-classic-dark:
    backgroundColor: "{colors.classic-keycap-dark}"
    rounded: "{rounded.keycap-max}"
  keycap-action:
    backgroundColor: "{colors.system-blue}"
    textColor: "{colors.classic-keycap-light}"
    rounded: "{rounded.keycap-max}"
  key-alternate-preview:
    backgroundColor: "{colors.monkey-teal}"
    textColor: "{colors.classic-keycap-light}"
    typography: "{typography.key-alternate-popup}"
    rounded: "{rounded.picker-panel}"
  dictation-primary-button-light:
    backgroundColor: "{colors.monkey-teal}"
    textColor: "{colors.classic-keycap-light}"
    rounded: "{rounded.pill}"
    height: "40px"
    padding: "8px 16px"
  dictation-primary-button-dark:
    backgroundColor: "{colors.monkey-teal-dark}"
    textColor: "{colors.dictation-primary-fg-dark}"
    rounded: "{rounded.pill}"
    height: "40px"
    padding: "8px 16px"
  dictation-transcript-card-dark:
    backgroundColor: "{colors.dictation-card-dark}"
    rounded: "{rounded.dictation-card}"
    padding: "10px 12px"
  punctuation-picker-dark:
    backgroundColor: "{colors.picker-surface-dark}"
    rounded: "{rounded.picker-panel}"
    padding: "6px"
---

# Design System: MonkeyBoard

<!-- impeccable:design-map -->
Name: MonkeyBoard
Colors: primary: monkey-teal #006e63; secondary: icon-green #7cff8a; neutral: classic-canvas-light #dfe2e8; primary: monkey-teal-dark #45d9c2; primary: monkey-teal-deep #006359 (+5 more in the sidecar)
Fonts: SF Pro (app-title-wide, app-title-compact, key-letter, key-number, key-alternate-hint, key-alternate-popup, key-press-popup, suggestion, body, footnote)
Spacing: key-gap-compact 2px, key-gap-standard 2.5px, edge-inset-wide 5px, toolbar-spacing-wide 4px, panel-gutter 12px, app-padding-compact 18px, app-padding-wide 38px, split-gap-compact 52px (+1 more in the frontmatter)
Radius: keycap-max 10.5px, popup-head 13px, picker-panel 14px, dictation-card 14px, editor-card 24px, keyboard-top 30px, icon-mark 10px, pill 9999px
North Star: "Precision Instrument on Native Glass"
Rules:
- The One Teal Voice Rule. Use teal only for active guidance, held alternates, swipe paths, dictation activity, and interactive tint.
- The Uniform Suggestion Scale Rule. All visible suggestions in a bar share one fitted font size (floor 11 pt); weight signals selection or pending autocorrection, and selected suggestions also use `monkey-teal-deep` (light) or `systemMint` (dark).
- The Flat-At-Rest Rule. Resting keys rely on contrast and translucency rather than drop shadows.
Elevation:
- Key press popup: Black shadow at 22% opacity (light) or 42% opacity (dark), radius 7 pt (8 pt dark), y-offset 2.5 pt (3 pt dark), tracing the curved callout CGPath.
- (+2 more)
Don't:
- Don't hardcode an opaque background on `KeyboardView` inside the extension; let the system backdrop pass through.
- Don't apply drop shadows to resting keycaps or toolbar buttons.
- Don't mix non-SF icon sets into the keyboard or companion app.
- Don't add a second competing accent hue beside teal (outside `systemBlue` for return actions and `systemOrange` for error dots).
- Don't crop or hide the Copy/Clear controls when empty space is needed; toggle visibility based on editor text state.
Map: Keyboard/KeyboardSettings.swift
Map: App/AppIcon.icon/icon.json
Map: Keyboard/KeyButton.swift
Map: Keyboard/Completions.swift
Map: Keyboard/KeyboardView.swift
Map: Keyboard/SwipeInput.swift
Map: Keyboard/DictationPanel.swift
Map: App/MonkeyBoardApp.swift
Full: .impeccable/design-full.md (read a section when you need its detail)
