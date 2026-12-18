"""Prepare English.txt from the FrequencyWords en_50k.txt file. See Keyboard/Words.md."""
from pathlib import Path
import hashlib
import re
import sys

source = Path(sys.argv[1]).read_bytes()
if hashlib.sha256(source).hexdigest() != "5351ff405b1126ef555791dd4d9798a48e3e9a501a9fc481a9da957752cfb458":
    raise ValueError("Unexpected FrequencyWords input")

# Ignore subtitle markup, clipped words and most two-letter fragments.
short = set("am an as at be by do go he hi if in is it me my no of on or so to up us we oh ok ah ha id ad ex tv pm ai ya eh yo".split())
words = {}
for line in source.decode().splitlines():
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

output = Path(__file__).resolve().parents[1] / "Keyboard/English.txt"
output.write_text("".join(word + "\n" for word in sorted(words, key=words.get, reverse=True)))
print(f"{len(words):,} entries")
