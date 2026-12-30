# English vocabulary and prediction models

The first 46,280 entries of `English.txt` (ranks 0–46,279) are the original English vocabulary. They come from Hermit Dave’s [FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_50k.txt), based on [OpenSubtitles 2018](https://opus.nlpl.eu/legacy/OpenSubtitles-v2018.php). We filtered fragments, restored contractions and added device vocabulary. The original FrequencyWords data and the adapted English list use [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

The next 22,140 entries are for English swipes only. They come from the [English Speller Database (ESDB v2)](https://github.com/en-wl/wordlist/tree/92f7c7b7943e0f51d29a267cb5f402d5ed78f28b), copyright 2000-2026 by Kevin Atkinson. See the [ESDB permission and source notices](../App/Licenses/ESDB.txt), also bundled under Data and Licenses. We used the size 60 American, British and Canadian spellings through variant level 1, excluding abbreviations and special categories. The supplement keeps lowercase ASCII words of 4–24 letters with at least 20 occurrences in the [full FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_full.txt). It excludes triple repeats, existing spellings and contractions stripped of their apostrophes. Higher counts come first, with alphabetical ties.

To rebuild the resource, run these commands from the repository root. The first 50,000 rows of `en_full.txt` match `en_50k.txt`. The script verifies both inputs and the exact bytes of the original ranks before writing. The keyboard uses the bundled file offline.

```bash
data=$(mktemp -d)
curl -fsSL https://raw.githubusercontent.com/hermitdave/FrequencyWords/master/content/2018/en/en_full.txt -o "$data/en_full.txt"
git clone https://github.com/en-wl/wordlist.git "$data/esdb"
(
    cd "$data/esdb"
    git checkout 92f7c7b7943e0f51d29a267cb5f402d5ed78f28b
    python3 combine.py create-db scowl.db
    python3 -m libscowl word-list 60 A,B,Z,C 1 --wo-poses=abbr --categories= > ../esdb-60.txt
)
python3 Scripts/prepare-swipes.py "$data/en_full.txt" "$data/esdb-60.txt"
```

The supplement has separate first/last-letter buckets. Only the original ranks feed tap spelling, completions, prefix prediction and model training. This keeps the original spelling checks and training inputs reproducible as the swipe list grows.

ContextModel.bin is a compact on-device bigram, trigram, and part-of-speech model used to score swipe candidates, completions, autocorrections, and border taps against surrounding words. It combines:

- [SymSpell's English bigram dictionary](https://github.com/wolfgarbe/SymSpell) (MIT license, derived from Google Books Ngrams under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) and SCOWL)
- [Google Books Ngram Frequency v3](https://github.com/orgtre/google-books-ngram-frequency) English and English Fiction 2-grams, 3-grams, 4-grams, and POS-tagged 1-grams ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/))
- English dialogue frequencies computed from [Topical-Chat](https://github.com/alexa/Topical-Chat/tree/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations), copyright Amazon.com, Inc. or its affiliates. The input dataset uses [CDLA-Sharing 1.0](https://github.com/alexa/Topical-Chat/blob/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/DATALICENSE). Only the training split contributes to the model.
- Everyday contractions and conversational phrases defined in `Scripts/prepare-context-model.py`

The keyboard runs offline. The model stores word IDs and quantized scores for 95,000 pairs and 50,000 triples. Each dialogue contributes at most one count per phrase, and a chat phrase needs support from at least six dialogues. The builder discounts high-frequency web boilerplate that lacks support from books or conversations. Pair counts from chat are capped to limit the influence of recurring topics. Triples keep their full conversation counts so common continuations remain distinguishable.

The keyboard mixes probabilities from the previous word and the previous two words. When a triple is missing, the shorter history gets less weight if the longer history already strongly favors other words. With an unknown two-word history the pair keeps its full weight. The lookup merges sorted successors with predecessors of the word after the cursor and keeps only the requested number of results.

Tap correction uses a smaller frequency penalty when a word fits the phrase well. For three-letter misspellings the keyboard can also search for a dropped letter when the surrounding words support the longer spelling. The strip can offer alternatives to valid words and complete a mistyped prefix. Those suggestions alone never authorize automatic replacement.

The prefix index stores every ordered three-letter subsequence of the first four letters. One slip can change the first key and still leave a match. The keyboard verifies each match against the full input before ranking it. With only three taps this lookup requires a single missing letter. For full-word corrections, a touch near an edge gives extra evidence for a neighboring key. The cost of landing squarely on the wrong key is bounded only for immediate QWERTY neighbors within reach on the current layout.

For a two-letter misspelling, the keyboard first finds the direct neighbors close to the actual tap on the active layout. It only commits a unique, common spelling with strong support from the phrase and sentence models. The existing substitution from “im” to “I'm” gives way to “in” only with a tap near N and substantially stronger evidence for the preposition.

During typing, the keyboard can use up to two nearby keys to finish a prefix. If another letter lands before the bar refreshes, the previous suggestion can still be tapped when the original touch evidence holds and the new letters match. An edit or cursor move breaks that continuity.

Space can also decode a word from the tap positions alone. The keyboard compares every spelling of the same length in the original English vocabulary with the actual touches, so “spwxtaxular” can become “spectacular” even with three near misses. Each tap has a cost based on its distance to the letter's key. The curve follows the recorded taps described below, with a wide tail so a single stray finger doesn't rule out a word. The keyboard adds the sentence score to the taps. The best word must lead the next one and beat the chance that the letters were deliberate. It also has to beat any word that only needs a missed or extra letter, which positions cannot measure.

Replacing a valid word takes a much larger lead and taps that nearly hit the new letters. For a boundary tap in running text, the keyboard can lower that lead if the predictor knows the typed word and considers it especially unlikely. For example, it can fix “accompanied by am” to “accompanied by an” when the final tap is near N. A centered M or a plausible “here I am” keeps the original spelling. For misspellings the keyboard searches a little farther and accepts a weaker match only when it clearly leads the other tap candidates. Short dictionary entries treated as possible misspellings keep the original threshold.

A tap on U beside I in “I know thus” gives “this”, while a tap in the middle of U leaves the word alone. “I want yo” stays literal even when Y was hit beside T, because “you” is only missing a letter. The bar still offers “to”. Saved words, words already used nearby and capitalized names keep their spelling. Editing earlier text or losing part of the tap trace turns this off.

Longer words can have more than one slip. A wider automatic correction requires a complete tap trace at the end of the field, a misspelling with no single-edit match or confident split, and an input outside the original spelling vocabulary. The keyboard checks at most eight neighboring key alternatives, with up to two positions changed, or three for words of seven or more letters. Repeated keys and transpositions can also qualify for a longer word if the edit cost is low and the word clearly outranks the next candidate. Close calls and wider guesses without that trace remain manual.

The same first- and last-letter index used for swipes protects less common spellings against weak replacements. When a prefix has at least four letters and few common completions, the bar can offer longer matches from that index. After two letters it can also prioritize a matching content word mentioned nearby. This uses the text around the cursor and the bundled vocabulary. It adds no history or new dictionary entries.

In English the installed keyboard also uses [UILexicon](https://developer.apple.com/documentation/uikit/uilexicon). It contains individual names, ordinary words and shortcuts without source labels. We keep capitalized words of 3–28 characters when the input matches the spelling, ignoring case and apostrophe style. The keyboard can boost one matching name after two letters in a greeting or after manual Shift, or three letters elsewhere. A close miss can earn a suggestion. The name index can restore case on Space when the system rejects the lowercase form. Changing the letters still requires an independent spelling correction. Saved words take priority.

The system spelling dictionary varies between OS versions. For instance, one accepts lowercase “david” while another recommends “David”. The built-in display spellings include twelve common names as a fallback. We screened the first 2,000 English vocabulary entries using the Topical-Chat training split, counting each casing once per conversation after another word. We looked for at least 30 conversations using title case and at least 90% title case among title and lowercase occurrences, then selected personal names with little ambiguity in everyday text.

A repeated or transposed key can also spell a real word (“thank you fro”). With an uninterrupted tap trace, a rare spelling can yield to a very common word when both the phrase and sentence models strongly prefer it. This rule skips competing edits, nearby repetitions, saved spellings and names.

## Misspellings and missing apostrophes

A slip lands on a neighboring key. A misspelling doesn't: “seperately” and “definately” put E and A at opposite ends of the row, so tap distance rules out the right word. `Misspellings.swift` compares how two spellings sound instead. Swapping vowels, doubling a letter, leaving out a silent one or writing a letter that sounds alike costs little. Changing the first letter or a final consonant costs a lot. Each language has its own table of sounds, such as B and V in Spanish or “é”, “er” and “ez” in French.

Candidates come from the system dictionary and the bundled vocabulary. The cost of the spelling is added to the sentence score, and longer words may differ more. The best word has to lead the next one. If a slip explains the same letters, the misspelling needs a clear lead over it, and taps near another key settle the question. English skips words the British dictionary accepts, and names such as “rodgers”. In languages where iOS has no spelling dictionary, the keyboard can't tell a rare word from a mistake and asks for a closer match.

A list of everyday misspellings for each language covers the ones that drop a syllable or a space or sit closer to another word, such as “noone”, “garnicht” and “peice”. Words with a meaning of their own, such as Turkish “tabi”, stay out of it, and so do informal spellings that people choose. Saved words, words already used nearby and names capitalized in the middle of a sentence keep their spelling.

The next word can also settle the previous one. In English, “id go” becomes “I'd go” and “the id card” stays. In other languages the keyboard scores the last word and the next one together, with and without the accent, and makes the change when it is at least 12 times as likely. One-letter words such as Italian “e” and “è” aren't in the language models, so they use votes from the neighboring words, learned from the Tatoeba training sentences. Only words typed without interruption can change, and Delete restores the original.

### Results on real misspellings

We tested on lists of real mistakes: Wikipedia's lists of common misspellings, Wiktionary's misspelling categories, Peter Norvig's collection, GNU Aspell's test set and codespell. None of those lists ship with the app. The English lists were tested without a sentence around the word. In the other languages, each misspelling was placed in a real sentence when we found one. The held-out rows were not used for tuning.

| Set | Misspellings | Corrected before | Corrected now | Wrong before | Wrong now |
| --- | ---: | ---: | ---: | ---: | ---: |
| English, Wikipedia (held out) | 965 | 567 (58.8%) | 771 (79.9%) | 49 | 45 |
| English, Wikipedia (tuning) | 950 | 562 (59.2%) | 771 (81.2%) | 49 | 49 |
| English, Norvig | 618 | 306 (49.5%) | 463 (74.9%) | 36 | 38 |
| English, Aspell | 447 | 132 (29.5%) | 222 (49.7%) | 52 | 59 |
| English, codespell | 2,000 | 1,193 (59.7%) | 1,516 (75.8%) | 67 | 74 |
| 18 other languages (held out) | 4,981 | 3,075 (61.7%) | 3,478 (69.8%) | 606 | 547 |

The largest held-out gains outside English were Italian (62% to 74%), Dutch (47% to 64%) and French (63% to 77%). Some languages have few test cases: 10 or fewer for Greek, Polish, Romanian and Vietnamese, and none for Hebrew.

The cost is a few more changes to text that was already right. Over 113,608 words of ordinary sentences in the 19 other languages, the keyboard changed 1,547 before and 1,564 now. Four in five of those are in the nine languages where the simulator has no spelling dictionary: Arabic, Czech, Greek, Hebrew, Indonesian, Persian, Polish, Romanian and Ukrainian. In 8,293 uncommon words from English chats, changes rose from 911 to 1,049. Most of the new ones fix real misspellings, but some respell a name typed in lowercase. Single slips in the 19 languages stayed level (12,300 to 12,294 of 13,095 on the held-out split).

With every accent left out of the held-out sentences, the next word restored 1,153 more accents and apostrophes, mostly in Vietnamese, French, Italian, Spanish and Portuguese. It wrongly changed 28 of 15,405 words that had none.

## English tap predictions

`EnglishPredictor.bin` is an offline neural word model. It scores a vocabulary of 10,452 English words plus four internal tokens. Its input is up to eight tokens from the current sentence, with markers for the beginning, unknown words, numbers and clause breaks. It can distinguish similar short phrases using earlier words in the sentence. It uses only the live cursor context for each request. It never records typing history or trains on your text.

Short completions and next words mix the neural distribution with the phrase model. Longer prefixes and spelling alternatives also use word frequency, the type of edit and available touch positions. A word can appear as a suggestion even when the scores are too close for Space to choose it. For longer misspellings, the keyboard checks letter counts before searching for two edits. A strong two-edit match can block a weak single-edit replacement. If the predictor is unavailable, the keyboard keeps the original dictionary and phrase ranking. A known following word still uses two-sided phrase scoring when editing existing text.

The network concatenates eight 64-value embeddings, then applies a 384-unit ReLU layer, a 96-unit tanh layer and a vocabulary projection. All weight matrices use signed 8-bit values with a floating-point scale per row. They stay in mapped storage, and clearing the swipe lexicon also releases the predictor. The Swift reader checks the format and uses Accelerate to multiply the weights in small blocks. The app and keyboard extension each bundle a copy of the 2.16 MB file.

Training uses only the Topical-Chat **training** split linked above, the original English vocabulary and hand-written message examples from `Scripts/prepare-context-model.py` and `Scripts/train-english-predictor.py`. The trainer starts with words that occur in at least six training conversations or belong to the first 1,500 lexicon entries. It skips filtered terms and broken contraction stems. It adds “a”, “I”, supported contractions, and ambiguous spellings such as “wed” and “we’d” with separate IDs. The trainer and keyboard keep names with non-ASCII letters and whole addresses as unknown tokens. A period before a capital starts a new sentence in unspaced prose such as “Thanks.Now”. The tokenizer preserves explicit addresses and URLs as single units. The scripts keep the source conversations out of the app. The examples help with short messages such as “I’ll be home” that are less common in conversations about articles.

## Rebuild the phrase model

Run these commands in Bash from the repository root. Keep the source files outside the app. The checked-in binary is sufficient for ordinary builds.

```bash
data=$(mktemp -d)
books=https://raw.githubusercontent.com/orgtre/google-books-ngram-frequency/e20471c15a758be3362b16d07870b34df4f7ccc3/ngrams
symspell=https://raw.githubusercontent.com/wolfgarbe/SymSpell/91fe939e9c1259813ee817e95239629c5badf8ec/SymSpell
chat=https://raw.githubusercontent.com/alexa/Topical-Chat/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations
curl -fsSL "$symspell/frequency_bigramdictionary_en_243_342.txt" -o "$data/symspell_bigrams.txt"
curl -fsSL "$books/more/english/1grams_english_1b_with_pos.csv" -o "$data/1grams_pos.csv"
for file in {2,3,4}grams_{english,english-fiction}.csv; do
    curl -fsSL "$books/$file" -o "$data/$file"
done
curl -fsSL "$chat/train.json" -o "$data/train.json"
python3 Scripts/prepare-context-model.py --data-dir "$data"
```

## Rebuild the word predictor

Ordinary builds use the bundled weights. To retrain, use `train.json` from the commands above. The trainer checks the SHA-256 of the input before parsing it. The reference build used Python 3.9.6 on Apple silicon, four CPU threads, a fixed seed and deterministic PyTorch operations. Different hardware and library versions can change the weights. The optional `--device mps` flag is useful for experiments. Evaluate any new file before replacing the bundled weights.

```bash
python3 -m venv "$data/training"
"$data/training/bin/python3" -m pip install numpy==1.26.4 torch==2.7.1
"$data/training/bin/python3" -m doctest Scripts/train-english-predictor.py
"$data/training/bin/python3" Scripts/train-english-predictor.py "$data/train.json" \
    --output "$data/EnglishPredictor.bin"
shasum -a 256 "$data/EnglishPredictor.bin" Keyboard/EnglishPredictor.bin
```

## Measure prediction quality

Run the same harness against the checkout and an earlier commit on a Mac with Xcode. Each Mac Catalyst build uses its own keyboard sources and bundled models. With no file, the script runs every word in [50 original messages](../Tests/TypingMessages.txt) with `--varied --taps --progressive`. These messages are a quick offline development check.

```bash
Scripts/benchmark-predictions.sh --revision f936ce0
Scripts/benchmark-predictions.sh
```

### Contact names

Use `--contacts` with a message file or conversation split to supply the same 132 synthetic entries on every run. The harness never opens Contacts. [These 50 original messages](../Tests/TypingWithNames.txt) mix names, lowercase uses of the same words and ordinary conversation.

```bash
Scripts/benchmark-predictions.sh --revision e1bc0e3 Tests/TypingWithNames.txt --contacts --varied --taps --progressive
Scripts/benchmark-predictions.sh Tests/TypingWithNames.txt --contacts --varied --taps --progressive
```

The additional probes keep the original case for scoring and type lowercase. A mid-sentence token matching a supplied name exactly counts as a name. This is an approximation in unlabelled conversation data. We check both strip slots for the full name, an unfinished three-letter prefix and a single slip from an independent edit stream. We also count how often Space supplies the correct case, respells the name or changes a lowercase word that matches a name. Revisions without name support get the same probes.

On Xcode 27.3 the mixed sample went from 17 to 26 of 26 correctly cased full names in the strip, 0 to 22 of 25 after three letters and 8 to 16 of 24 after a slip. Space restored 19 names, up from 17, and stopped respelling “Noor” as “nor”. Both versions left all ten lowercase uses unchanged. These are development examples.

### Conversation samples

Use `valid_freq` to choose weights. Reserve the test files for comparing the finished changes. The pinned [Topical-Chat](https://github.com/alexa/Topical-Chat/tree/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations) files stay outside the project.

```bash
data=$(mktemp -d)
chat=https://raw.githubusercontent.com/alexa/Topical-Chat/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations
for split in valid_freq test_freq test_rare; do
    curl -fsSL "$chat/$split.json" -o "$data/$split.json"
done
Scripts/benchmark-predictions.sh --revision f936ce0 "$data/valid_freq.json" --varied --taps --progressive
Scripts/benchmark-predictions.sh "$data/valid_freq.json" --varied --taps --progressive --show-misses
```

The runner takes every twentieth eligible word in conversation ID order. It uses the original text before each word, lowercased, without any following words, personal entries or learned phrases. It samples words after spaces. The common set is the keyboard’s spelling dictionary built from the first 12,000 entries of English.txt. By default it drops apostrophes or simulates a swap, horizontal neighbor or omission. It also compares clean four-letter prefixes to the same prefixes with taps three and four swapped. It requires six or more letters in the target and skips identical swaps and apostrophes in the first four characters.

- `--varied` also samples message openings. It swaps any adjacent pair in the four-letter comparison. A separate probe edits the first four letters with a swap, omission, repeat, adjacent-key substitution or stray adjacent key, so the input has three to five taps. The same five error types are tested on complete common words of three or more letters, with omissions starting at four letters. For contractions the error is a missing apostrophe. Common words with at least six letters and no apostrophe also get two slips separated by at least one unchanged letter. Independent random streams keep the samples repeatable. Compare revisions with the same flags and vocabulary.
- `--taps` supplies simulated QWERTY positions for alphabetic input. Each point is jittered up to a third of a key in each direction around the *typed* key for the original probes. Offsets depend only on the sample position. With both `--varied` and `--taps`, an additional two-letter probe moves one tap 51–66% of the way from its intended center to a randomly chosen neighboring center. That neighbor supplies the typed letter. This probe has its own counts and leaves the original single-slip sample unchanged.
- `--progressive` tests each unfinished prefix of words with at least two letters and at most 24 characters. Potential savings assume the intended word is accepted the first time it appears after at least one tap. The completion inserts a trailing space, so accepting it costs one tap in place of Space. The denominator is the full spelling plus one space per eligible word. This upper bound ignores the time spent looking at the bar.
- `--show-changes` lists changes to unmodified words. Some are genuine errors in the source, such as missing apostrophes. `--show-misses` lists the inputs and alternatives for missed automatic corrections, failed prefix repairs and difficult two-slip cases.

### Replay recorded phone taps

[Google Research’s Tap Typing with Touch Sensing Images dataset](https://github.com/google-research-datasets/tap-typing-with-touch-sensing-images/tree/b7a6d7fb3d2ce9f8d5bb24ec492a720636da7bd4) ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)) includes aligned touch locations from 16 people copying prompts on a Pixel 6 Pro. See Lertvittayakumjorn et al., [Can Capacitive Touch Images Enhance Mobile Keyboard Decoding?](https://doi.org/10.1145/3654777.3676420) (UIST 2024). Download the data once, then prepare the replay locally.

```bash
data=$(mktemp -d)
study=https://raw.githubusercontent.com/google-research-datasets/tap-typing-with-touch-sensing-images/b7a6d7fb3d2ce9f8d5bb24ec492a720636da7bd4
for file in keyboard_data.json prompt_data.csv touch_data.csv; do
    curl -fsSL "$study/$file" -o "$data/$file"
done
python3 Scripts/prepare-typing-replay.py "$data" > "$data/replay.json"
Scripts/benchmark-predictions.sh --revision f936ce0 "$data/replay.json" --recorded
Scripts/benchmark-predictions.sh "$data/replay.json" --recorded
```

The converter uses only English phrase trials. For each intended letter it takes the first aligned tap, including attempts later deleted, skips incomplete words and restores time order. The nearest letter center in key-width and row-height units supplies the input. The converter discards participant IDs and leaves out the study’s language scores. The engine receives those letters, the recorded coordinates, the study layout and the correct preceding text. The target is used only for segmentation and scoring. All complete words count regardless of vocabulary. The replay isolates letter errors within known word boundaries. It cannot model missing spaces, unaligned extra taps, actual iOS hit testing or errors carried over from earlier words.

The prompts repeat only 80 phrases. To try the same finger errors on more varied text, add `--conversations`. It applies tap offsets drawn at random from the study to every twentieth word of a Topical-Chat split, with the nearest key supplying each letter. Offsets are measured from the letter each tap was aligned to. It leaves out offsets of more than about 1.2 keys, which are usually alignment errors, and words with apostrophes. The result has near misses and correct words in realistic proportions. It has no missed or extra taps.

```bash
python3 Scripts/prepare-typing-replay.py "$data" --conversations path/to/test_freq.json > "$data/near-misses.json"
Scripts/benchmark-predictions.sh "$data/near-misses.json" --recorded
```

### Reading the results

A correction counts as recovered only if pressing Space would produce the intended word. A wrong replacement and a decision to keep the input are counted separately. Changing only the case of a misspelling still counts as wrong. Changes to clean words ignore case. The strip is scored independently, with three slots for next words and two beside the literal spelling for completions and corrections. The first result measures ranking within those two slots. Recorded four-tap completion requires a word with more than four letters.

Compare timings on the same idle Mac and OS version. Median and p95 cover synchronous suggestion and correction calls after dropping the first call, excluding cursor extraction, the display delay and UIKit rendering. System dictionary results and timing can vary by OS. The keyboard tests separately exercise field restrictions, letter case, delayed corrections, accepting a suggestion while typing and undo.

### Calibrating tap positions

The keyboard keeps a horizontal and vertical average on each half of the active letter layout. When a letter appears twice on a split keyboard, the nearest copy supplies the reference center. Space updates the averages only after the host accepts an eligible, completely tapped word. It uses the spelling inserted by the keyboard, skips edits that change the length or introduce nonletters, and ignores observations more than 0.75 key pitches from the inferred center. Delete immediately after correction restores the previous estimates. Neither tap coordinates nor time intervals go to disk.

For each side, 16 centered observations shrink the initial estimate toward zero. After 150 accepted taps on that side, each new sample replaces 1/150 of its accumulated weight. The adjustment is limited to 0.28 of the key spacing on each axis. Changing the field, conversation, language or letter geometry resets calibration. The keyboard can use it after 16 usable taps across both sides. It only takes effect when the existing correction would leave the spelling alone. A valid word needs a close boundary tap and a clear lead over the literal spelling. The suggestion bar can offer a less certain match for an explicit tap.

For a direct tap, the interval from the preceding finger landing influences only that second pass. A gap below 120 ms multiplies the squared distance by 0.8. A gap of at least 300 ms multiplies it by 1.2. The first tap, missing data and out-of-order landings get the ordinary weight. The model also gives more weight to vertical distance because the study's vertical scatter is smaller when measured in row heights.

To replay the same completed words in chronological order, use the study files above. This command groups by participant, marks reset boundaries and records only three pace categories. The replay never supplies the target to the calibrator. An overlapping word is scored but cannot teach the next word. Replaying without `--sessions` preserves the old independent-word protocol. Resampling with `--conversations` cannot provide real timing or individual sessions.

```bash
python3 Scripts/prepare-typing-replay.py "$data" --sessions > "$data/sessions.json"
Scripts/benchmark-predictions.sh --revision 70e63bf "$data/sessions.json" --recorded
Scripts/benchmark-predictions.sh "$data/sessions.json" --recorded --no-timing
Scripts/benchmark-predictions.sh "$data/sessions.json" --recorded
Scripts/benchmark-predictions.sh --cold
```

The normal correction benchmark includes Space after a suggestion has been scored. The keyboard can reuse the latest decision while the cursor context, layout, dictionary generation, calibration and taps match. `--cold` clears this one decision before each timed correction. It leaves the system dictionary and the language models warm. Neither timing includes drawing the keyboard or communicating with the host.

#### English results against `70e63bf`

On the 50 development messages with simulated taps, Space corrected **74/117** two-slip errors, up from **36/117**, with eight wrong replacements in each run. Space now accepts more of the existing two-edit candidates when there is no competing single edit or split. This fallback requires at least six letters in both the typed token and the candidate. More expensive edits need a five-point score lead. A pair of substitutions still needs physical evidence at key boundaries. The 307 single slips, 424 unmodified words and 65 two-letter boundary slips had unchanged correction counts.

The recorded replay used the same 6,704 complete words for every comparison. `--sessions` starts a fresh estimate for each of the 16 participants, then simulates continuous typing across that person's prompts. One overlapping word was not used to update the estimate. Each completed word is treated as if followed by Space. A real message may end before the keyboard has enough taps to adapt.

| Recorded phone taps | Base | New, timing off | New, timing on |
| --- | ---: | ---: | ---: |
| Fixed on Space out of 1,343 mistakes | 1,188 | 1,263 | 1,264 |
| Wrong replacements | 15 | 15 | 15 |
| Unmodified words changed out of 5,361 | 0 | 0 | 0 |
| Right correction in either suggestion slot | 1,285 | 1,324 | 1,324 |
| Completion after four taps out of 2,536 | 1,796 | 1,770 | 1,770 |
| Potential taps saved out of 35,698 | 13,564 | 13,420 | 13,422 |

Every participant had at least one more correction, with gains ranging from one to fourteen. Timing by itself changed the count by one. These results support testing position calibration on an iPhone. They give little evidence about the value of the timing weights. The trade-off was 26 fewer completions after four taps and a 0.40 percentage point drop in potential taps saved. A short alternative can take the slot that would otherwise show an unfinished longer word.

We used ten participants for the first calibration comparisons and checked the remaining six separately. We also inspected the combined results during later iterations, including a regression where skipping system guesses turned an uncommon word into a frequent neighbor. Treat this as a development replay. The prompts repeat across participants, the study hardware differs from an iPhone, and its recordings have no split layout. Without any session boundaries the old replay format reached 1,188 fixes and 1,293 suggestions, with 15 wrong replacements. It cannot measure individual calibration.

On the Mac with Xcode 27.3, we interleaved three runs each of the original, the new version and the new version with preview reuse disabled. These are medians of the three per-run p95 measurements on the same 50 messages, in milliseconds.

| Engine operation | Base | New | New with `--cold` |
| --- | ---: | ---: | ---: |
| Correction, 912 calls per run | 2.684 | 0.184 | 2.284 |
| Suggestions, 2,574 calls per run | 15.300 | 12.963 | 12.846 |

When a long misspelling has a plausible structural repair in the local vocabulary, the keyboard can skip asking iOS to enumerate spelling guesses. It still checks that iOS rejects both the lowercase and capitalized spellings. Substitution rivals keep the full system search available. The Mac command-line environment logs failures to contact the personal dictionary service, which the benchmark script filters for both builds.

We also ran both Topical-Chat evaluation splits with `--contacts --varied --taps --progressive`. These simulated errors exercise the structural edits and the dictionary path. They have no personal calibration or timing. We checked several candidates on these splits. Treat these results as a regression comparison.

| Both conversation splits | Base | New |
| --- | ---: | ---: |
| Two slips fixed out of 3,858 | 1,780 | 2,814 |
| Wrong two-slip replacements | 134 | 125 |
| Single slips fixed out of 15,263 | 13,420 | 13,424 |
| Wrong single-slip replacements | 87 | 87 |
| Unmodified tokens changed out of 22,667 | 124 | 123 |
| Next word in the strip out of 22,667 | 9,088 | 9,088 |
| Potential taps saved out of 113,477 | 56,052 | 56,034 |

The name fixture still showed the correct spelling for all 26 complete names. On the larger conversation sample, one fewer mistyped name appeared in the strip (38 of 73).

After integrating the overlapping-tap changes from #116, we replayed the same English recordings against `6e55cd6`. The baseline now showed 1,286 correct suggestions. Recovery and wrong replacement counts were unchanged from the earlier comparison. The integrated branch still recovered 1,264 mistakes and showed 1,324 correct suggestions. The median correction p95 over three paired Mac runs was 2.269 ms with `--cold` and 0.183 ms with a matching preview.

### Adaptive tap correction in all language packs

All 20 languages use the same in-memory calibration, timing categories, preview validation and undo behavior. The non-English decoder maps each spelling through the active keyboard alphabet, including Turkish case, Cyrillic, Greek and right-to-left scripts. An accented letter normally uses its base key. A dedicated key such as Spanish ñ remains distinct from n. Spellings that cannot be aligned one letter per tap, including multi-key ligatures, are skipped for calibration. Even languages with identical letter layouts start fresh on a switch.

The usual language-specific correction, including diacritics and German capitalization, gets the first choice. If it leaves the word alone, the adjusted positions can support a different key at a boundary. Replacing a valid word this way requires positive evidence from the phrase model. Another common spelling that uses the same keys blocks the replacement, so tap position alone cannot choose between tones. Recovering two structural edits uses the same vocabulary scan as the existing substitution search. To avoid changing an inflection, the edits must have at least one unchanged key between them, or two for higher-cost edits. The winner must beat the runner-up by more than five points. The repair requires a matching, complete tap trace at the end of the text. Saved words, unfinished prefixes and competing single edits are excluded from this fallback.

#### Reproducing the multilingual tap comparison

Use the Tatoeba split directory described below. The existing benchmark without `--tap-sessions` still evaluates single slips, accents, completion, prediction and swipes. The session mode uses deterministic simulated taps. It resets after each 12 sentences and alternates the horizontal offset on each side between inward and outward by 0.18 key widths. It samples intervals from 60 to 360 ms, with more horizontal noise below 120 ms. The scorer assigns the nearest key and retains accents on a hit. Only the result of pressing Space on this stream updates calibration. Separate probes introduce an edit in each half of a common word of at least six letters and never update calibration.

```bash
Scripts/benchmark-multilingual.sh --revision 70e63bf all "$SPLITS" --split test --max-sentences 350 --tap-sessions
Scripts/benchmark-multilingual.sh all "$SPLITS" --split test --max-sentences 350 --tap-sessions
Scripts/benchmark-multilingual.sh all "$SPLITS" --split test --max-sentences 350 --tap-sessions --no-timing
```

We started on development sentences, then examined the first 350 test sentences per language and a separate window of 200 (lines 351 through 550). We used examples from both windows to tighten the rules for ambiguous tones, inflections and valid words. These comparisons measure regressions. The table uses the first window. Counts include uncommon words in the tap stream. A clean change means the spelling changed on a token that already matched the source. It can include intended restoration of accents and existing source errors. These are simulations using each language's vocabulary and layout. Only the English replay above uses recorded timing.

| Language | Near-key fixes before → after / cases | Two-slip fixes before → after / cases |
| --- | ---: | ---: |
| Spanish | 459 → 460 / 499 | 282 → 427 / 561 |
| French | 469 → 471 / 519 | 271 → 376 / 491 |
| German | 471 → 477 / 538 | 216 → 339 / 473 |
| Portuguese | 444 → 446 / 475 | 214 → 344 / 453 |
| Italian | 414 → 419 / 451 | 233 → 394 / 493 |
| Russian | 463 → 464 / 526 | 207 → 345 / 481 |
| Arabic | 285 → 288 / 399 | 10 → 74 / 173 |
| Turkish | 396 → 397 / 456 | 175 → 253 / 437 |
| Indonesian | 434 → 440 / 479 | 56 → 491 / 648 |
| Vietnamese | 380 → 380 / 494 | 10 → 14 / 27 |
| Dutch | 464 → 472 / 502 | 193 → 311 / 413 |
| Polish | 370 → 373 / 438 | 43 → 307 / 479 |
| Persian | 416 → 419 / 494 | 10 → 81 / 146 |
| Ukrainian | 360 → 360 / 419 | 31 → 231 / 313 |
| Swedish | 356 → 361 / 403 | 132 → 211 / 284 |
| Hebrew | 294 → 296 / 367 | 8 → 43 / 89 |
| Greek | 354 → 354 / 384 | 38 → 254 / 405 |
| Czech | 317 → 320 / 379 | 6 → 161 / 302 |
| Romanian | 386 → 388 / 433 | 40 → 221 / 424 |

Across 19 language packs and 350 sentences each, every language recovered more two-slip cases. The total rose from 2,175 to 4,877 of 7,092 (30.67% → 68.77%). Near-key fixes rose from 7,532 to 7,585 of 8,655. Wrong replacements stayed at 439 for two slips and 452 for near misses. The same count of clean words changed in both builds (378 of 31,236). Disabling timing gave 7,584 near-key fixes, compared with 7,585 with timing enabled. The English replay gained one fix from timing. The evidence for timing alone is weak.

The next 200 sentences per language had 2,701 two-slip recoveries out of 3,918, up from 1,261. Near-key recovery rose from 4,225 to 4,246 out of 4,853. Wrong replacements stayed at 252 and 263 respectively. Both engines changed 209 of 17,376 clean words. To reproduce that window, copy lines 351 through 550 of each test file to a new split directory with the same structure, then use the same commands with that directory and a limit of 200.

The original benchmark on the first 100 test sentences per language showed no changes to reported single-slip, accent, clean-word, completion, prediction or swipe accuracy. It recovered 3,570 of 3,810 single slips and restored accents or case in 2,228 of 2,466 probes.

### Contact size experiment

To try this on an iPhone, add `TAP_CONTACT_SIZE` to **Active Compilation Conditions** for Debug in Xcode and rebuild the practice app or keyboard extension. Leave it unset for the baseline. The experiment is off by default.

On English letter keys, the experiment uses the first direct touch sample at the same point as the tap. It immediately reduces `majorRadius` and `majorRadiusTolerance` to one of three categories. A radius plus tolerance at most 25% of the column pitch counts as small. A radius minus tolerance at least 40% counts as broad. Other readings, invalid measurements and pointer input use the usual model. The category travels with the current word's tap trace. The keyboard saves no measurements or categories and builds no finger or user profile.

In the English same-length word search, a small contact multiplies squared distance by 1.2 and a broad contact by 0.8 before the usual tap cost calculation. This tests whether the point predicts the intended letter more precisely for small contacts. The check that each tap belongs to the typed key still uses the original distance. Hit testing, swipe decoding and edit costs are unchanged.

The phone replay above has no UIKit contact sizes. To isolate the effect, we moved the tap on U in “I know thus” from its center toward I in steps of 2.5% of the pitch, stopping at the boundary. All other letters stayed centered. On Mac Catalyst with Xcode 27.3, Space changed “thus” to “this” at 10 of 21 positions for small contacts, 11 without size information and 14 for broad contacts. All three kept a centered U. Run the synthetic comparison with this command.

```bash
Scripts/ci.sh --unit-catalyst --only-testing KeyboardTests/ContextualPredictionTests/testTapContactSweep
```

Each extra change recovers a slip if the writer meant “this” and introduces an error if they meant “thus”. These thresholds are experimental. We need real iPhone trials with both deliberate taps and slips to judge accuracy. At the time of that experiment, with contact size off, `Scripts/benchmark-predictions.sh` recovered 279 of 307 single slips and changed 0 of 398 known words on the offline messages.

### Reference results for tap typing

All versions ran on an M4 Pro with Xcode 27.3, the same English vocabulary and the same bundled weights. The original build is `f936ce0`. The previous one is [#62](https://github.com/depollsoft/MonkeyBoardiOS/pull/62) (`3ed03f9`). Use the current harness and change `--revision` to repeat either comparison. This round adds decoding from tap positions.

We used the offline messages, `valid_freq` conversations and phone replay for development. The table pools the `test_freq` and `test_rare` evaluations with `--varied --taps --progressive`. Errors in this table are simulated. Each row counts matching trials across both splits. The two-letter probe is separate from the original single-error sample.

| Measure | Trials | Original | Previous | This round |
| --- | ---: | ---: | ---: | ---: |
| Single slips corrected | 15,263 | 13,057 (85.55%) | 13,269 (86.94%) | 13,314 (87.23%) |
| Single slips changed to the wrong word | 15,263 | 97 (0.64%) | 75 (0.49%) | 78 (0.51%) |
| Intended correction in the strip | 15,263 | 15,024 (98.43%) | 15,043 (98.56%) | 15,041 (98.55%) |
| Two-letter boundary slips corrected | 3,601 | 0 (0.00%) | 1,639 (45.52%) | 2,687 (74.62%) |
| Two-letter slips changed to the wrong word | 3,601 | 57 (1.58%) | 40 (1.11%) | 41 (1.14%) |
| Intended two-letter word in the strip | 3,601 | 1,116 (30.99%) | 3,227 (89.61%) | 3,262 (90.59%) |
| Two slips corrected | 3,858 | 2 (0.05%) | 1,365 (35.38%) | 1,387 (35.95%) |
| Intended word shown after two slips | 3,858 | 3,763 (97.54%) | 3,775 (97.85%) | 3,775 (97.85%) |
| Two slips changed to the wrong word | 3,858 | 101 (2.62%) | 102 (2.64%) | 108 (2.80%) |
| Unmodified common words changed | 19,931 | 3 (0.02%) | 3 (0.02%) | 3 (0.02%) |
| Unmodified uncommon words changed | 2,736 | 116 (4.24%) | 113 (4.13%) | 115 (4.20%) |
| Next word shown | 22,667 | 9,010 (39.75%) | 9,088 (40.09%) | 9,088 (40.09%) |
| Completion after one letter | 21,211 | 13,521 (63.75%) | 13,536 (63.82%) | 13,536 (63.82%) |
| Completion after two letters | 17,539 | 13,639 (77.76%) | 13,662 (77.89%) | 13,659 (77.88%) |
| Completion after three letters | 12,770 | 11,042 (86.47%) | 11,047 (86.51%) | 11,046 (86.50%) |
| Completion after four letters | 4,510 | 3,813 (84.55%) | 3,826 (84.83%) | 3,826 (84.83%) |
| Completion after a swap in four letters | 4,510 | 3,666 (81.29%) | 3,665 (81.26%) | 3,665 (81.26%) |
| Varied prefix errors, first choice | 4,701 | 2,145 (45.63%) | 2,560 (54.46%) | 2,548 (54.20%) |
| Varied prefix errors, either choice | 4,701 | 2,940 (62.54%) | 3,564 (75.81%) | 3,564 (75.81%) |
| Dropped letter in prefix, either choice | 962 | 187 (19.44%) | 561 (58.32%) | 561 (58.32%) |
| Potential taps saved on clean words | 113,477 | 55,888 (49.25%) | 56,083 (49.42%) | 56,080 (49.42%) |

These simulated errors mostly put a tap well inside the wrong key, or add and remove taps, so tap positions say little about them. Two-letter boundary slips are the exception and gained the most. Wrong replacements rose by three on single slips and six on double slips. After two letters the intended word is first 39 fewer times out of 17,539, because the bar shows the correction Space would make before a completion.

#### Near misses in conversations

These are the same two splits with recorded tap offsets, prepared with `--conversations`. The weights and thresholds were fixed before the final run. An earlier candidate was also measured on these splits, and its extra wrong replacements on single slips led to the rule about missed letters. We tuned that rule on `valid_freq`. Code review later extended it to first words, valid words and two-letter input and corrected how offsets are measured, so both builds were rerun. The offsets come from the study that shaped the tap costs, so the errors resemble the development data even though the text does not.

| Measure | Trials | Previous | This round |
| --- | ---: | ---: | ---: |
| Errors corrected on Space | 4,948 | 3,695 (74.68%) | 4,389 (88.70%) |
| Wrong replacements | 4,948 | 77 (1.56%) | 60 (1.21%) |
| Intended correction in the strip | 4,948 | 4,426 (89.45%) | 4,644 (93.86%) |
| Correct spellings changed | 17,227 | 79 (0.46%) | 84 (0.49%) |
| Unlisted words changed | 2,036 | 537 (26.38%) | 549 (26.96%) |

The last row is a separate stress test of every word of three or more letters missing from the original English vocabulary, up to twice each, when the taps produced it exactly. Many are misspellings in the source, such as “accomodate”. The rest are names and slang typed in lowercase.

Neither benchmark drops a letter from a three-letter word, where the two remaining letters can look like a near miss. We checked that on 9,497 such inputs from `valid_freq`. Correct fixes stayed at 632. Wrong replacements rose from 84 to 157. For example, “the” typed as “ge” can become “he”.

#### Recorded phone taps

The replay includes 6,704 complete words and skips 144 with missing taps. The same 80 prompts were typed by multiple participants. These are repeated typing attempts under controlled conditions. The counts below describe the replay and cannot establish a person's typing speed or the rate of corrections on a live iPhone.

| Measure | Trials | Original | Previous | This round |
| --- | ---: | ---: | ---: | ---: |
| Errors corrected on Space | 1,343 | 852 | 987 | 1,183 |
| Wrong replacements | 1,343 | 20 | 19 | 13 |
| Correct spellings changed | 5,361 | 0 | 0 | 0 |
| Intended correction in the strip | 1,343 | 1,109 | 1,198 | 1,285 |
| Intended completion after four taps | 2,536 | 1,739 | 1,802 | 1,796 |
| Same measure with an error in those four taps | 382 | 174 | 238 | 233 |
| Potential taps saved | 35,698 | 13,202 | 13,608 | 13,599 |

#### Timing

We alternated builds for three runs each on the 50 offline messages with simulated taps. Each run timed 2,574 suggestion calls and 912 correction calls after warm-up. The table reports the median of each set of three measurements on the Mac.

| Engine call | Previous median | This round median | Previous p95 | This round p95 |
| --- | ---: | ---: | ---: | ---: |
| Suggestions | 311 µs | 319 µs | 14.15 ms | 14.14 ms |
| Correction | 25 µs | 169 µs | 2.53 ms | 2.56 ms |

### English tap accuracy compared with `1f74225`

We tuned on the independent-word phone replay, offline messages and recorded offsets applied to Topical-Chat `valid_freq`. We also checked the changes on `test_freq` using the same offset source. The table counts automatic corrections on Space. The last column counts changes among words already matching the prompt, ignoring case.

| Input | Typos | Recovered before → after | Wrong replacements before → after | Clean changes before → after |
| --- | ---: | ---: | ---: | ---: |
| Phone replay | 1,343 | 1,207 → 1,220 | 15 → 15 | 0 → 0 of 5,361 |
| Offsets on `valid_freq` | 2,481 | 2,268 → 2,278 | 29 → 27 | 60 → 60 of 8,705 |
| Offsets on `test_freq` | 2,487 | 2,237 → 2,254 | 31 → 30 | 36 → 36 of 8,635 |

The phone replay showed the desired correction in the strip for 1,296 of 1,343 typos, up from 1,294. Some stronger corrections displaced longer completions. On each of the three sets the intended word appeared one fewer time in the two suggestion slots after four taps. On the phone replay its first-slot count went from 1,368 to 1,357 of 2,536. The 50 offline messages kept all 424 clean words, recovered the same 282 of 307 single slips and improved from 72 to 75 of 117 double slips.

## Swipe gesture model

The English `SwipeModel.bin` is 721,748 bytes. Its MKS3 format stores half-precision weights and the spacing between input frames for each layer. The loader converts the weights to 32-bit floats once, using about 1.38 MiB for parameters. It also accepts the original MKS1 and multilingual MKS2 formats. The app, extension and tests share the same Swift implementation. It runs locally with Accelerate. The lexicon loads the weights during warm-up and can release them with the word predictor under memory pressure. Geometry and the phrase model still work when the gesture model is unavailable.

The decoder maps a stroke onto ten columns and three rows. It samples 48 evenly spaced positions along the path. At each position it measures proximity to each key, position, movement, relative sampling density and average step length. The empty split gap compresses to a single column for the model, so several successive touches can have similar coordinates. The model uses neutral density on that layout. The geometric scorer still compares routes through both copies of G and V.

Eight 128-channel convolutional layers and a final projection predict letters or a blank at each position. Each layer reads three frames. Their spacing follows 1, 2, 4, 8 frames twice, so the model can compare distant turns. Layers after the first add their output back to the input to preserve local evidence. A first pass uses the odds that each letter appears anywhere on the path to shortlist up to 18 words, including words from the personal dictionary. A likely final letter can recover a key passed before lifting. Candidates still have to pass the geometric checks. Connectionist temporal classification (CTC) sums the probabilities of alignments that spell each shortlisted word in order. Adjacent repeated letters use a single key. Very close matches to a template reduce the influence of the learned scores.

With the English gesture model loaded, the decoder searches a wider area around both endpoints and gives less weight to the lift-off position than the starting point. As the best geometric fit worsens, the alignment contributes more to the decision. When samples are evenly spaced they reveal little about pauses. In that case the decoder gives extra weight to the endpoints, measuring sample spacing before compressing the split gap. The decoder ranks the original and personal words first. It skips the supplemental buckets if a template closely fits the stroke, the winner has at most three characters, or the winner is among the first 2,000 entries. Otherwise, supplemental words can compete with an extra 0.40 cost. If the gesture model has been released under memory pressure, the keyboard uses the original and personal words alone.

When the field allows correction, nearby words help rank the candidates. For a close decision with left context only, the English word predictor can use up to eight tokens in the current sentence. An exact template still gets a contextual comparison when a preceding word is available, since “to” and “too” trace the same path. The predictor contributes less at a sentence opening. Its contribution is bounded, so the decoder skips it when the leading candidate cannot change. Without context, it uses stored word frequencies without reading any surrounding text. No stroke, prediction history or host text is saved by the decoder.

### Rebuild the gesture model

Training uses only the first collection's [FUTO training split](https://huggingface.co/datasets/futo-org/swipe.futo.org/tree/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566) ([MIT](https://huggingface.co/datasets/futo-org/swipe.futo.org/blob/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566/LICENSE), copyright © 2025 FUTO) and synthetic gestures through the original English vocabulary. The trainer verifies the input checksum, uses 907,535 recorded strokes and adds 185,120 examples with varied aim, corner cutting, lift-off motion and split gaps. Training runs for 14 epochs with random changes to scale, position, local drift and sampling density. After the first epoch, strokes with a CTC loss of 18 or more are excluded from the gradient for that batch. The trainer averages the weights and normalization statistics over time. The exporter then folds batch normalization into each convolution. Only the exported model is bundled. No training data or Python dependencies are needed to build the app.

Run from the repository root. The download is about 5.16 GB. The reference run used Python 3.9.6 on an M4 Pro with the Metal backend. Use `--device cpu` on a Mac without Metal. Hardware and library versions can affect the result. Evaluate a new model before replacing the checked-in file.

```bash
data=$(mktemp -d)
base=https://huggingface.co/datasets/futo-org/swipe.futo.org/resolve/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566
curl -fsSL "$base/train.jsonl" -o "$data/train.jsonl"
python3 -m venv "$data/training"
"$data/training/bin/python3" -m pip install numpy==1.26.4 torch==2.7.1
"$data/training/bin/python3" Scripts/train-swipe-model.py "$data/train.jsonl" \
    --device mps --output "$data/SwipeModel.bin"
shasum -a 256 "$data/SwipeModel.bin" Keyboard/SwipeModel.bin
```

## Measure swipe recognition

`Scripts/benchmark-swipes.sh` builds the Swift decoder with optimization on macOS. With no input file, it traces 20 original messages on two idealized QWERTY keyboards. A centered stroke and three variations on each word exercise aim errors, rounded turns, repeated letters, both copies of G and V and a five-key split gap. The controls are out-and-back movements on individual keys. The XCTest and UI suites cover actual keyboard placements, touch routing, spacing, alternatives and undo.

For a larger offline stress test, run `Scripts/benchmark-swipes.sh --vocabulary`. It takes the first 2,000 English entries and 2,000 more spaced evenly through the remaining original ranks. The swipe supplement does not change the target words or gesture seeds. Each starts a new sentence. Each keyboard gets a centered gesture and two imprecise ones per word. Both synthetic modes use the same words and paths for both revisions. The synthetic examples exercise specific layouts and motion patterns. They should not be read as estimates of human accuracy.

For real gestures use the public [FUTO swipe dataset](https://huggingface.co/datasets/futo-org/swipe.futo.org) (MIT). Download only the sets you want to replay. Keep the recordings outside the repository. The app does not download data or record gestures.

```bash
data=$(mktemp -d)
base=https://huggingface.co/datasets/futo-org/swipe.futo.org/resolve/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566
curl -fsSL "$base/dev.jsonl" -o "$data/dev.jsonl"
curl -fsSL "$base/test.jsonl" -o "$data/test.jsonl"
curl -fsSL "$base/swipe-2/swipe2.jsonl" -o "$data/swipe2.jsonl"
curl -fsSL "$base/swipe-3/swipe3.jsonl" -o "$data/swipe3.jsonl"
curl -fsSL "$base/swipe-4/swipe4.jsonl" -o "$data/swipe4.jsonl"
Scripts/benchmark-swipes.sh --revision d71b8b2 "$data/dev.jsonl"
Scripts/benchmark-swipes.sh "$data/dev.jsonl"
Scripts/benchmark-swipes.sh --no-context "$data/swipe4.jsonl"
```

The main collection uses Wikipedia sentences. For tuning, use `dev` and the informal and random words in `swipe3`. Reserve `test` and the conversational `swipe2` for evaluation. Use `--no-context` on both revisions for `swipe4`, where adjacent words were chosen to be confusable. The later collections include unfiltered input.

- Replay maps normalized coordinates to a continuous ten-column, three-row QWERTY layout. The decoder receives the original sequence of positions. Only the preceding words of a matching prompt are available as context. This assumes a correct prefix and does not simulate errors carrying over between words.
- Matching ignores case and surrounding punctuation, keeps internal apostrophes and skips unsupported characters. Single-letter prompts are controls. All other prompts count, including strokes returning nothing. The overall rate includes unknown words. The length, doubled-letter and layout rates use only the revision's swipe vocabulary, with no personal dictionary.
- Compare median and 95th percentile timings on the same idle Mac. They cover the warm decoder call, excluding file parsing, extracting surrounding words and inserting text. These measurements do not capture gesture activation, device latency or human typing speed.

### English swipe accuracy compared with `1f74225`

Both builds use the same 68,420 vocabulary rows and the same benchmark. We tuned on FUTO development recordings, part of swipe3 and the two synthetic suites. The synthetic messages include repeated variants of the same 20 messages on continuous and split layouts. We used the FUTO test split and swipe2 for the final comparison. These results count all supported prompts of two or more characters, including empty predictions, except for the row explicitly restricted to dictionary words.

| Input | Strokes | First choice before → after | Top three before → after |
| --- | ---: | ---: | ---: |
| Synthetic messages | 888 | 97.64% → 99.21% | 99.55% → 99.77% |
| Synthetic vocabulary | 24,000 | 92.76% → 94.20% | 98.57% → 99.05% |
| FUTO test | 48,401 | 90.31% → 90.78% | 93.79% → 94.25% |
| FUTO test, dictionary words | 46,505 | 93.99% → 94.48% | 97.61% → 98.09% |
| FUTO test, no context | 48,401 | 89.15% → 89.91% | 93.67% → 94.15% |
| Informal (swipe2) | 26,642 | 81.69% → 81.99% | 85.86% → 86.34% |

The new decoder got 881 of 888 synthetic message swipes right on the first try. On FUTO test it got 43,939 first choices right, up by 229. The 1,896 targets outside the vocabulary limit first-choice accuracy on this replay to 96.08% even with perfect ranking. Both builds returned a word for 20 of 1,260 single-letter controls and none of 108 synthetic thumb rolls.

We alternated the two optimized builds three times on the first 5,000 rows of FUTO dev (4,827 scored swipes). The median of the three median decode times rose from 365 to 454 µs on the Mac. The median of the three p95 times rose from 941 to 1,134 µs. These measure decoder calls only.

### Reference results

Both runs used the same vocabulary, an M4 Pro and Xcode 27.3. The baseline was `d71b8b2`. We reserved the recorded sets below until the weights and scoring rules were fixed. The main training, development and test splits have no session IDs in common. We used the two synthetic sets during development. The table counts prompts in the swipe vocabulary, including those with no prediction.

| Input | Strokes | First choice before → after | Top three before → after |
| --- | ---: | ---: | ---: |
| FUTO test | 45,908 | 86.60% → 92.84% | 94.56% → 97.01% |
| FUTO test, no context | 45,908 | 83.29% → 90.56% | 93.33% → 96.44% |
| Informal (swipe2) | 26,004 | 77.79% → 82.13% | 84.55% → 86.75% |
| Confusable (swipe4, no context) | 42,112 | 60.04% → 75.99% | 78.68% → 85.80% |
| Synthetic messages | 888 | 92.57% → 96.62% | 98.99% → 99.55% |
| Synthetic vocabulary | 23,922 | 75.22% → 90.82% | 91.11% → 98.42% |

Including 2,493 out-of-vocabulary prompts on the main test, first-choice accuracy rose from 82.14% to 88.06% with context. The decoder gained 3,314 correct first choices and lost 451. The two versions each returned a word for 20 of 1,260 single-letter prompts and zero of 108 synthetic thumb rolls.

On the main test with context, median and p95 decode times went from 312 and 1,211 µs to 273 and 742 µs. Timing varies with the workload. Without context, median time increased from 178 to 212 µs on the main test and from 238 to 270 µs on the confusable set.

## Twenty-language support & On-Demand Resources

MonkeyBoard ships English directly in both the app and keyboard extension so offline typing works immediately on install. The 19 additional languages are packaged as Apple **On-Demand Resources** (`lang-<code>`, ~2.2 MB each) owned by the host app target and downloaded on demand when selected. Only one active language's lexicon and models stay loaded in memory at a time; switching languages via **Set Up → Languages**, keyboard Settings, or by holding **Space** evicts the previous language's caches before warming up the next one off the main thread.

Supported languages span five scripts (Latin, Cyrillic, Arabic/Persian, Hebrew, and Greek):

- **English (`en`)**: US QWERTY (10/9/7), bundled directly with all original filenames (`English.txt`, `ContextModel.bin`, `EnglishPredictor.bin`, `SwipeModel.bin`, `Emoji.txt`).
- **Spanish (`es`)**: QWERTY + Ñ (10/10/7), accent restoration, inverted `¿` and `¡`.
- **French (`fr`)**: AZERTY (10/10/7 with `'`), accent and elision restoration, guillemets.
- **German (`de`)**: QWERTZ (10/9/7), umlaut and `ß` restoration, automatic German noun capitalization.
- **Portuguese (`pt`)**: QWERTY (10/9/7), tilde, circumflex, acute, and cedilla restoration.
- **Italian (`it`)**: QWERTY (10/9/7), grave/acute accent and elision restoration.
- **Russian (`ru`)**: Cyrillic ЙЦУКЕН (11/11/9, symmetric 6+6 split on Duo), `ё` and `ъ` holds.
- **Arabic (`ar`)**: Arabic RTL (11/11/9, symmetric 6+6 split on Duo), shifted hamza/harakat layer, automatic hamza restoration, Arabic punctuation (`،`, `؛`, `؟`).
- **Turkish (`tr`)**: QWERTY (10/9/7), dotted/dotless `i`/`İ` and `ı`/`I` locale casing, diacritic restoration.
- **Indonesian (`id`)**: QWERTY (10/9/7), full vocabulary, phrase, neural, and swipe models.
- **Vietnamese (`vi`)**: QWERTY (10/9/7), full 6-tone + `ă â ê ô ơ ư đ` contextual restoration and hold pickers.
- **Dutch (`nl`)**: QWERTY (10/9/7), trema/acute hold pickers and full models.
- **Polish (`pl`)**: QWERTY (10/9/7), `ą ć ę ł ń ó ś ź ż` restoration and hold pickers.
- **Persian (`fa`)**: Persian RTL (11/11/9, symmetric 6+6 split on Duo), shifted `آ ژ ئ` / harakat layer, Arabic `ي`/`ك` normalization, alef-madda restoration.
- **Ukrainian (`uk`)**: Cyrillic ЙЦУКЕН (11/11/9, symmetric 6+6 split on Duo), `ї` and `ґ` holds, internal apostrophe words (`п'ять`, `м'ясо`).
- **Swedish (`sv`)**: QWERTY + ÅÄÖ (11/11/7, symmetric 6+6 split on Duo), dedicated `å`, `ä`, `ö` keys.
- **Hebrew (`he`)**: Hebrew RTL (10/10/7, all 22 letters + 5 final sofit letters `ך ם ן ף ץ`), shifted niqqud/geresh/shekel layer.
- **Greek (`el`)**: Greek (9/9/7 on 10-col grid), tonos restoration, `ς` final sigma, `;` question mark handling.
- **Czech (`cs`)**: QWERTZ (10/9/7), `á č ď é ě í ň ó ř š ť ú ů ý ž` restoration and hold pickers.
- **Romanian (`ro`)**: QWERTY (10/9/7), comma-below `ș`/`ț` normalization plus `ă â î` restoration.

On first launch without a saved choice, MonkeyBoard defaults to the first supported language in `Locale.preferredLanguages` (handling legacy codes `in` -> `id` and `iw` -> `he`), falling back to English.

### Multilingual data sources and rebuild scripts

Each additional language uses open-licensed sources kept outside the repository:

- Vocabularies (`Words_<lang>.txt`, 36,000 entries each): [FrequencyWords 2018](https://github.com/hermitdave/FrequencyWords) (CC BY-SA 4.0) combined with corpus normalization (`Scripts/prepare-languages.py`).
- Phrase models (`ContextModel_<lang>.bin`, `MKLM` v1, 55k bigrams + 28k trigrams): [Tatoeba](https://tatoeba.org/) training split (CC BY 2.0 FR), [Google Books Ngram Frequency v3](https://github.com/orgtre/google-books-ngram-frequency) (CC BY 3.0) for `es`, `fr`, `de`, `it`, `ru`, `he`, and [Wikimedia Wikipedia](https://huggingface.co/datasets/wikimedia/wikipedia) (CC BY-SA 4.0) supplements (`Scripts/build-language-context-models.py`).
- Neural word predictors (`Predictor_<lang>.bin`, `MKWP` v2, 7,500 tokens, int8 row-quantized, ~1.14 MB each) and layout-specific CTC swipe models (`SwipeModel_<lang>.bin`, `MKS2`, 8-layer Conv1d, width 64, ~380 KB each): trained on Apple Silicon MPS via `Scripts/train-language-models.py`.
- Localized emoji search (`Emoji_<lang>.txt`): [Unicode CLDR](https://github.com/unicode-org/cldr-json) annotations (Unicode License v3).

Hebrew training removes cantillation and vowel marks while preserving word boundaries. For example, בית־ספר and בֵּית־סֵפֶר both contribute בית and ספר. Rebuild the splits from raw sentences before retraining. The old training text has already lost these boundaries.

To rebuild just Hebrew, set `RAW` to the directory with the original Tatoeba, Wikipedia, FrequencyWords, CLDR and n-gram inputs and `SPLITS` to a fresh output directory. Use the training environment with PyArrow, NumPy and PyTorch installed.

    python3 Scripts/prepare-languages.py --raw-dir "$RAW" --splits-dir "$SPLITS" --langs he
    python3 Scripts/build-language-context-models.py --raw-dir "$RAW" --splits-dir "$SPLITS" --langs he
    python3 Scripts/train-language-models.py --splits-dir "$SPLITS" --langs he
    Scripts/benchmark-multilingual.sh he "$SPLITS" --split test --max-sentences 350

The Hebrew swipe model adds a smooth, eased version of each training gesture with the same keyboard bounds as the decoder. It trained on 527,601 synthetic paths in 10 epochs. Its 378,964-byte on-device format is unchanged. The Hebrew decoder compensates for the preference for shorter key sequences in the gesture model and gives the word predictor more weight for close alternatives. Consecutive repeated letters still count as one key.

The Hebrew reranking weights were chosen on development sentences with five noise seeds. For a direct comparison with the earlier pack, replay the same 1,285 shared held-out sentences in the same order on both revisions. The regular table below uses only the first 350 Hebrew sentences.

| Hebrew first choice / top three | Before (e2001e3) | Revised |
| --- | ---: | ---: |
| Continuous, 1,906 simulated swipes | 94.8% / 98.8% | 95.5% / 99.3% |
| Split, 1,906 simulated swipes | 91.9% / 98.4% | 93.3% / 98.9% |

### Held-out test evaluation across all 19 additional languages

Every language's Tatoeba sentences were hash-split into strictly disjoint `train`, `dev`, and `test` splits before training. Tuning and bug fixes ran only on `dev`. The table below reports final numbers on the held-out `test` split (300 sentences for the first 9 languages, 350 sentences for the next 10) using `Scripts/benchmark-multilingual.sh`.

| Language | Single-slip autocorrect | Diacritic / case restore | Clean words changed | Next-word top-3 (base -> neural) | 1 / 2 / 3-char completions | Swipe cont. (1 / 3) | Swipe split (1 / 3) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Spanish (`es`) | 96.6% (strip 97.8%) | 75.9% (strip 98.9%) | 0.0% (0/1,939) | 27.2% -> 33.7% | 40.6% / 62.7% / 76.3% | 97.4% / 100.0% | 96.9% / 100.0% |
| French (`fr`) | 93.3% (strip 95.0%) | 96.5% (strip 100.0%) | 0.0% (0/2,097) | 26.6% -> 33.8% | 43.8% / 66.5% / 81.5% | 97.9% / 99.7% | 98.9% / 100.0% |
| German (`de`) | 94.4% (strip 97.0%) | 88.6% (strip 90.4%) | 0.0% (0/1,231) | 22.9% -> 35.1% | 47.0% / 63.3% / 79.4% | 98.6% / 100.0% | 99.0% / 100.0% |
| Portuguese (`pt`) | 95.9% (strip 97.6%) | 97.2% (strip 100.0%) | 0.2% (3/1,674) | 23.7% -> 31.7% | 38.6% / 49.5% / 75.8% | 98.9% / 100.0% | 99.5% / 100.0% |
| Italian (`it`) | 95.9% (strip 97.3%) | 89.8% (strip 100.0%) | 0.0% (0/1,609) | 22.3% -> 33.4% | 43.9% / 60.0% / 78.5% | 99.3% / 100.0% | 99.1% / 100.0% |
| Russian (`ru`) | 94.5% (strip 95.7%) | 53.6% (strip 100.0%) | 0.1% (2/1,398) | 22.2% -> 29.5% | 36.7% / 57.9% / 71.5% | 98.5% / 99.8% | 98.5% / 99.8% |
| Arabic (`ar`) | 84.8% (strip 87.6%) | 92.4% (strip 99.8%) | 1.3% (16/1,217) | 17.2% -> 23.7% | 14.2% / 31.4% / 56.7% | 95.6% / 100.0% | 93.8% / 100.0% |
| Turkish (`tr`) | 92.4% (strip 94.8%) | 98.8% (strip 100.0%) | 0.1% (1/1,127) | 22.6% -> 28.6% | 37.2% / 49.3% / 67.3% | 99.2% / 100.0% | 98.1% / 100.0% |
| Indonesian (`id`) | 95.8% (strip 97.3%) | n/a | 0.0% (0/1,719) | 23.8% -> 29.0% | 43.2% / 57.5% / 71.8% | 99.7% / 100.0% | 99.0% / 100.0% |
| Vietnamese (`vi`) | 92.5% (strip 94.1%) | 82.9% (strip 94.0%) | 1.2% (37/3,019) | 33.3% -> 36.0% | 52.0% / 53.1% / 71.2% | 87.2% / 96.9% | 87.0% / 97.2% |
| Dutch (`nl`) | 95.8% (strip 96.8%) | 75.0% (strip 100.0%) | 0.0% (0/2,380) | 27.1% -> 35.4% | 45.7% / 64.1% / 82.8% | 98.7% / 99.9% | 98.8% / 100.0% |
| Polish (`pl`) | 94.3% (strip 95.6%) | 97.1% (strip 100.0%) | 0.0% (0/1,564) | 21.0% -> 30.5% | 32.4% / 51.7% / 65.4% | 98.8% / 100.0% | 98.8% / 100.0% |
| Persian (`fa`) | 90.2% (strip 92.1%) | 88.8% (strip 100.0%) | 0.0% (1/2,457) | 24.6% -> 30.1% | 26.7% / 56.7% / 78.1% | 97.3% / 100.0% | 97.8% / 99.8% |
| Ukrainian (`uk`) | 93.5% (strip 95.1%) | 100.0% (strip 100.0%) | 0.0% (0/1,340) | 22.7% -> 31.0% | 41.2% / 66.6% / 79.5% | 100.0% / 100.0% | 99.8% / 100.0% |
| Swedish (`sv`) | 95.3% (strip 96.9%) | 94.9% (strip 98.9%) | 0.1% (1/1,875) | 30.9% -> 36.1% | 39.8% / 61.6% / 77.1% | 99.5% / 100.0% | 99.7% / 100.0% |
| Hebrew (`he`) | 91.6% (strip 93.1%) | n/a | 0.0% (0/1,570) | 23.8% -> 30.5% | 26.7% / 56.7% / 80.3% | 93.8% / 99.8% | 93.2% / 98.7% |
| Greek (`el`) | 95.6% (strip 96.4%) | 98.0% (strip 100.0%) | 0.4% (7/1,681) | 27.0% -> 32.0% | 40.7% / 61.9% / 73.4% | 98.4% / 100.0% | 98.1% / 100.0% |
| Czech (`cs`) | 93.5% (strip 95.7%) | 96.7% (strip 99.6%) | 0.3% (5/1,557) | 20.0% -> 28.4% | 27.0% / 47.3% / 67.5% | 97.5% / 100.0% | 98.6% / 100.0% |
| Romanian (`ro`) | 94.0% (strip 95.5%) | 94.2% (strip 100.0%) | 0.3% (6/2,017) | 26.8% -> 32.0% | 37.7% / 62.2% / 75.5% | 97.8% / 100.0% | 98.3% / 100.0% |

At the time of the multilingual comparison, English benchmarks (`Scripts/benchmark-predictions.sh` and `Scripts/benchmark-swipes.sh`) matched the baseline (858/888 first choice, 96.62%, and 884/888 top three, 99.55% on synthetic swipes; 0/398 known words changed and 279/307 single slips recovered on `Tests/TypingMessages.txt`).

### Multilingual autocorrect and swipe decoding refresh

After updating English autocorrect and swipe decoding (`5a860b9`), we applied the same tuning discipline across all 19 additional languages using strictly disjoint Tatoeba `dev` and `test` splits (350 sentences per language). All thresholds and language-specific rules were tuned on `dev` only, then evaluated once on `test` with English unchanged (`867/888` first choice, `884/888` top three, `0/108` false-swipe controls on `Scripts/benchmark-swipes.sh`).

Aggregate held-out `test` totals across all 19 languages (`5a860b9` -> revised):

- Single-slip autocorrect: `12,295/13,104` (93.83%) -> `12,621/13,104` (96.31%), with wrong replacements down from 566 to 383.
- Diacritic, hamza, and case restoration: `7,910/8,721` (90.70%) -> `8,013/8,721` (91.88%).
- Clean words changed: `81/35,846` (0.226%) -> `56/35,846` (0.156%), led by Vietnamese (`37` -> `13`).
- Swipe decoding, continuous (12,210 strokes): `11,695` (95.78%) -> `11,779` (96.47%) first choice.
- Swipe decoding, split Duo (12,210 strokes): `11,525` (94.39%) -> `11,688` (95.72%) first choice.

| Language | Single-slip (before -> after) | Wrong | Diacritic / case | Clean changed | Swipe cont. (1 / 3) | Swipe split (1 / 3) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Spanish (`es`) | 96.4% -> 96.7% | 16 -> 15 | 76.6% -> 80.7% | 0 -> 0 (0.0%) | 96.4/99.4 -> 97.0/99.5 | 94.8/99.6 -> 96.2/99.7 |
| French (`fr`) | 93.6% -> 95.7% | 27 -> 21 | 95.6% -> 95.6% | 0 -> 0 (0.0%) | 96.9/99.3 -> 97.9/99.5 | 96.2/98.9 -> 97.2/99.3 |
| German (`de`) | 94.6% -> 96.2% | 39 -> 29 | 87.5% -> 91.2% | 0 -> 0 (0.0%) | 97.3/99.3 -> 98.2/99.3 | 95.5/98.9 -> 97.0/99.3 |
| Portuguese (`pt`) | 96.0% -> 97.5% | 20 -> 13 | 97.7% -> 98.0% | 3 -> 2 (0.1%) | 97.2/99.1 -> 98.5/99.4 | 97.8/99.6 -> 98.7/99.9 |
| Italian (`it`) | 95.6% -> 96.2% | 18 -> 15 | 91.2% -> 93.0% | 2 -> 2 (0.1%) | 98.6/99.7 -> 99.1/100.0 | 97.3/99.7 -> 97.5/99.8 |
| Russian (`ru`) | 94.0% -> 95.6% | 27 -> 20 | 54.5% -> 84.8% | 2 -> 4 (0.3%) | 97.2/99.6 -> 98.2/99.6 | 94.8/99.1 -> 95.8/99.1 |
| Arabic (`ar`) | 84.4% -> 89.8% | 56 -> 40 | 91.9% -> 94.7% | 17 -> 15 (1.1%) | 90.2/97.2 -> 91.5/98.1 | 85.9/97.6 -> 88.5/97.4 |
| Turkish (`tr`) | 92.1% -> 96.7% | 19 -> 19 | 98.6% -> 99.2% | 0 -> 0 (0.0%) | 98.0/99.8 -> 98.0/100.0 | 96.6/99.3 -> 97.3/99.3 |
| Indonesian (`id`) | 96.0% -> 98.5% | 29 -> 12 | n/a | 2 -> 2 (0.1%) | 98.7/100.0 -> 98.7/100.0 | 98.1/99.7 -> 98.8/99.9 |
| Vietnamese (`vi`) | 92.4% -> 94.8% | 66 -> 50 | 82.7% -> 83.6% | 37 -> 13 (0.4%) | 84.7/95.5 -> 85.9/96.1 | 84.0/94.8 -> 86.2/96.1 |
| Dutch (`nl`) | 95.8% -> 97.7% | 15 -> 12 | 75.0% -> 75.0% | 1 -> 1 (0.0%) | 97.3/99.6 -> 98.3/99.7 | 96.1/99.0 -> 98.1/99.4 |
| Polish (`pl`) | 94.6% -> 97.8% | 15 -> 11 | 97.1% -> 97.2% | 0 -> 0 (0.0%) | 97.8/100.0 -> 98.2/100.0 | 97.1/99.4 -> 97.5/99.6 |
| Persian (`fa`) | 90.2% -> 94.5% | 62 -> 33 | 88.8% -> 88.1% | 1 -> 1 (0.0%) | 94.2/98.7 -> 95.1/99.4 | 91.1/97.3 -> 94.3/98.2 |
| Ukrainian (`uk`) | 93.5% -> 97.4% | 22 -> 11 | 100.0% -> 100.0% | 0 -> 0 (0.0%) | 97.5/98.9 -> 98.2/98.9 | 95.9/99.5 -> 97.7/99.3 |
| Swedish (`sv`) | 95.0% -> 96.2% | 23 -> 15 | 94.9% -> 96.6% | 1 -> 2 (0.1%) | 98.1/99.7 -> 97.9/99.7 | 97.3/99.5 -> 97.9/99.7 |
| Hebrew (`he`) | 91.6% -> 95.0% | 36 -> 21 | n/a | 0 -> 0 (0.0%) | 93.8/99.8 -> 94.4/99.6 | 93.2/98.7 -> 94.4/98.5 |
| Greek (`el`) | 95.5% -> 97.5% | 21 -> 17 | 98.1% -> 98.1% | 7 -> 6 (0.4%) | 97.2/99.5 -> 97.2/100.0 | 94.9/99.1 -> 95.8/99.5 |
| Czech (`cs`) | 93.4% -> 97.4% | 30 -> 14 | 97.2% -> 97.7% | 2 -> 2 (0.1%) | 97.9/100.0 -> 97.9/99.6 | 95.0/98.3 -> 97.1/99.0 |
| Romanian (`ro`) | 94.0% -> 97.3% | 25 -> 15 | 94.2% -> 95.2% | 6 -> 6 (0.3%) | 97.1/99.9 -> 98.0/99.9 | 96.4/99.3 -> 96.8/99.4 |
