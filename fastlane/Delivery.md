# Delivering Monkey Keyboard

## What runs

Pull requests to main and merge queues run [CI](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/ci.yml) without signing secrets. [Deploy TestFlight](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/deploy-testflight.yml) reuses CI on pushes to main. Changes confined to Markdown and screenshots skip these push and pull request runs. You can run CI alone manually.

Once configured, a passing main build uploads to internal TestFlight with Fastlane Pilot. Uploads run one at a time. As in MonkeySSH, the build number is Unix time in ten-second units. The version comes from the Xcode project. The workflow waits for Apple to process the build. It does not submit an App Store release or invite external testers.

An unconfigured push shows a warning and skips signing. A manual deployment fails if any signing inputs are missing. The **Sign and deliver to TestFlight** job and its summary show whether an upload actually occurred.

## First upload

1. Configure the [repository Actions secrets](https://github.com/depollsoft/MonkeyKeyboardiOS/settings/secrets/actions) below for the same Apple developer team and Match repository used by MonkeySSH. Do not put keys in the source tree or workflow inputs.
2. Run [Regenerate iOS Provisioning Profiles](https://github.com/depollsoft/MonkeyKeyboardiOS/actions/workflows/regenerate-ios-profiles.yml) from main. Only this maintenance job needs write access to Match. It registers missing IDs and creates or refreshes App Store profiles for these two targets.

   | Target | Bundle ID |
   | --- | --- |
   | MonkeyKeyboard | `xyz.depollsoft.monkeykeyboard` |
   | KeyboardExtension | `xyz.depollsoft.monkeykeyboard.keyboard` |

3. Confirm the host app exists in [App Store Connect](https://appstoreconnect.apple.com/apps). If missing, [create one iOS app record](https://developer.apple.com/help/app-store-connect/create-an-app-record/add-a-new-app) using the host ID, English (US), the name Monkey Keyboard and an unused SKU such as `MonkeyKeyboardiOS`. The keyboard ships inside that app.
4. Run **Deploy TestFlight** on main. Check the uploaded build in the app’s TestFlight tab. Assign it to an internal tester group if automatic distribution is off.

## Credentials

| Name | Value |
| --- | --- |
| `APP_STORE_CONNECT_API_KEY_ID` | Team API key ID |
| `APP_STORE_CONNECT_API_ISSUER_ID` | Team API issuer ID |
| `APP_STORE_CONNECT_API_KEY_CONTENT` | Original multiline .p8 PEM, as in MonkeySSH |
| `MATCH_PASSWORD` | Password for the encrypted signing repository |
| `MATCH_GIT_BASIC_AUTHORIZATION` | Base64-encoded GitHub username and token pair with read access to the certificate repository |
| `MATCH_GIT_WRITE_BASIC_AUTHORIZATION` | Separate write credential in the same format for profile maintenance. If omitted, maintenance uses the basic credential, which would then need write access. |
| `MATCH_GIT_URL` | Optional HTTPS repository URL. Defaults to `https://github.com/depollsoft/certificates.git`. |

Release signing uses Match in read-only mode, Apple Distribution and team `43AWMS3YJX`. Each target reads its own Release provisioning profile. Local Xcode builds keep automatic signing. If either target gains a capability, refresh the profiles before the next upload. Revisit the non-exempt encryption setting if the app starts implementing encryption.

## Local checks

Use Ruby 3.3 and run `bundle install`, then `bundle exec fastlane lanes`. Run `ruby Scripts/test-delivery.rb` to check the signing configuration without any credentials. Run `Scripts/ci.sh` for the simulator and archive checks. Set `SIMULATOR_UDID` to choose a specific simulator. The CI script prints the path of its test results and keeps the archive alongside them.
