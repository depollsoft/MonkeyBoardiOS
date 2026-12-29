"""Rebuild English.txt from FrequencyWords 2018 and ESDB v2. See Keyboard/Words.md."""
import argparse
import hashlib
import io
from itertools import islice
from pathlib import Path
import re

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("en_full", type=Path, help="FrequencyWords content/2018/en/en_full.txt")
parser.add_argument("esdb", type=Path, help="ESDB size 60 word list exported as in Keyboard/Words.md")
args = parser.parse_args()

source = args.en_full.read_bytes()
if hashlib.sha256(source).hexdigest() != "7fea67ab954e2c01df6c608c9826e594cf36f8823b3243554f88245fb75dc506":
    raise ValueError("Unexpected FrequencyWords en_full.txt")
spelling = args.esdb.read_bytes()
if hashlib.sha256(spelling).hexdigest() != "c62fa48d7acb2ebd8266143763adfc35da654ce3923601691f6a2d34a81f5b11":
    raise ValueError("Unexpected ESDB export")

# The first 50,000 lines of en_full.txt are byte-identical to en_50k.txt.
lines = io.TextIOWrapper(io.BytesIO(source), encoding="utf-8")
# Ignore subtitle markup, clipped words and most two-letter fragments.
short = set("am an as at be by do go he hi if in is it me my no of on or so to up us we oh ok ah ha id ad ex tv pm ai ya eh yo".split())
words = {}
for line in islice(lines, 50_000):
    word, count = line.rsplit(" ", 1)
    if not re.fullmatch("[a-z]{2,24}", word) or (len(word) == 2 and word not in short):
        continue
    if len(set(word)) < 2 or re.search(r"(.)\1\1", word):
        continue
    words[word] = int(count)

# The source splits apostrophes. Restore everyday contractions, retaining ambiguous
# alternatives such as "well" / "we'll" and "its" / "it's" as separate choices.
for word in "I'm I've I'll I'd you're you'll you'd you've we're we'll we'd we've they're they'll they'd they've it's he's she's that's there's what's here's who's how's let's don't can't won't didn't doesn't isn't aren't wasn't weren't wouldn't couldn't shouldn't haven't hasn't hadn't".split():
    bare = word.replace("'", "").lower()
    if bare not in {"ill", "id", "well", "were", "wed", "its", "hell", "shell", "wont", "lets"}:
        words.pop(bare, None)
    words[word] = 800_000 if word in {"I'm", "it's", "don't", "can't", "you're"} else 190_000
for word in "autocorrect autocomplete swipe swiping keyboard keyboards texting emoji podcast screenshot screenshots settings software wifi app apps login laptop email code github terminal bluetooth ios ipad iphone android pixel messaging zoom punctuation".split():
    words[word] = max(words.get(word, 0), 12_000)

base = "".join(word + "\n" for word in sorted(words, key=words.get, reverse=True)).encode()
if hashlib.sha256(base).hexdigest() != "ae66f1f2ff1a83ba2777a56c4c6d2ea9a0f5cc79b23c6e1eb9827e8f91b2b0cb":
    raise ValueError("Original 46,280 English ranks changed")

# Require independent spelling and frequency evidence for the swipe-only tail.
# Don't reintroduce bare contractions removed above (e.g. cant, whats).
eligible = {w for w in spelling.decode().splitlines()
            if re.fullmatch("[a-z]{4,24}", w) and not re.search(r"(.)\1\1", w)}
eligible.difference_update(word.lower().replace("'", "") for word in words)
supplement = []
for line in lines:
    word, count = line.rsplit(" ", 1)
    if int(count) < 20:
        break
    if word in eligible:
        supplement.append((-int(count), word))

output = Path(__file__).resolve().parents[1] / "Keyboard/English.txt"
output.write_bytes(base + "".join(word + "\n" for _, word in sorted(supplement)).encode())
print(f"{len(words):,} original entries + {len(supplement):,} swipe-only entries")
