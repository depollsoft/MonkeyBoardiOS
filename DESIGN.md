# Monkey Keyboard for iOS

The reference for the keyboard is the system split layout on the wide Duo. The model for alternate characters is the user’s Pixel keyboard. Keep the same landmarks in both appearances. Someone typing outdoors in sunlight or at night in a terminal should be able to find punctuation without interrupting a sentence.

## Keyboard

Use San Francisco and SF Symbols. Light keys sit on a cool gray keyboard. Dark mode pairs charcoal with lighter keycaps and high-contrast characters. Teal identifies a held alternate. Keep the main glyph centered and the smaller alternate at the upper right. Each key owns the gap up to the next key.

Keep the fold clear between the two letter groups. Preserve both copies of G and V. The right thumb reaches text suggestions above the numbers. The left thumb can reach both tools in Toolbar mode on a wide display. On the narrow display, put the suggestions between compact tools.

Tap on release. Holding a letter reveals its alternate just above the key, with a short lift and selection feedback. Skip the lift when Reduce Motion is on. Moving away after the preview appears cancels the key. Moving across letters before the hold begins draws a teal path. On release, show the recognized word and alternatives in the existing suggestion bar. A VoiceOver custom action offers the same symbol without a timed hold.

## Companion app

The editor and working keyboard are the first screen. A single setup sheet explains installation and optional access. Use system controls, semantic foregrounds, the app icon’s teal as the interaction tint, and Dynamic Type for explanations. The editor is ephemeral. Copy and Clear appear only while there is text to act on.

## Assets

The icon inherits MonkeySSH’s monkey silhouette, green glyphs and teal background. A question mark and an exclamation point form the eyes. Five keycaps and a curved space bar form the smile. The dark rendition uses a deeper teal to keep the ears and tufts visible.

Edit the two SVG layers in `App/AppIcon.icon/Assets` and the background in `App/AppIcon.icon/icon.json`. Run `swift Scripts/render-icon.swift` on macOS to regenerate the opaque 1024-pixel fallback and in-app mark from those same layers. Xcode compiles the Icon Composer document for current iOS versions.

Screenshots are captured from the app in iOS simulators. Display and runtime details are in Screenshots/README.md.
