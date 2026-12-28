# MonkeyBoard privacy policy

MonkeyBoard does not send the developer your typing, voice recordings, clipboard, prompts or drafts. It has no ads or tracking SDKs. The app where you type receives what you insert and handles it under its own privacy policy.

## What stays on the device

- The keyboard uses text near your cursor for suggestions and corrections. Learn phrases is on by default and stores a limited cache of phrase fingerprints, repeated short phrases and recently used email addresses (with counts and last-used times). Turn it off under **Keyboard settings → Typing** to erase that cache. The installed keyboard and practice editor learn separately.
- You can remove saved words in **Dictionary** and your own email addresses in **Set Up → My Emails** in the companion app, delete imported color themes in **Themes**, and clear recent emoji in the emoji panel. The app and keyboard use the shared Keychain for settings, dictionary entries, your saved email addresses, custom color themes, and optional per-app theme overrides set by Shortcuts or companion apps such as MonkeySSH.
- In the companion app, searching or browsing the optional iTerm2ColorSchemes.com theme pack fetches scheme listings and `.itermcolors` files from GitHub only when you request them. Optional non-English language packs (~2.2 MB each) download through Apple On-Demand Resources when you select a language. The keyboard extension never contacts developer servers.
- Clipboard history is off by default. When enabled it saves up to 20 recent text clips, including sensitive material you copy. It adds text when you tap Paste and reads the current clipboard when you turn on or open history. Hold Paste and turn history off to delete the saved clips. History pauses if Pro expires. You can still turn it off. The practice editor has its own history.
- For English suggestions and corrections, the installed keyboard uses [the supplementary dictionary supplied by iOS](https://developer.apple.com/documentation/uikit/uilexicon). It can include individual first and last names from Contacts. MonkeyBoard keeps its name index in memory and discards it when the keyboard closes or the host app becomes inactive. Names you type or insert follow the usual dictionary and phrase learning settings.
- Contacts access for email suggestions is optional and off until you allow it in the companion app’s **Set Up** screen. While an email field is open, MonkeyBoard reads names and email addresses from Contacts in memory only and never sends them. Your broader Contacts list is not saved to disk, though addresses you explicitly import into **Set Up → My Emails** are saved in the shared Keychain, and addresses you enter or choose in email fields are cached on device while **Learn phrases** is on. You can change Contacts access in iOS Settings.
- Dictation uses your microphone and on-device speech recognition. Cleanup, Prompt and Rewrite can process the recording’s transcript, nearby text, selected text and available conversation context locally. MonkeyBoard does not save audio or keep a transcript archive.

Ordinary typing works with **Allow Full Access** off. You can change this setting in iOS under **Settings → General → Keyboard → Keyboards → MonkeyBoard**. The installed keyboard needs Full Access for dictation, clipboard history, contact email suggestions and sharing some settings with the app. You can also revoke microphone, speech recognition and contacts permissions in iOS Settings.

## Purchases

The companion app uses Apple’s StoreKit to load prices, process purchases and check Pro access. Apple handles payment details under [Apple’s privacy policy](https://www.apple.com/legal/privacy/). The app saves your current plan and, for a subscription, its access expiration date in the device’s Keychain for the installed keyboard. The keyboard does not receive payment details. Purchase checks do not include keyboard content.

## Questions

Contact the developer through [the MonkeyBoard project](https://github.com/depollsoft/MonkeyBoardiOS). Project issues are public. Please omit private text, clips and purchase details.
