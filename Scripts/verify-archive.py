"""Check the packaged app and extension, for both unsigned CI and signed uploads."""
import plistlib
import sys
from pathlib import Path

archive = Path(sys.argv[1])
app = archive / "Products/Applications/MonkeyKeyboard.app"
extension = app / "PlugIns/KeyboardExtension.appex"
app_id = "xyz.depollsoft.monkeykeyboard"
words = (Path(__file__).resolve().parents[1] / "Keyboard/English.txt").read_bytes()


def require(condition, message):
    if not condition:
        sys.exit(message)


def verify_bundle(path, identifier):
    info = plistlib.loads((path / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == identifier, f"Unexpected identifier for {path.name}")
    require((path / info["CFBundleExecutable"]).is_file(), f"Missing executable in {path.name}")
    require((path / "English.txt").read_bytes() == words, f"Wrong vocabulary in {path.name}")
    plistlib.loads((path / "PrivacyInfo.xcprivacy").read_bytes())
    return info


host = verify_bundle(app, app_id)
keyboard = verify_bundle(extension, app_id + ".keyboard")
for key in ("CFBundleShortVersionString", "CFBundleVersion"):
    require(host[key] == keyboard[key], f"App and keyboard disagree on {key}")
require(keyboard["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.keyboard-service",
        "Keyboard extension missing or incorrectly registered")
require(host["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon",
        "Missing primary icon")
require((app / "Assets.car").is_file(), "Asset catalog was not compiled")
print(f"Verified {app_id} {host['CFBundleShortVersionString']} ({host['CFBundleVersion']}) and its keyboard.")
