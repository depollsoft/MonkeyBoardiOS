# Monkey Keyboard

A native iOS keyboard for two-thumb typing on iPhone Duo. English completions appear above the number row. Comma and period have dedicated keys, and every letter carries its long-press symbol. Unfold the phone for split keys with G and V under either thumb. Fold it for a single QWERTY layout.

![Open iPhone Duo with the outer-edge layout](Screenshots/01-outer.png)

[Compare all three layouts, gestures, symbol pages and both displays](Screenshots/README.md)

## Try it

1. Open `MonkeyKeyboard.xcodeproj` in Xcode. Select the **MonkeyKeyboard** scheme and an iOS 18 or later destination. Use an iOS 27.1 or newer Duo simulator to see both displays.
2. For a physical phone, select your signing team for both **MonkeyKeyboard** and **KeyboardExtension**. If you change the bundle IDs, keep the extension ID prefixed by the app ID. Build and run.
3. Try typing in the app. It uses the same keys and gestures as the extension.
4. For other apps, go to **Settings → General → Keyboard → Keyboards → Add New Keyboard**. Choose **Monkey Keyboard**. In a text field, hold the globe and select it.

The preview and installed keyboard remember their layout choices separately. Use the sliders in the preview or hold **123** in the keyboard.

## Choose a layout

| Layout | Paste and dictation | Space bars |
| --- | --- | --- |
| [Outer edges](Screenshots/01-outer.png) | Beside the two thumb groups when space allows | Wide on the unfolded Duo |
| [Bottom row](Screenshots/02-bottom.png) | Between 123 and comma, and between period and Return | Shorter |
| [Toolbar](Screenshots/03-toolbar.png) | Share the suggestion row above the digits | Wide |

Outer edges is the default. It uses the bottom row when the keyboard is too narrow for side keys. The keyboard follows the system appearance, including [dark mode](Screenshots/04-dark.png).

## Type and edit

- Tap a suggestion to complete a word. The first suggestion in quotes keeps your spelling. The keyboard can suggest a contraction or a spelling fix. Only your tap applies a change. Typing punctuation after a completed word removes the space the keyboard just added.
- Tap a key to type its main character. Hold for 300 milliseconds to see the alternate, then release. Slide off the key to cancel.
- Hold **C** for an apostrophe, **V** for a colon, **N** for an exclamation mark and **M** for a question mark. Hold comma for slash and period for an ellipsis.
- Tap **123** for symbols, **#+=** for more, and **ABC** to return. Swipe along a space bar to move the cursor. Double-tap Shift for Caps Lock. Hold Delete to repeat.
- Tap **Paste** to insert plain text. The app also lets you copy your practice text. The keyboard has no clipboard history.
- Tap the microphone for the Apple Dictation handoff. In the extension, hold **Switch Keyboard** to select Apple’s keyboard, then tap its microphone. Use the globe to come back. In the preview, tap **Back to Monkey** above the system keyboard. Enable Dictation in keyboard settings if needed.

## Privacy and iOS constraints

Typing works with **Allow Full Access** off. The extension declares optional [Full Access](https://developer.apple.com/documentation/uikit/configuring-open-access-for-a-custom-keyboard) for clipboard availability. Leave it off if you prefer to paste from the text field’s edit menu. The keyboard uses [UIPasteControl](https://developer.apple.com/documentation/uikit/uipastecontrol). It stores the layout choice locally and does not record typed text or make network requests. The containing app and extension have no third-party dependencies.

Apple controls the microphone. [The Duo’s system dictation key can differ between hardware and Simulator](https://developer.apple.com/forums/thread/854736). The keyboard leaves the system dictation button enabled where available. It never starts recording itself.

iOS may show Apple’s keyboard in secure fields, phone number fields and apps that disallow keyboard extensions. This build targets English QWERTY. Suggestions combine the iOS English spelling dictionary with a short list of common words and phrases. They are independent of Apple QuickType and contain no personal typing history. Swipe typing and automatic word replacement are outside this build.

## Development

- `Keyboard/` contains the shared layout, typing state, gesture handling and key views.
- `Extension/` hosts the keyboard in a UIInputViewController. `App/` contains the SwiftUI playground and setup guide.
- Use **Product → Test** to run unit and UI tests. The UI suite exercises long presses, editing, paste and layout selection in the playground.

For the final hardware check, type two-handed in a regular text field and a terminal on both displays. Check held punctuation, repeat deletion, the cursor, the globe menu, Paste with Full Access off and on, and the Apple Dictation handoff.
