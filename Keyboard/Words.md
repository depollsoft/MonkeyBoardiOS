# English vocabulary and prediction models

English.txt is adapted from Hermit Dave’s [FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_50k.txt), based on [OpenSubtitles 2018](https://opus.nlpl.eu/OpenSubtitles2018.php). The original data and the adapted list are licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

The preparation script removes counts after sorting by frequency, filters fragments, restores contractions and adds device vocabulary. Run `python3 Scripts/prepare-swipes.py path/to/en_50k.txt` to reproduce the resource. The app bundles this file and never fetches word data at runtime.

ContextModel.bin is a compact on-device bigram, trigram, and part-of-speech model used to score swipe candidates, completions, autocorrections, and border taps against surrounding words. It combines:

- [SymSpell's English bigram dictionary](https://github.com/wolfgarbe/SymSpell) (MIT license, derived from Google Books Ngrams under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) and SCOWL)
- [Google Books Ngram Frequency v3](https://github.com/orgtre/google-books-ngram-frequency) English and English Fiction 2-grams, 3-grams, 4-grams, and POS-tagged 1-grams ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/))
- English dialogue frequencies computed from [Topical-Chat](https://github.com/alexa/Topical-Chat/tree/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations), copyright Amazon.com, Inc. or its affiliates. The input dataset uses [CDLA-Sharing 1.0](https://github.com/alexa/Topical-Chat/blob/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/DATALICENSE). Only the training split contributes to the model.
- Everyday contractions and conversational phrases defined in `Scripts/prepare-context-model.py`

The keyboard runs offline. The model stores word IDs and quantized scores for 95,000 pairs and 50,000 triples. Each dialogue contributes at most one count per phrase, and a chat phrase needs support from at least six dialogues. The builder discounts high-frequency web boilerplate that lacks support from books or conversations. Pair counts from chat are capped to limit the influence of recurring topics. Triples keep their full conversation counts so common continuations remain distinguishable.

The keyboard mixes probabilities from the previous word and the previous two words. When a triple is missing, the shorter history gets less weight if the longer history already strongly favors other words. With an unknown two-word history the pair keeps its full weight. The lookup merges sorted successors with predecessors of the word after the cursor and keeps only the requested number of results.

Tap correction uses a smaller frequency penalty when a word fits the phrase well. For three-letter misspellings the keyboard can also search for a dropped letter when the surrounding words support the longer spelling. The strip can offer alternatives to valid words and complete a mistyped prefix. Those suggestions alone never authorize automatic replacement.

## English tap predictions

`EnglishPredictor.bin` is an offline neural word model. It scores a vocabulary of 10,452 English words plus four internal tokens. Its input is up to eight tokens from the current sentence, with markers for the beginning, unknown words, numbers and clause breaks. It can distinguish similar short phrases using earlier words in the sentence. It uses only the live cursor context for each request. It never records typing history or trains on your text.

Short completions and next words mix the neural distribution with the phrase model. Longer prefixes and spelling alternatives also use word frequency, the type of edit and available touch positions. A word can appear as a suggestion even when the scores are too close for Space to choose it. For longer misspellings, the keyboard checks letter counts before searching for two edits. A strong two-edit match can block a weak single-edit replacement. Choosing the wider match requires a tap. If the predictor is unavailable, the keyboard keeps the original dictionary and phrase ranking. A known following word still uses two-sided phrase scoring when editing existing text.

The network concatenates eight 64-value embeddings, then applies a 384-unit ReLU layer, a 96-unit tanh layer and a vocabulary projection. All weight matrices use signed 8-bit values with a floating-point scale per row. They stay in mapped storage, and clearing the swipe lexicon also releases the predictor. The Swift reader checks the format and uses Accelerate to multiply the weights in small blocks. The app and keyboard extension each bundle a copy of the 2.16 MB file.

Training uses only the Topical-Chat **training** split linked above, the bundled English vocabulary and hand-written message examples from `Scripts/prepare-context-model.py` and `Scripts/train-english-predictor.py`. The trainer starts with words that occur in at least six training conversations or belong to the first 1,500 lexicon entries. It skips filtered terms and broken contraction stems. It adds “a”, “I”, supported contractions, and ambiguous spellings such as “wed” and “we’d” with separate IDs. The trainer and keyboard keep names with non-ASCII letters and whole addresses as unknown tokens. A period before a capital starts a new sentence in unspaced prose such as “Thanks.Now”. The tokenizer preserves explicit addresses and URLs as single units. The scripts keep the source conversations out of the app. The examples help with short messages such as “I’ll be home” that are less common in conversations about articles.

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

Use the same Mac, Xcode version and held-out split for both builds. The benchmark compiles the production Swift engine for Mac Catalyst with an empty local dictionary. It samples every twentieth word after a space in conversation ID order. It counts next-word hits in the three visible slots and one-letter completion hits in the two slots beside the literal spelling. For common words, it also tests omitted apostrophes, transpositions, adjacent-key substitutions and dropped letters. For words of six or more letters, the benchmark also compares the first four letters with the same prefix after swapping taps three and four. It skips identical swaps and prefixes containing an apostrophe. The strip metric counts how often a synthetic typo's intended correction is available in either nonliteral slot, including when pressing Space would keep the typo. Wrong replacements, missed corrections and changes to unmodified words are distinct outcomes. The original messages may themselves contain mistakes.

The benchmark reports changes to unmodified common and uncommon spellings separately. Both groups include mistakes in the source, such as missing apostrophes. Pass `--show-changes` to list the sample numbers and spellings behind those counts.

The optional `--varied` run also samples message openings. It uses a fixed seed to swap any neighboring pair in four-letter prefixes. For full words it tests adjacent swaps, omissions, repeated keys, neighboring-key substitutions and stray adjacent keys across rows, including edits at the end of the word. The sample changes between modes. Compare builds within each mode.

A separate line reports two slips for common words with at least six letters and no apostrophe. One edit happens on each side of an unchanged letter. A second seeded generator keeps these edits independent of the single-error samples. The benchmark counts a hit when the intended word appears in either slot beside the literal input. It also counts correct and wrong automatic changes on the same input.

Use `--taps` to supply a simulated QWERTY key map and touch points for alphabetic input. Each point is offset by up to a third of a key pitch in each direction from the center of the typed key. The offsets depend only on sample position, so the scorer gets no information about the intended letter. This run tests the touch-aware scoring path. It does not capture actual finger motion or hit-testing on a phone.

```bash
curl -fsSL "$chat/test_rare.json" -o "$data/test_rare.json"
sdk=$(xcrun --sdk macosx --show-sdk-path)
cp Keyboard/{English.txt,ContextModel.bin,EnglishPredictor.bin,SwipeModel.bin} "$data/"
swiftc -O -swift-version 6 -sdk "$sdk" -target "$(uname -m)-apple-ios18.0-macabi" \
    -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" \
    Keyboard/*.swift \
    Scripts/benchmark-predictions.swift -o "$data/benchmark"
"$data/benchmark" "$data/test_rare.json"
"$data/benchmark" "$data/test_rare.json" --varied --taps --show-changes
```

The benchmark lowercases the source and compares suggestions without regard to case. Changing a typo only by capitalizing it still counts as a wrong replacement if the resulting word differs from the intended word. The clean-word count ignores changes in capitalization. These are synthetic errors on real sentences. They do not measure a person’s typing speed or intent. The simulator tests separately exercise actual key presses, capitalization, correction after the next word, cursor changes and undo.

## Swipe gesture model

`SwipeModel.bin` is 377,712 bytes including its format tag. The app, extension and tests share the same Swift implementation. It runs locally with Accelerate. The lexicon loads the weights during warm-up and can release them with the word predictor under memory pressure. Geometry and the phrase model still work when the gesture model is unavailable.

The decoder maps a stroke onto ten columns and three rows. It samples 48 evenly spaced positions along the path. At each position it measures proximity to each key, position, movement, relative sampling density and average step length. The empty split gap compresses to a single column for the model, so several successive touches can have similar coordinates. The model uses neutral density on that layout. The geometric scorer still compares routes through both copies of G and V.

Eight convolutional layers and a final projection predict letters or a blank at each position. A first pass uses the odds that each letter appears anywhere on the path to shortlist up to 14 words, including words from the personal dictionary. A likely final letter can recover a key passed before lifting. Candidates still have to pass the geometric checks. Connectionist temporal classification (CTC) sums the probabilities of alignments that spell each shortlisted word in order. Adjacent repeated letters use a single key. Very close matches to a template reduce the influence of the learned scores.

When the field allows correction, nearby words help rank the candidates. For a close decision with left context only, the word predictor can use the preceding two words. Its contribution is bounded, so the decoder skips it when the leading candidate cannot change. No stroke, prediction history or host text is saved by the decoder.

### Rebuild the gesture model

Training uses only the first collection's [FUTO training split](https://huggingface.co/datasets/futo-org/swipe.futo.org/tree/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566) ([MIT](https://huggingface.co/datasets/futo-org/swipe.futo.org/blob/d71bf5fd7f45b3e7c2ed2d76a21b0dbd3b4ba566/LICENSE), copyright © 2025 FUTO) and synthetic gestures through the bundled English vocabulary. The trainer verifies the input checksum, uses 907,535 recorded strokes and adds 185,120 examples with varied aim, corner cutting, lift-off motion and split gaps. Only the exported weights are bundled. No training data or Python dependencies are needed to build the app.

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

For a larger offline stress test, run `Scripts/benchmark-swipes.sh --vocabulary`. It takes the first 2,000 entries in the current checkout's English.txt and 2,000 more spaced evenly through the rest of the list. Each starts a new sentence. Each keyboard gets a centered gesture and two imprecise ones per word. Both synthetic modes use the same words and paths for both revisions. The synthetic examples exercise specific layouts and motion patterns. They should not be read as estimates of human accuracy.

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
