"""Regression checks for chronological tap replay, with a synthetic keyboard."""

import csv
import json
from pathlib import Path
import runpy
import string
import tempfile
import unittest


prepare = runpy.run_path(str(Path(__file__).with_name("prepare-typing-replay.py")))["prepare"]


class ReplayTests(unittest.TestCase):
    def test_sessions_use_only_past_taps_and_drop_identifiers(self):
        with tempfile.TemporaryDirectory() as temp:
            folder = Path(temp)
            keys = {c: {"key_center_x": i, "key_center_y": 0} for i, c in enumerate(string.ascii_lowercase)}
            info = {"most_common_key_width": 1, "most_common_key_height": 1}
            (folder / "keyboard_data.json").write_text(json.dumps({"keys_info": keys, "keyboard_info": info}))
            with (folder / "prompt_data.csv").open("w", newline="") as file:
                writer = csv.writer(file)
                writer.writerow(["participant_id", "task_id", "trial_id", "prompt", "prompt_type"])
                writer.writerows([("alice", 1, 0, "ab", "phrase"), ("alice", 1, 1, "cd ef", "phrase"),
                                  ("bob", 1, 0, "gh", "phrase")])
            with (folder / "touch_data.csv").open("w", newline="") as file:
                writer = csv.writer(file)
                writer.writerow(["participant_id", "task_id", "trial_id", "timestamp_ms", "ref_char",
                                 "ref_char_index_in_prompt", "first_frame_touch_x", "first_frame_touch_y"])
                for person, trial, word, times in [
                    ("alice", 0, "ab", [900, 800]), ("alice", 1, "cd ef", [100, 500, 0, 300, 400]),
                    ("bob", 0, "gh", [12, 15])
                ]:
                    for i, letter in enumerate(word):
                        if letter != " ":
                            writer.writerow([person, 1, trial, times[i], letter, i, keys[letter]["key_center_x"], 0])
            original = prepare(folder)["words"]
            self.assertEqual([w["typed"] for w in original], ["ba", "cd", "ef", "gh"])
            self.assertFalse(any("reset" in word for word in original))
            replay = prepare(folder, sessions=True)["words"]
            self.assertEqual([w["typed"] for w in replay], ["cd", "ef", "ba", "gh"])
            self.assertEqual([i for i, w in enumerate(replay) if w.get("reset")], [0, 3])
            self.assertEqual([i for i, w in enumerate(replay) if w.get("overlap")], [0])
            self.assertEqual([w["paces"] for w in replay], [[0, 2], [0, 1], [0, 1], [0, 1]])
            for word in replay:
                self.assertTrue(set(word) <= {"before", "target", "typed", "points", "reset", "overlap", "paces"})


if __name__ == "__main__":
    unittest.main()
