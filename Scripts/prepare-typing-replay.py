#!/usr/bin/env python3
"""Prepare Google Research's Tap Typing study for benchmark-predictions.sh.

Only read the keyboard geometry, prompts and aligned tap positions. The
study's language scores, heatmaps and user IDs never enter the replay.
"""
import argparse
import csv
import json
import re
import string
import sys
from pathlib import Path


def trial(row):
    return row["participant_id"], row["task_id"], row["trial_id"]


def prepare(folder):
    keyboard = json.loads((folder / "keyboard_data.json").read_text())
    keys = keyboard["keys_info"]
    centers = {c: [keys[c]["key_center_x"], keys[c]["key_center_y"]] for c in string.ascii_lowercase}
    pitch = keyboard["keyboard_info"]["most_common_key_width"]
    height = keyboard["keyboard_info"]["most_common_key_height"]

    def nearest(point):
        x, y = point
        return min(centers, key=lambda c: ((x - centers[c][0]) / pitch) ** 2
                   + ((y - centers[c][1]) / height) ** 2)

    with (folder / "prompt_data.csv").open(newline="") as f:
        prompts = {trial(r): r["prompt"].lower() for r in csv.DictReader(f) if r["prompt_type"] == "phrase"}
    # Keep the first aligned attempt, even if the participant deleted it.
    taps = {}
    with (folder / "touch_data.csv").open(newline="") as f:
        for order, row in enumerate(csv.DictReader(f)):
            key = trial(row)
            if key not in prompts:
                continue
            index = int(row["ref_char_index_in_prompt"])
            if prompts[key][index] != row["ref_char"].replace("SPACE", " "):
                raise ValueError(f"Prompt alignment mismatch on tap {order}")
            point = [float(row["first_frame_touch_x"]), float(row["first_frame_touch_y"])]
            taps.setdefault((key, index), (int(row["timestamp_ms"]), order, point))

    words = []
    skipped = 0
    for key, prompt in sorted(prompts.items()):
        for match in re.finditer("[a-z]+", prompt):
            aligned = [taps.get((key, i)) for i in range(*match.span())]
            if None in aligned:
                skipped += 1
                continue
            # Restore time order so the alignment cannot undo a transposition.
            points = [point for _, _, point in sorted(aligned)]
            words.append(dict(before=prompt[:match.start()], target=match.group(),
                              typed="".join(map(nearest, points)), points=points))
    if not words:
        raise ValueError("No complete words")
    return dict(pitch=pitch, height=height, centers=centers, words=words, skipped=skipped)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Directory with the three study files (see Keyboard/Words.md)")
    json.dump(prepare(parser.parse_args().folder), sys.stdout)
