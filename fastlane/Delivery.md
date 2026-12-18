# Delivering Monkey Keyboard

## App Store Connect record

[Monkey Keyboard – Swipe & Type](https://appstoreconnect.apple.com/apps/6848937481/distribution/info) is the iOS app for this repository. Its Apple ID is `6848937481`, its SKU is `MonkeyKeyboardiOS` and its primary language is English (U.S.). The Home Screen and keyboard picker use **Monkey Keyboard**.

Both identifiers are registered on team `43AWMS3YJX`. Only the host app has a store record. The keyboard ships inside it.

| Target | Bundle ID |
| --- | --- |
| MonkeyKeyboard | `xyz.depollsoft.monkeykeyboard` |
| KeyboardExtension | `xyz.depollsoft.monkeykeyboard.keyboard` |

## What runs

Pull requests to main and merge queues run [CI](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/ci.yml) without signing secrets. [Deploy TestFlight](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/deploy-testflight.yml) reuses CI on pushes to main. Changes confined to Markdown and screenshots skip these push and pull request runs. You can run CI alone manually.

Once configured, a passing main build uploads to internal TestFlight with Fastlane Pilot. Uploads run one at a time. As in MonkeySSH, the build number is Unix time in ten-second units. The version comes from the Xcode project. The workflow waits for Apple to process the build. It does not submit an App Store release or invite external testers.

An unconfigured push shows a warning and skips signing. A manual deployment fails if any signing inputs are missing. The **Sign and deliver to TestFlight** job and its summary show whether an upload actually occurred.

## First upload with Apple cloud signing

The keyboard repository uses the [Actions variable](https://github.com/depollsoft/MonkeyKeyboardiOS/settings/variables/actions) `IOS_SIGNING_MODE=cloud`. The default when the variable is absent is `match`. Cloud signing uses Xcode’s [automatic provisioning and cloud-managed distribution](https://developer.apple.com/documentation/xcode-release-notes/xcode-13-release-notes). It does not require the Match password, access to the certificates repo or a local distribution certificate.

1. Open the correct team in [App Store Connect → Users and Access → Integrations](https://appstoreconnect.apple.com/access/integrations/api). Select **App Store Connect API → Team Keys**. The key needs permission for bundle ID registration and cloud-managed distribution signing. Admin permissions are team-wide. Use a dedicated key and do not revoke another app’s key. [Apple only allows one download](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api). Keep the .p8 private and backed up outside the source tree.
2. Add these [repository Actions secrets](https://github.com/depollsoft/MonkeyKeyboardiOS/settings/secrets/actions). Never paste the private key into chat, a pull request, or a workflow input.

   | Name | Value |
   | --- | --- |
   | `APP_STORE_CONNECT_API_KEY_ID` | The Key ID in the selected row |
   | `APP_STORE_CONNECT_API_ISSUER_ID` | Issuer ID at the top of the Team Keys page |
   | `APP_STORE_CONNECT_API_KEY_CONTENT` | Original multiline .p8 PEM, including its header and footer |

3. Run **Deploy TestFlight** on main. Check the uploaded build in [TestFlight](https://appstoreconnect.apple.com/teams/69a6de89-18b3-47e3-e053-5b8c7c11a4d1/apps/6848937481/testflight). Assign it to an internal tester group if automatic distribution is off.

For identifier maintenance, [Regenerate iOS Provisioning Profiles](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/regenerate-ios-profiles.yml) on main with **task → register** verifies the team can see MonkeySSH and registers only missing identifiers. The two existing targets need no registration step.

For cloud signing, Xcode archives without credentials, then exports using an automatically managed App Store Connect profile for team `43AWMS3YJX`. A temporary key file with owner-only access exists for export and is removed even if export fails. Fastlane Pilot uploads the resulting IPA. Local Xcode builds keep automatic signing. Revisit the non-exempt encryption setting if the app starts implementing encryption.

## Matching MonkeySSH’s shared signing setup

To use the shared profiles instead, set `IOS_SIGNING_MODE=match` and supply the three Apple secrets above plus the following credentials. Select **task → regenerate** in the provisioning workflow to refresh both Match profiles. This is the only task that writes to Match. Ordinary releases use read-only access and separate provisioning profiles for each target. Refresh the profiles after adding capabilities.

| Name | Value |
| --- | --- |
| `MATCH_PASSWORD` | Password for the encrypted signing repository |
| `MATCH_GIT_BASIC_AUTHORIZATION` | Base64-encoded GitHub username and token pair with read access to the certificate repository |
| `MATCH_GIT_WRITE_BASIC_AUTHORIZATION` | Separate write credential for profile maintenance. If omitted, maintenance uses the basic credential, which would then need write access. |
| `MATCH_GIT_URL` | Optional HTTPS repository URL. Defaults to `https://github.com/depollsoft/certificates.git`. |

## Local checks

Use Ruby 3.3 and run `bundle install`, then `bundle exec fastlane lanes`. Run `ruby Scripts/test-delivery.rb` to check the signing configuration without any credentials. Run `Scripts/ci.sh` for the simulator and archive checks. Set `SIMULATOR_UDID` to choose a specific simulator. The CI script prints the path of its test results and keeps the archive alongside them.
