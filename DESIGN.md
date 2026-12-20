# MonkeyBoard for iOS

The reference for the keyboard is the system split layout on the wide Duo. The model for alternate characters is the user’s Pixel keyboard. Keep the same landmarks in both appearances. Someone typing outdoors in sunlight or at night in a terminal should be able to find punctuation without interrupting a sentence.

## Keyboard

Use San Francisco and SF Symbols. Adaptive mode pairs translucent keycaps with the system backdrop using Liquid Glass on iOS 26 and newer or thin system material on iOS 18, falling back to solid surfaces when Reduce Transparency is on. Classic mode keeps opaque light keys on a cool gray keyboard and dark mode charcoal with lighter keycaps and high-contrast characters. Teal identifies a held alternate. Keep the main glyph centered and the smaller alternate at the upper right. Each key owns the gap up to the next key.

Use the entire keyboard width allocated by iOS. Let the system backdrop extend behind the keys in the extension. In split mode leave a 52-point gap at the fold on the Duo and keep the outermost hit areas five points from the available edges. Preserve both copies of G and V. Standard uses 255 points for the extension itself, with the system adding its own insets. The Short and Tall sizes keep the same horizontal reach. Hiding the number row returns space to the host. The right thumb reaches text suggestions above the numbers. The left thumb can reach both tools in Toolbar mode on a wide display. On the narrow display, put the suggestions between compact tools.

Tap on release. Touching a character key raises a preview above the finger until release, swipe, or hold. Holding a letter switches to its alternate just above the key, with a short lift and the selected haptic response. Skip the lift when Reduce Motion is on. Moving away after the preview appears cancels the key. Moving across letters before the hold begins draws a teal path. On release, show the recognized word and alternatives in the existing suggestion bar. A VoiceOver custom action offers the same symbol without a timed hold.

## Companion app

The editor and working keyboard are the first screen. A single setup sheet explains installation and optional access. Use system controls, semantic foregrounds, the app icon’s teal as the interaction tint, and Dynamic Type for explanations. The editor is ephemeral. Copy and Clear appear only while there is text to act on.

## Assets

The icon uses MonkeySSH’s silhouette, teal background and green foreground. Two winking keycap eyes replace the terminal prompt, with the right keycap pressed down. The silhouette and keycaps share one SVG layer. In Dark appearance, MonkeySSH’s teal gradient from `#35605F` to `#233D40` keeps the near-black silhouette visible.

Edit \`App/AppIcon.icon/Assets/monkey.svg\` and \`App/AppIcon.icon/icon.json\`. With full Xcode selected, run \`swift Scripts/render-icon.swift\` to regenerate the opaque 1024-pixel fallback and the in-app light and dark marks. Xcode compiles the Icon Composer document for current iOS versions.

Screenshots are captured from the app in iOS simulators. Display and runtime details are in Screenshots/README.md.
