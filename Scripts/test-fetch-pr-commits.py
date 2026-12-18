#!/usr/bin/env python3
"""Unit tests for Scripts/fetch-pr-commits.py."""

import importlib.util
import io
import json
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().with_name("fetch-pr-commits.py")
SPEC = importlib.util.spec_from_file_location("fetch_pr_commits", MODULE_PATH)
MODULE = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MODULE)


class FetchPrCommitsTests(unittest.TestCase):
    def test_fetch_commits_paginates_and_keeps_newest(self):
        pages = {
            1: [{"sha": f"{i:040x}", "commit": {"message": f"Commit {i}\n\nBody"}} for i in range(100)],
            2: [{"sha": f"{i:040x}", "commit": {"message": f"Commit {i}"}} for i in range(100, 105)],
        }
        seen_urls = []

        def fake_urlopen(request):
            seen_urls.append(request.full_url)
            page = int(request.full_url.split("page=")[-1])
            return io.BytesIO(json.dumps(pages[page]).encode("utf-8"))

        commits = MODULE.fetch_commits("depollsoft/MonkeyKeyboardiOS", "7", "tok", urlopen=fake_urlopen)
        self.assertEqual(len(seen_urls), 2)
        self.assertEqual(len(commits), 100)
        self.assertEqual(commits[0]["commit"]["message"], "Commit 5\n\nBody")
        self.assertEqual(commits[-1]["commit"]["message"], "Commit 104")
        block = MODULE.env_block(commits, delimiter="DELIM")
        first_line = block.splitlines()[1]
        self.assertTrue(first_line.endswith(" Commit 104"), f"Expected newest commit first, got: {first_line}")

    def test_env_block_is_newest_first(self):
        commits = [
            {"sha": "1111111aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", "commit": {"message": "First\n\nDetails"}},
            {"sha": "2222222bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", "commit": {"message": "Second"}},
        ]
        block = MODULE.env_block(commits, delimiter="DELIM")
        self.assertEqual(
            block,
            "MK_PR_COMMITS<<DELIM\n2222222 Second\n1111111 First\nDELIM\n",
        )


if __name__ == "__main__":
    unittest.main()
