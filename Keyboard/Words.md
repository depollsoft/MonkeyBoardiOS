# English swipe vocabulary and context model

English.txt is adapted from Hermit Dave’s [FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_50k.txt), based on [OpenSubtitles 2018](https://opus.nlpl.eu/OpenSubtitles2018.php). The original data and the adapted list are licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

The preparation script removes counts after sorting by frequency, filters fragments, restores contractions and adds device vocabulary. Run `python3 Scripts/prepare-swipes.py path/to/en_50k.txt` to reproduce the resource. The app bundles this file and never fetches word data at runtime.

ContextModel.bin is a compact on-device bigram, trigram, and part-of-speech model used to score swipe candidates, completions, autocorrections, and border taps against surrounding words. It combines:

- [SymSpell's English bigram dictionary](https://github.com/wolfgarbe/SymSpell) (MIT license, derived from Google Books Ngrams under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) and SCOWL)
- [Google Books Ngram Frequency v3](https://github.com/orgtre/google-books-ngram-frequency) English and English Fiction 2-grams, 3-grams, 4-grams, and POS-tagged 1-grams ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/))
- English dialogue frequencies computed from [Topical-Chat](https://github.com/alexa/Topical-Chat/tree/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/conversations), copyright Amazon.com, Inc. or its affiliates. The input dataset uses [CDLA-Sharing 1.0](https://github.com/alexa/Topical-Chat/blob/7c939229cbcf6f55f6977b341a5a2f2fe982d53f/DATALICENSE). Only the training split contributes to the model.
- Everyday contractions and conversational phrases defined in `Scripts/prepare-context-model.py`

The keyboard runs offline. The model stores word IDs and quantized scores for 95,000 pairs and 50,000 triples. Each dialogue contributes at most one count per phrase, and a chat phrase needs support from at least six dialogues. The builder discounts high-frequency web boilerplate that lacks support from books or conversations. The keyboard combines the two history lengths in probability space and indexes predecessors for edits before existing words.

## Rebuild the model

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

## Measure prediction quality

Use the same Mac, Xcode version and held-out split for both builds. The benchmark compiles the production Swift engine for Mac Catalyst with an empty local dictionary. It samples every twentieth word after a space in conversation ID order. It counts next-word hits in the three visible slots and one-letter completion hits in the two slots beside the literal spelling. For common words, it also tests omitted apostrophes, transpositions, adjacent-key substitutions and dropped letters. Wrong replacements, missed corrections and changes to unmodified words are distinct outcomes. The original messages may themselves contain mistakes.

```bash
curl -fsSL "$chat/test_rare.json" -o "$data/test_rare.json"
sdk=$(xcrun --sdk macosx --show-sdk-path)
cp Keyboard/{English.txt,ContextModel.bin} "$data/"
swiftc -O -swift-version 6 -sdk "$sdk" -target "$(uname -m)-apple-ios18.0-macabi" \
    -F "$sdk/System/iOSSupport/System/Library/Frameworks" -I "$sdk/System/iOSSupport/usr/include" \
    Keyboard/{Completions,ContextModel,SwipeDecoder,SwipeInput,TypingState,UserDictionary,KeyboardLayout,KeyboardSettings,KeyButton}.swift \
    Scripts/benchmark-predictions.swift -o "$data/benchmark"
"$data/benchmark" "$data/test_rare.json"
```

This measures left-to-right predictions and individual word corrections. The simulator tests separately exercise actual key presses, correction after the next word, cursor changes and undo.
