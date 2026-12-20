# English swipe vocabulary and context model

English.txt is adapted from Hermit Dave’s [FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_50k.txt), based on [OpenSubtitles 2018](https://opus.nlpl.eu/OpenSubtitles2018.php). The original data and the adapted list are licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

The preparation script removes counts after sorting by frequency, filters fragments, restores contractions and adds device vocabulary. Run `python3 Scripts/prepare-swipes.py path/to/en_50k.txt` to reproduce the resource. The app bundles this file and never fetches word data at runtime.

ContextModel.bin is a compact on-device bigram, trigram, and part-of-speech model used to score swipe candidates, completions, autocorrections, and border taps against surrounding words. It combines:

- [SymSpell's English bigram dictionary](https://github.com/wolfgarbe/SymSpell) (MIT license, derived from Google Books Ngrams under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) and SCOWL)
- [Google Books Ngram Frequency v3](https://github.com/orgtre/google-books-ngram-frequency) English and English Fiction 2-grams, 3-grams, 4-grams, and POS-tagged 1-grams ([CC BY 3.0](https://creativecommons.org/licenses/by/3.0/))
- Everyday contractions and conversational phrases defined in `Scripts/prepare-context-model.py`

Run `python3 Scripts/prepare-context-model.py --data-dir path/to/sources` to rebuild `ContextModel.bin`. The model runs offline on device and never records typed text.
