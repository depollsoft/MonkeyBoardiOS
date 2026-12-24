"""Check the packaged app and extension, for both unsigned CI and signed uploads."""
import os
import plistlib
import sys
from pathlib import Path

args = sys.argv[1:]
words_path = os.environ.get("MB_EXPECTED_WORDS_PATH")
if len(args) == 3 and args[1] == "--words":
    archive = Path(args[0])
    words_path = args[2]
elif len(args) == 1:
    archive = Path(args[0])
else:
    sys.exit("Usage: verify-archive.py <archive-path> [--words <expected-words-path>]")

app_candidates = [
    candidate
    for name in ("MonkeyBoard.app", "MonkeyKeyboard.app")
    if (candidate := archive / "Products/Applications" / name).is_dir()
]
if len(app_candidates) != 1:
    sys.exit(f"Expected exactly one app bundle (MonkeyBoard.app or MonkeyKeyboard.app) in {archive}")
app = app_candidates[0]
extension = app / "PlugIns/KeyboardExtension.appex"
app_id = "xyz.depollsoft.monkeykeyboard"
expected_words = Path(words_path) if words_path else Path(__file__).resolve().parents[1] / "Keyboard/English.txt"
words = expected_words.read_bytes()


def require(condition, message):
    if not condition:
        sys.exit(message)


EXTRA_LANGS = (
    "es", "fr", "de", "pt", "it", "ru", "ar", "tr", "id",
    "vi", "nl", "pl", "fa", "uk", "sv", "he", "el", "cs", "ro",
)


def collect_odr_resources(archive_path: Path, bundle_path: Path):
    """Collects ODR tags and packaged files from OnDemandResources.plist and *.assetpack dirs."""
    odr_plist = bundle_path / "OnDemandResources.plist"
    if not odr_plist.is_file():
        return None, set()
    manifest = plistlib.loads(odr_plist.read_bytes())
    tags = set()
    section = manifest.get("NSBundleResourceRequestTags")
    if isinstance(section, dict):
        tags.update(section.keys())
    pack_files = set()
    for odr_dir in (archive_path / "Products/OnDemandResources", bundle_path / "OnDemandResources"):
        if odr_dir.is_dir():
            for pack in odr_dir.glob("*.assetpack"):
                for item in pack.iterdir():
                    if item.is_file():
                        pack_files.add(item.name)
    return tags, pack_files


def verify_bundle(path, identifier, check_odr_packs: bool):
    info = plistlib.loads((path / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == identifier, f"Unexpected identifier for {path.name}")
    require((path / info["CFBundleExecutable"]).is_file(), f"Missing executable in {path.name}")
    require((path / "English.txt").read_bytes() == words, f"Wrong vocabulary in {path.name}")

    odr_tags, odr_files = collect_odr_resources(archive, path)
    if check_odr_packs:
        require(odr_tags is not None, f"Missing OnDemandResources.plist in {path.name}")
        for lang in EXTRA_LANGS:
            tag = f"lang-{lang}"
            require(tag in odr_tags, f"Missing ODR tag {tag} in {path.name}/OnDemandResources.plist")
            for res in (
                f"Words_{lang}.txt",
                f"ContextModel_{lang}.bin",
                f"Predictor_{lang}.bin",
                f"SwipeModel_{lang}.bin",
                f"Emoji_{lang}.txt",
            ):
                require(res in odr_files, f"Missing ODR resource {res} in Products/OnDemandResources")
                require(not (path / res).exists(), f"ODR resource {res} should not be duplicated in root of {path.name}")
    else:
        for lang in EXTRA_LANGS:
            require(
                not (path / f"Words_{lang}.txt").exists(),
                f"Extension {path.name} should not duplicate ODR language pack Words_{lang}.txt"
            )
    plistlib.loads((path / "PrivacyInfo.xcprivacy").read_bytes())
    return info


host = verify_bundle(app, app_id, check_odr_packs=True)
keyboard = verify_bundle(extension, app_id + ".keyboard", check_odr_packs=False)
for key in ("CFBundleShortVersionString", "CFBundleVersion"):
    require(host[key] == keyboard[key], f"App and keyboard disagree on {key}")
require(keyboard["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.keyboard-service",
        "Keyboard extension missing or incorrectly registered")
require(host["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon",
        "Missing primary icon")
require((app / "Assets.car").is_file(), "Asset catalog was not compiled")
print(f"Verified {app_id} {host['CFBundleShortVersionString']} ({host['CFBundleVersion']}) and its keyboard.")
