#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep the local command and the Actions checks identical. Override the UDID
# to run on a particular device, including a Duo with a chosen hinge position.
work="$(mktemp -d "${TMPDIR:-/tmp}/monkey-keyboard.XXXXXX")"
args=(-project MonkeyKeyboard.xcodeproj -scheme MonkeyKeyboard -derivedDataPath "$work/DerivedData")
simulator="${SIMULATOR_UDID:-}"
if [[ -z "$simulator" ]]; then
  simulator="$(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
choices = []
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version = tuple(map(int, re.findall(r"\d+", runtime)))
    if version < (18,):
        continue
    for device in devices:
        model = device["deviceTypeIdentifier"].split(".")[-1]
        if model.startswith("iPhone-"):
            choices.append(("Duo" not in model, version, model.endswith("-Pro"), model, device["udid"]))
if not choices:
    sys.exit("No compatible iPhone simulator found")
print(max(choices)[-1])
')"
fi
xcodebuild -version
echo "Testing on $simulator"
xcodebuild "${args[@]}" -destination "platform=iOS Simulator,id=$simulator" \
  -parallel-testing-enabled NO -resultBundlePath "$work/Tests.xcresult" \
  -collect-test-diagnostics never -quiet test
xcodebuild "${args[@]}" -destination 'generic/platform=iOS' -configuration Release \
  -archivePath "$work/MonkeyKeyboard.xcarchive" CODE_SIGNING_ALLOWED=NO -quiet archive

python3 Scripts/verify-archive.py "$work/MonkeyKeyboard.xcarchive"
