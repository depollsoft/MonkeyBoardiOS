#!/usr/bin/env python3
"""Update CFBundleVersion across an unsigned .xcarchive before signing."""
import plistlib
import re
import sys
from pathlib import Path

BUILD_NUMBER_PATTERN = re.compile(r"\A[1-9][0-9]{0,9}\Z")


def load_plist(path: Path):
    raw = path.read_bytes()
    fmt = plistlib.FMT_BINARY if raw.startswith(b"bplist") else plistlib.FMT_XML
    return plistlib.loads(raw), fmt


def save_plist(path: Path, data, fmt) -> None:
    path.write_bytes(plistlib.dumps(data, fmt=fmt))


def stamp_archive(archive: Path, build_number: str) -> None:
    if not BUILD_NUMBER_PATTERN.fullmatch(build_number):
        sys.exit(f"Invalid build number: {build_number}")
    if not archive.is_dir():
        sys.exit(f"Archive not found at {archive}")

    app_candidates = [
        candidate
        for name in ("MonkeyBoard.app", "MonkeyKeyboard.app")
        if (candidate := archive / "Products/Applications" / name).is_dir()
    ]
    if len(app_candidates) != 1:
        sys.exit(f"Expected exactly one app bundle (MonkeyBoard.app or MonkeyKeyboard.app) in {archive}")
    app = app_candidates[0]
    extension = app / "PlugIns/KeyboardExtension.appex"
    for bundle in (app, extension):
        if (bundle / "_CodeSignature").exists():
            sys.exit(f"Refusing to mutate signed bundle: {bundle}")

    archive_plist = archive / "Info.plist"
    if not archive_plist.is_file():
        sys.exit(f"Missing archive Info.plist at {archive_plist}")
    archive_data, archive_fmt = load_plist(archive_plist)
    app_props = archive_data.get("ApplicationProperties")
    if not isinstance(app_props, dict) or "CFBundleVersion" not in app_props:
        sys.exit(f"Archive Info.plist missing ApplicationProperties.CFBundleVersion: {archive_plist}")
    app_props["CFBundleVersion"] = build_number
    save_plist(archive_plist, archive_data, archive_fmt)

    for info_path in (app / "Info.plist", extension / "Info.plist"):
        if not info_path.is_file():
            sys.exit(f"Missing bundle Info.plist at {info_path}")
        data, fmt = load_plist(info_path)
        if "CFBundleVersion" not in data:
            sys.exit(f"Bundle Info.plist missing CFBundleVersion: {info_path}")
        data["CFBundleVersion"] = build_number
        save_plist(info_path, data, fmt)

    dsyms_dir = archive / "dSYMs"
    if dsyms_dir.is_dir():
        for dsym_plist in sorted(dsyms_dir.glob("*.dSYM/Contents/Info.plist")):
            data, fmt = load_plist(dsym_plist)
            if "CFBundleVersion" in data:
                data["CFBundleVersion"] = build_number
                save_plist(dsym_plist, data, fmt)


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("Usage: set-archive-build-number.py <archive-path> <build-number>")
    stamp_archive(Path(sys.argv[1]), sys.argv[2])


if __name__ == "__main__":
    main()
