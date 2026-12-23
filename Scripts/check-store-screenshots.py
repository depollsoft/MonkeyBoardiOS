#!/usr/bin/env python3
"""Check App Store screenshots against App Store Connect's rules.

Sizes, formats and limits: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

SIZES = {
    "iphone_6_9": {(1320, 2868)},
    "ipad_13": {(2752, 2064), (2064, 2752)},
    "iphone_duo": {(2853, 2007), (2007, 2853), (1398, 2034), (2034, 1398)},
}
LIMIT = 10


def problems(folder: Path) -> list[str]:
    found = []
    counts = dict.fromkeys(SIZES, 0)
    for path in sorted(folder.glob("*.png")):
        device = next((name for name in SIZES if path.stem.endswith(name)), None)
        if device is None:
            found.append(f"{path.name}: the name doesn't end in {', '.join(SIZES)}")
            continue
        counts[device] += 1
        header = path.read_bytes()[:26]
        if header[:8] != b"\x89PNG\r\n\x1a\n":
            found.append(f"{path.name}: not a PNG")
            continue
        width, height, depth, color = struct.unpack(">IIBB", header[16:26])
        if (width, height) not in SIZES[device]:
            found.append(f"{path.name}: {width} x {height} isn't an accepted size")
        if color in (4, 6):
            found.append(f"{path.name}: has an alpha channel")
        if depth != 8:
            found.append(f"{path.name}: {depth} bits per channel")
    for device, count in counts.items():
        if not 1 <= count <= LIMIT:
            found.append(f"{device}: {count} screenshots, but it needs 1 to {LIMIT}")
    if not found:
        print("App Store sizes OK: " + ", ".join(f"{count} {name}" for name, count in counts.items()))
    return found


if __name__ == "__main__":
    issues = problems(Path(sys.argv[1]))
    print("\n".join(issues), file=sys.stderr, end="\n" if issues else "")
    sys.exit(1 if issues else 0)
