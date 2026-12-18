# English swipe vocabulary

English.txt is adapted from Hermit Dave’s [FrequencyWords English list](https://github.com/hermitdave/FrequencyWords/blob/master/content/2018/en/en_50k.txt), based on [OpenSubtitles 2018](https://opus.nlpl.eu/OpenSubtitles2018.php). The original data and the adapted list are licensed under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/).

The preparation script removes counts after sorting by frequency, filters fragments, restores contractions and adds device vocabulary. Run `python3 Scripts/prepare-swipes.py path/to/en_50k.txt` to reproduce the resource. The app bundles this file and never fetches word data at runtime.
