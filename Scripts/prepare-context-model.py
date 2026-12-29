#!/usr/bin/env python3
"""Build Keyboard/ContextModel.bin from open-licensed English n-gram datasets.

Sources (see Keyboard/Words.md for full attribution and licenses):
- SymSpell English bigram dictionary (MIT; derived from Google Books Ngrams CC BY 3.0 + SCOWL)
- Google Books Ngram Frequency v3 lists (CC BY 3.0, via orgtre/google-books-ngram-frequency)
- Keyboard/English.txt (CC BY-SA 4.0) for vocabulary filtering
- Topical-Chat conversations (train split only)
- Curated conversational/mobile contractions and everyday phrases

Usage:
    python3 Scripts/prepare-context-model.py --data-dir /path/to/downloaded/sources
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import re
import struct
import sys
from collections import Counter, defaultdict
from pathlib import Path

MAGIC = b"MKLM"
VERSION = 1
LOG_MIN = -11.5
LOG_MAX = 0.0

BOS = "<bos>"
EOS = "<eos>"

EXCLUDED_WORDS = {
    "don", "didn", "doesn", "couldn", "wouldn", "shouldn", "isn", "aren",
    "wasn", "weren", "hasn", "hadn", "ain", "mustn", "needn", "shan",
    "fuck", "fucks", "fuckin", "fucking", "fucked", "fucker", "fuckers",
    "motherfucker", "motherfuckers", "motherfucking",
    "shit", "shits", "shite", "shitting", "shitty", "shithead", "shithole", "bullshit",
    "bitch", "bitches", "asshole", "assholes", "bastard", "bastards",
    "dick", "dicks", "dickhead", "cunt", "porn", "porno", "pornography",
    "whore", "whores", "slut", "sluts", "slutty",
}

# POS bit flags (8 classes)
POS_NOUN = 0
POS_VERB = 1
POS_ADJ = 2
POS_ADV = 3
POS_DET = 4
POS_PRON = 5
POS_ADP = 6
POS_CONJ = 7

UD_TO_BIT = {
    "NOUN": POS_NOUN,
    "VERB": POS_VERB,
    "ADJ": POS_ADJ,
    "ADV": POS_ADV,
    "DET": POS_DET,
    "PRON": POS_PRON,
    "ADP": POS_ADP,
    "CONJ": POS_CONJ,
    "PRT": POS_ADP,
}

# Explicit POS overrides for critical closed-class words and contractions.
POS_OVERRIDES: dict[str, int] = {
    "i": (1 << POS_PRON),
    "you": (1 << POS_PRON),
    "he": (1 << POS_PRON),
    "she": (1 << POS_PRON),
    "it": (1 << POS_PRON),
    "we": (1 << POS_PRON),
    "they": (1 << POS_PRON),
    "me": (1 << POS_PRON),
    "him": (1 << POS_PRON),
    "her": (1 << POS_PRON) | (1 << POS_DET),
    "us": (1 << POS_PRON),
    "them": (1 << POS_PRON),
    "the": (1 << POS_DET),
    "a": (1 << POS_DET),
    "an": (1 << POS_DET),
    "this": (1 << POS_DET) | (1 << POS_PRON),
    "that": (1 << POS_DET) | (1 << POS_PRON) | (1 << POS_CONJ),
    "these": (1 << POS_DET) | (1 << POS_PRON),
    "those": (1 << POS_DET) | (1 << POS_PRON),
    "my": (1 << POS_DET),
    "your": (1 << POS_DET),
    "his": (1 << POS_DET) | (1 << POS_PRON),
    "its": (1 << POS_DET),
    "our": (1 << POS_DET),
    "their": (1 << POS_DET),
    "some": (1 << POS_DET),
    "any": (1 << POS_DET),
    "every": (1 << POS_DET),
    "each": (1 << POS_DET),
    "no": (1 << POS_DET) | (1 << POS_ADV),
    "and": (1 << POS_CONJ),
    "or": (1 << POS_CONJ),
    "but": (1 << POS_CONJ),
    "if": (1 << POS_CONJ),
    "because": (1 << POS_CONJ),
    "while": (1 << POS_CONJ),
    "although": (1 << POS_CONJ),
    "until": (1 << POS_CONJ) | (1 << POS_ADP),
    "since": (1 << POS_CONJ) | (1 << POS_ADP),
    "in": (1 << POS_ADP),
    "on": (1 << POS_ADP),
    "at": (1 << POS_ADP),
    "to": (1 << POS_ADP),
    "of": (1 << POS_ADP),
    "for": (1 << POS_ADP),
    "with": (1 << POS_ADP),
    "from": (1 << POS_ADP),
    "by": (1 << POS_ADP),
    "about": (1 << POS_ADP),
    "into": (1 << POS_ADP),
    "over": (1 << POS_ADP),
    "under": (1 << POS_ADP),
    "after": (1 << POS_ADP) | (1 << POS_CONJ),
    "before": (1 << POS_ADP) | (1 << POS_CONJ),
    "through": (1 << POS_ADP),
    "between": (1 << POS_ADP),
    "without": (1 << POS_ADP),
    "too": (1 << POS_ADV),
    "very": (1 << POS_ADV),
    "really": (1 << POS_ADV),
    "quite": (1 << POS_ADV),
    "just": (1 << POS_ADV),
    "still": (1 << POS_ADV),
    "already": (1 << POS_ADV),
    "never": (1 << POS_ADV),
    "always": (1 << POS_ADV),
    "often": (1 << POS_ADV),
    "almost": (1 << POS_ADV),
    "not": (1 << POS_ADV),
    "i'm": (1 << POS_VERB),
    "i'll": (1 << POS_VERB),
    "i'd": (1 << POS_VERB),
    "i've": (1 << POS_VERB),
    "it's": (1 << POS_VERB),
    "he's": (1 << POS_VERB),
    "she's": (1 << POS_VERB),
    "that's": (1 << POS_VERB),
    "there's": (1 << POS_VERB),
    "what's": (1 << POS_VERB),
    "who's": (1 << POS_VERB),
    "how's": (1 << POS_VERB),
    "here's": (1 << POS_VERB),
    "we're": (1 << POS_VERB),
    "we'll": (1 << POS_VERB),
    "we'd": (1 << POS_VERB),
    "we've": (1 << POS_VERB),
    "you're": (1 << POS_VERB),
    "you'll": (1 << POS_VERB),
    "you'd": (1 << POS_VERB),
    "you've": (1 << POS_VERB),
    "they're": (1 << POS_VERB),
    "they'll": (1 << POS_VERB),
    "they'd": (1 << POS_VERB),
    "they've": (1 << POS_VERB),
    "let's": (1 << POS_VERB),
    "don't": (1 << POS_VERB),
    "doesn't": (1 << POS_VERB),
    "didn't": (1 << POS_VERB),
    "can't": (1 << POS_VERB),
    "won't": (1 << POS_VERB),
    "wouldn't": (1 << POS_VERB),
    "couldn't": (1 << POS_VERB),
    "shouldn't": (1 << POS_VERB),
    "isn't": (1 << POS_VERB),
    "aren't": (1 << POS_VERB),
    "wasn't": (1 << POS_VERB),
    "weren't": (1 << POS_VERB),
    "haven't": (1 << POS_VERB),
    "hasn't": (1 << POS_VERB),
    "hadn't": (1 << POS_VERB),
}

# Rejoin Google Books split contractions into single tokens.
CONTRACTION_JOINS = {
    ("i", "'m"): "i'm",
    ("i", "'ll"): "i'll",
    ("i", "'d"): "i'd",
    ("i", "'ve"): "i've",
    ("it", "'s"): "it's",
    ("he", "'s"): "he's",
    ("he", "'ll"): "he'll",
    ("he", "'d"): "he'd",
    ("she", "'s"): "she's",
    ("she", "'ll"): "she'll",
    ("she", "'d"): "she'd",
    ("that", "'s"): "that's",
    ("there", "'s"): "there's",
    ("what", "'s"): "what's",
    ("who", "'s"): "who's",
    ("how", "'s"): "how's",
    ("here", "'s"): "here's",
    ("let", "'s"): "let's",
    ("we", "'re"): "we're",
    ("we", "'ll"): "we'll",
    ("we", "'d"): "we'd",
    ("we", "'ve"): "we've",
    ("you", "'re"): "you're",
    ("you", "'ll"): "you'll",
    ("you", "'d"): "you'd",
    ("you", "'ve"): "you've",
    ("they", "'re"): "they're",
    ("they", "'ll"): "they'll",
    ("they", "'d"): "they'd",
    ("they", "'ve"): "they've",
    ("don", "'t"): "don't",
    ("doesn", "'t"): "doesn't",
    ("didn", "'t"): "didn't",
    ("can", "'t"): "can't",
    ("won", "'t"): "won't",
    ("wouldn", "'t"): "wouldn't",
    ("couldn", "'t"): "couldn't",
    ("shouldn", "'t"): "shouldn't",
    ("isn", "'t"): "isn't",
    ("aren", "'t"): "aren't",
    ("wasn", "'t"): "wasn't",
    ("weren", "'t"): "weren't",
    ("haven", "'t"): "haven't",
    ("hasn", "'t"): "hasn't",
    ("hadn", "'t"): "hadn't",
}

# Formal two-word forms in Google Books that also map to everyday contracted forms.
FORMAL_TO_CONTRACTED = {
    ("do", "not"): "don't",
    ("does", "not"): "doesn't",
    ("did", "not"): "didn't",
    ("can", "not"): "can't",
    ("will", "not"): "won't",
    ("would", "not"): "wouldn't",
    ("could", "not"): "couldn't",
    ("should", "not"): "shouldn't",
    ("is", "not"): "isn't",
    ("are", "not"): "aren't",
    ("was", "not"): "wasn't",
    ("were", "not"): "weren't",
    ("have", "not"): "haven't",
    ("has", "not"): "hasn't",
    ("had", "not"): "hadn't",
    ("i", "am"): "i'm",
    ("i", "will"): "i'll",
    ("i", "would"): "i'd",
    ("i", "have"): "i've",
    ("it", "is"): "it's",
    ("we", "are"): "we're",
    ("we", "will"): "we'll",
    ("we", "would"): "we'd",
    ("we", "have"): "we've",
    ("you", "are"): "you're",
    ("you", "will"): "you'll",
    ("you", "would"): "you'd",
    ("you", "have"): "you've",
    ("they", "are"): "they're",
    ("they", "will"): "they'll",
    ("they", "would"): "they'd",
    ("they", "have"): "they've",
    ("that", "is"): "that's",
    ("there", "is"): "there's",
    ("let", "us"): "let's",
    ("he", "is"): "he's",
    ("she", "is"): "she's",
    ("what", "is"): "what's",
    ("who", "is"): "who's",
    ("how", "is"): "how's",
    ("here", "is"): "here's",
}

# High-value conversational phrases and contractions for mobile typing/swiping.
# Weights are on the same approximate scale as SymSpell/Google Books counts (~1e8-2e9).
CONVERSATIONAL_BIGRAMS: list[tuple[str, str, int]] = [
    # Sentence starters (<bos>)
    (BOS, "i", 3_500_000_000),
    (BOS, "the", 2_600_000_000),
    (BOS, "i'm", 1_600_000_000),
    (BOS, "it", 1_500_000_000),
    (BOS, "it's", 1_400_000_000),
    (BOS, "we", 1_200_000_000),
    (BOS, "you", 1_100_000_000),
    (BOS, "i'll", 950_000_000),
    (BOS, "this", 900_000_000),
    (BOS, "that", 850_000_000),
    (BOS, "that's", 800_000_000),
    (BOS, "what", 800_000_000),
    (BOS, "how", 750_000_000),
    (BOS, "we're", 720_000_000),
    (BOS, "we'll", 680_000_000),
    (BOS, "let's", 660_000_000),
    (BOS, "i'd", 640_000_000),
    (BOS, "i've", 620_000_000),
    (BOS, "can", 650_000_000),
    (BOS, "do", 600_000_000),
    (BOS, "don't", 580_000_000),
    (BOS, "there", 560_000_000),
    (BOS, "there's", 540_000_000),
    (BOS, "hey", 520_000_000),
    (BOS, "hi", 500_000_000),
    (BOS, "hello", 480_000_000),
    (BOS, "good", 480_000_000),
    (BOS, "thanks", 480_000_000),
    (BOS, "thank", 460_000_000),
    (BOS, "sorry", 460_000_000),
    (BOS, "please", 460_000_000),
    (BOS, "yes", 440_000_000),
    (BOS, "no", 440_000_000),
    (BOS, "yeah", 420_000_000),
    (BOS, "ok", 400_000_000),
    (BOS, "okay", 420_000_000),
    (BOS, "sure", 400_000_000),
    (BOS, "just", 420_000_000),
    (BOS, "so", 420_000_000),
    (BOS, "and", 400_000_000),
    (BOS, "but", 420_000_000),
    (BOS, "if", 450_000_000),
    (BOS, "when", 420_000_000),
    (BOS, "where", 400_000_000),
    (BOS, "why", 380_000_000),
    (BOS, "who", 360_000_000),
    (BOS, "would", 400_000_000),
    (BOS, "could", 380_000_000),
    (BOS, "should", 360_000_000),
    (BOS, "did", 360_000_000),
    (BOS, "are", 360_000_000),
    (BOS, "is", 360_000_000),
    (BOS, "he", 380_000_000),
    (BOS, "she", 380_000_000),
    (BOS, "they", 380_000_000),
    (BOS, "they're", 340_000_000),
    (BOS, "you're", 360_000_000),
    (BOS, "my", 380_000_000),
    (BOS, "sounds", 300_000_000),
    (BOS, "looks", 280_000_000),
    (BOS, "feels", 240_000_000),
    (BOS, "hope", 260_000_000),
    (BOS, "maybe", 300_000_000),
    (BOS, "actually", 280_000_000),
    (BOS, "probably", 240_000_000),
    (BOS, "also", 300_000_000),
    (BOS, "still", 240_000_000),
    (BOS, "me", 220_000_000),
    (BOS, "see", 260_000_000),
    (BOS, "let", 260_000_000),
    (BOS, "well", 320_000_000),
    (BOS, "here", 280_000_000),
    (BOS, "here's", 280_000_000),
    (BOS, "what's", 320_000_000),
    (BOS, "how's", 240_000_000),
    (BOS, "who's", 220_000_000),
    # End-of-clause / end-of-sentence (<eos>)
    ("too", EOS, 600_000_000),
    ("now", EOS, 500_000_000),
    ("here", EOS, 450_000_000),
    ("there", EOS, 450_000_000),
    ("well", EOS, 400_000_000),
    ("though", EOS, 400_000_000),
    ("again", EOS, 350_000_000),
    ("soon", EOS, 350_000_000),
    ("later", EOS, 350_000_000),
    ("today", EOS, 350_000_000),
    ("tomorrow", EOS, 350_000_000),
    ("thanks", EOS, 350_000_000),
    ("please", EOS, 350_000_000),
    ("good", EOS, 300_000_000),
    ("great", EOS, 300_000_000),
    ("fine", EOS, 300_000_000),
    ("okay", EOS, 300_000_000),
    ("sure", EOS, 300_000_000),
    ("already", EOS, 300_000_000),
    ("yet", EOS, 300_000_000),
    ("anymore", EOS, 300_000_000),
    ("either", EOS, 280_000_000),
    ("instead", EOS, 280_000_000),
    ("anyway", EOS, 280_000_000),
    ("you", EOS, 450_000_000),
    ("me", EOS, 400_000_000),
    ("it", EOS, 450_000_000),
    ("them", EOS, 350_000_000),
    ("us", EOS, 300_000_000),
    ("home", EOS, 300_000_000),
    ("done", EOS, 300_000_000),
    # Contractions -> following words
    ("i'm", "not", 1_400_000_000),
    ("i'm", "going", 1_300_000_000),
    ("i'm", "sorry", 950_000_000),
    ("i'm", "just", 850_000_000),
    ("i'm", "sure", 800_000_000),
    ("i'm", "good", 650_000_000),
    ("i'm", "here", 600_000_000),
    ("i'm", "so", 650_000_000),
    ("i'm", "in", 600_000_000),
    ("i'm", "on", 550_000_000),
    ("i'm", "at", 500_000_000),
    ("i'm", "still", 550_000_000),
    ("i'm", "trying", 520_000_000),
    ("i'm", "looking", 480_000_000),
    ("i'm", "working", 450_000_000),
    ("i'm", "getting", 450_000_000),
    ("i'm", "having", 420_000_000),
    ("i'm", "doing", 420_000_000),
    ("i'm", "thinking", 420_000_000),
    ("i'm", "glad", 400_000_000),
    ("i'm", "happy", 400_000_000),
    ("i'm", "ready", 400_000_000),
    ("i'm", "done", 380_000_000),
    ("i'm", "back", 380_000_000),
    ("i'm", "fine", 380_000_000),
    ("i'm", "really", 450_000_000),
    ("i'm", "a", 500_000_000),
    ("i'm", "the", 400_000_000),
    ("i'll", "be", 1_400_000_000),
    ("i'll", "see", 800_000_000),
    ("i'll", "let", 750_000_000),
    ("i'll", "get", 700_000_000),
    ("i'll", "do", 650_000_000),
    ("i'll", "have", 600_000_000),
    ("i'll", "try", 580_000_000),
    ("i'll", "go", 560_000_000),
    ("i'll", "take", 540_000_000),
    ("i'll", "make", 520_000_000),
    ("i'll", "send", 500_000_000),
    ("i'll", "check", 500_000_000),
    ("i'll", "call", 480_000_000),
    ("i'll", "text", 420_000_000),
    ("i'll", "just", 500_000_000),
    ("i'll", "talk", 420_000_000),
    ("i'd", "like", 1_200_000_000),
    ("i'd", "love", 1_000_000_000),
    ("i'd", "be", 750_000_000),
    ("i'd", "rather", 650_000_000),
    ("i'd", "say", 550_000_000),
    ("i'd", "have", 550_000_000),
    ("i'd", "been", 500_000_000),
    ("i'd", "better", 450_000_000),
    ("i'd", "prefer", 400_000_000),
    ("i'd", "appreciate", 380_000_000),
    ("i've", "been", 1_300_000_000),
    ("i've", "got", 950_000_000),
    ("i've", "never", 750_000_000),
    ("i've", "had", 650_000_000),
    ("i've", "seen", 550_000_000),
    ("i've", "always", 500_000_000),
    ("i've", "already", 480_000_000),
    ("i've", "just", 450_000_000),
    ("i've", "done", 420_000_000),
    ("i've", "heard", 400_000_000),
    ("it's", "not", 1_500_000_000),
    ("it's", "a", 1_400_000_000),
    ("it's", "the", 950_000_000),
    ("it's", "just", 900_000_000),
    ("it's", "been", 850_000_000),
    ("it's", "going", 850_000_000),
    ("it's", "so", 750_000_000),
    ("it's", "really", 700_000_000),
    ("it's", "good", 650_000_000),
    ("it's", "great", 550_000_000),
    ("it's", "fine", 550_000_000),
    ("it's", "okay", 520_000_000),
    ("it's", "like", 600_000_000),
    ("it's", "hard", 480_000_000),
    ("it's", "easy", 450_000_000),
    ("it's", "still", 520_000_000),
    ("it's", "all", 550_000_000),
    ("it's", "only", 480_000_000),
    ("it's", "too", 550_000_000),
    ("it's", "very", 500_000_000),
    ("it's", "pretty", 480_000_000),
    ("it's", "time", 450_000_000),
    ("it's", "my", 420_000_000),
    ("it's", "your", 400_000_000),
    ("we're", "going", 1_200_000_000),
    ("we're", "not", 1_100_000_000),
    ("we're", "all", 650_000_000),
    ("we're", "here", 600_000_000),
    ("we're", "in", 580_000_000),
    ("we're", "on", 540_000_000),
    ("we're", "just", 560_000_000),
    ("we're", "still", 520_000_000),
    ("we're", "good", 480_000_000),
    ("we're", "ready", 460_000_000),
    ("we're", "done", 450_000_000),
    ("we're", "back", 420_000_000),
    ("we're", "trying", 440_000_000),
    ("we're", "looking", 420_000_000),
    ("we're", "working", 420_000_000),
    ("we're", "getting", 420_000_000),
    ("we're", "having", 420_000_000),
    ("we're", "doing", 400_000_000),
    ("we'll", "be", 1_300_000_000),
    ("we'll", "see", 950_000_000),
    ("we'll", "have", 700_000_000),
    ("we'll", "get", 680_000_000),
    ("we'll", "go", 650_000_000),
    ("we'll", "do", 620_000_000),
    ("we'll", "make", 560_000_000),
    ("we'll", "find", 520_000_000),
    ("we'll", "talk", 500_000_000),
    ("we'll", "meet", 480_000_000),
    ("we'll", "figure", 460_000_000),
    ("we'll", "let", 450_000_000),
    ("we'll", "just", 480_000_000),
    ("we'd", "like", 800_000_000),
    ("we'd", "love", 750_000_000),
    ("we'd", "be", 600_000_000),
    ("we'd", "better", 450_000_000),
    ("we'd", "rather", 450_000_000),
    ("we've", "been", 900_000_000),
    ("we've", "got", 750_000_000),
    ("we've", "had", 550_000_000),
    ("we've", "already", 450_000_000),
    ("you're", "not", 1_100_000_000),
    ("you're", "welcome", 900_000_000),
    ("you're", "right", 850_000_000),
    ("you're", "going", 800_000_000),
    ("you're", "a", 750_000_000),
    ("you're", "the", 700_000_000),
    ("you're", "so", 650_000_000),
    ("you're", "just", 600_000_000),
    ("you're", "good", 550_000_000),
    ("you're", "still", 500_000_000),
    ("you're", "doing", 480_000_000),
    ("you're", "looking", 450_000_000),
    ("you're", "ready", 450_000_000),
    ("you'll", "be", 950_000_000),
    ("you'll", "see", 650_000_000),
    ("you'll", "get", 600_000_000),
    ("you'll", "have", 580_000_000),
    ("you'll", "find", 520_000_000),
    ("you'll", "need", 520_000_000),
    ("you'd", "like", 750_000_000),
    ("you'd", "be", 600_000_000),
    ("you'd", "think", 500_000_000),
    ("you'd", "better", 450_000_000),
    ("you've", "been", 800_000_000),
    ("you've", "got", 750_000_000),
    ("they're", "not", 950_000_000),
    ("they're", "going", 850_000_000),
    ("they're", "all", 650_000_000),
    ("they're", "just", 550_000_000),
    ("they're", "still", 500_000_000),
    ("they're", "here", 480_000_000),
    ("they're", "good", 450_000_000),
    ("let's", "go", 1_100_000_000),
    ("let's", "see", 950_000_000),
    ("let's", "do", 850_000_000),
    ("let's", "get", 800_000_000),
    ("let's", "meet", 750_000_000),
    ("let's", "make", 650_000_000),
    ("let's", "try", 620_000_000),
    ("let's", "talk", 600_000_000),
    ("let's", "just", 600_000_000),
    ("let's", "have", 550_000_000),
    ("let's", "take", 500_000_000),
    ("let's", "not", 500_000_000),
    ("don't", "know", 2_000_000_000),
    ("don't", "think", 1_400_000_000),
    ("don't", "want", 1_300_000_000),
    ("don't", "have", 1_200_000_000),
    ("don't", "need", 850_000_000),
    ("don't", "worry", 800_000_000),
    ("don't", "like", 750_000_000),
    ("don't", "even", 720_000_000),
    ("don't", "you", 700_000_000),
    ("don't", "mind", 650_000_000),
    ("don't", "care", 650_000_000),
    ("don't", "forget", 620_000_000),
    ("don't", "remember", 580_000_000),
    ("don't", "see", 550_000_000),
    ("don't", "get", 550_000_000),
    ("don't", "feel", 500_000_000),
    ("can't", "wait", 950_000_000),
    ("can't", "believe", 900_000_000),
    ("can't", "be", 850_000_000),
    ("can't", "do", 800_000_000),
    ("can't", "get", 750_000_000),
    ("can't", "see", 700_000_000),
    ("can't", "find", 680_000_000),
    ("can't", "make", 650_000_000),
    ("can't", "help", 600_000_000),
    ("can't", "even", 600_000_000),
    ("can't", "remember", 550_000_000),
    ("can't", "tell", 520_000_000),
    ("won't", "be", 950_000_000),
    ("won't", "have", 650_000_000),
    ("won't", "work", 600_000_000),
    ("won't", "let", 550_000_000),
    ("won't", "do", 500_000_000),
    ("didn't", "know", 1_100_000_000),
    ("didn't", "want", 850_000_000),
    ("didn't", "have", 800_000_000),
    ("didn't", "think", 750_000_000),
    ("didn't", "get", 700_000_000),
    ("didn't", "see", 680_000_000),
    ("didn't", "mean", 650_000_000),
    ("didn't", "even", 600_000_000),
    ("didn't", "work", 550_000_000),
    ("doesn't", "matter", 800_000_000),
    ("doesn't", "make", 750_000_000),
    ("doesn't", "have", 750_000_000),
    ("doesn't", "seem", 650_000_000),
    ("doesn't", "work", 650_000_000),
    ("doesn't", "look", 600_000_000),
    ("doesn't", "feel", 550_000_000),
    ("doesn't", "know", 550_000_000),
    ("that's", "a", 950_000_000),
    ("that's", "not", 950_000_000),
    ("that's", "what", 950_000_000),
    ("that's", "the", 900_000_000),
    ("that's", "why", 850_000_000),
    ("that's", "great", 750_000_000),
    ("that's", "good", 750_000_000),
    ("that's", "true", 650_000_000),
    ("that's", "right", 650_000_000),
    ("that's", "so", 650_000_000),
    ("that's", "awesome", 550_000_000),
    ("that's", "fine", 550_000_000),
    ("that's", "all", 550_000_000),
    ("that's", "just", 520_000_000),
    ("there's", "a", 1_100_000_000),
    ("there's", "no", 1_000_000_000),
    ("there's", "nothing", 650_000_000),
    ("there's", "not", 550_000_000),
    ("there's", "something", 500_000_000),
    ("what's", "up", 750_000_000),
    ("what's", "the", 750_000_000),
    ("what's", "going", 700_000_000),
    ("what's", "wrong", 650_000_000),
    ("what's", "your", 600_000_000),
    ("what's", "new", 500_000_000),
    ("how's", "it", 650_000_000),
    ("how's", "your", 500_000_000),
    ("here's", "the", 700_000_000),
    ("here's", "a", 600_000_000),
    ("here's", "my", 450_000_000),
    # Words preceding contractions
    ("i", "don't", 1_800_000_000),
    ("i", "can't", 1_200_000_000),
    ("i", "didn't", 1_100_000_000),
    ("i", "won't", 700_000_000),
    ("i", "wouldn't", 550_000_000),
    ("i", "couldn't", 550_000_000),
    ("i", "shouldn't", 400_000_000),
    ("i", "haven't", 600_000_000),
    ("you", "don't", 950_000_000),
    ("you", "can't", 750_000_000),
    ("you", "didn't", 600_000_000),
    ("we", "don't", 850_000_000),
    ("we", "can't", 700_000_000),
    ("we", "didn't", 550_000_000),
    ("they", "don't", 750_000_000),
    ("it", "doesn't", 850_000_000),
    ("it", "isn't", 650_000_000),
    ("it", "wasn't", 650_000_000),
    ("it", "won't", 550_000_000),
    ("it", "can't", 500_000_000),
    ("that", "doesn't", 650_000_000),
    ("that", "isn't", 550_000_000),
    ("that", "wasn't", 500_000_000),
    ("think", "it's", 700_000_000),
    ("know", "it's", 550_000_000),
    ("hope", "it's", 450_000_000),
    ("hope", "we'll", 420_000_000),
    ("hope", "i'll", 420_000_000),
    ("hope", "you're", 500_000_000),
    ("think", "we're", 480_000_000),
    ("think", "we'll", 450_000_000),
    ("think", "i'm", 550_000_000),
    ("think", "i'll", 520_000_000),
    ("think", "i'd", 420_000_000),
    ("think", "you're", 480_000_000),
    ("think", "that's", 550_000_000),
    ("and", "i'm", 800_000_000),
    ("and", "i'll", 700_000_000),
    ("and", "it's", 800_000_000),
    ("and", "we're", 550_000_000),
    ("and", "we'll", 520_000_000),
    ("and", "let's", 480_000_000),
    ("but", "i'm", 750_000_000),
    ("but", "it's", 850_000_000),
    ("but", "i'll", 600_000_000),
    ("but", "we're", 520_000_000),
    ("but", "we'll", 480_000_000),
    ("if", "it's", 700_000_000),
    ("if", "you're", 650_000_000),
    ("if", "we're", 550_000_000),
    ("if", "i'm", 550_000_000),
    ("so", "i'm", 600_000_000),
    ("so", "it's", 650_000_000),
    ("so", "we're", 500_000_000),
    ("so", "we'll", 480_000_000),
    ("so", "i'll", 550_000_000),
    ("so", "let's", 480_000_000),
    ("because", "it's", 650_000_000),
    ("because", "i'm", 550_000_000),
    ("because", "we're", 450_000_000),
    ("sure", "i'll", 450_000_000),
    ("okay", "i'll", 450_000_000),
    ("ok", "i'll", 450_000_000),
    ("maybe", "we'll", 400_000_000),
    ("maybe", "i'll", 420_000_000),
    ("maybe", "it's", 450_000_000),
    # Modern mobile & everyday idioms
    ("feels", "like", 450_000_000),
    ("feel", "like", 700_000_000),
    ("looks", "like", 800_000_000),
    ("look", "like", 600_000_000),
    ("sounds", "like", 550_000_000),
    ("sounds", "good", 500_000_000),
    ("sounds", "great", 400_000_000),
    ("makes", "sense", 500_000_000),
    ("make", "sense", 450_000_000),
    ("no", "worries", 380_000_000),
    ("no", "problem", 550_000_000),
    ("good", "morning", 650_000_000),
    ("good", "night", 550_000_000),
    ("good", "luck", 480_000_000),
    ("good", "idea", 520_000_000),
    ("good", "job", 420_000_000),
    ("see", "you", 850_000_000),
    ("you", "soon", 420_000_000),
    ("you", "later", 400_000_000),
    ("on", "my", 900_000_000),
    ("my", "way", 550_000_000),
    ("let", "me", 950_000_000),
    ("me", "know", 750_000_000),
    ("for", "sure", 450_000_000),
    ("of", "course", 950_000_000),
    ("thank", "you", 1_200_000_000),
    ("thanks", "for", 650_000_000),
    ("swipe", "typing", 150_000_000),
    ("predictive", "text", 150_000_000),
    ("text", "message", 250_000_000),
    # Literal sides of ambiguous contractions
    ("feel", "ill", 220_000_000),
    ("felt", "ill", 220_000_000),
    ("very", "ill", 220_000_000),
    ("seriously", "ill", 200_000_000),
    ("mentally", "ill", 200_000_000),
    ("my", "id", 220_000_000),
    ("your", "id", 220_000_000),
    ("an", "id", 200_000_000),
    ("photo", "id", 200_000_000),
    ("user", "id", 220_000_000),
    ("he", "lets", 180_000_000),
    ("she", "lets", 180_000_000),
    ("it", "lets", 220_000_000),
    ("that", "lets", 220_000_000),
]

CONVERSATIONAL_TRIGRAMS: list[tuple[str, str, str, int]] = [
    (BOS, "me", "too", 600_000_000),
    (BOS, "thank", "you", 700_000_000),
    (BOS, "good", "morning", 550_000_000),
    (BOS, "good", "night", 450_000_000),
    (BOS, "how", "are", 600_000_000),
    (BOS, "what", "time", 800_000_000),
    (BOS, "is", "there", 700_000_000),
    (BOS, "see", "you", 550_000_000),
    (BOS, "let", "me", 550_000_000),
    (BOS, "let's", "go", 500_000_000),
    (BOS, "sounds", "good", 450_000_000),
    (BOS, "no", "worries", 400_000_000),
    (BOS, "no", "problem", 450_000_000),
    (BOS, "on", "my", 450_000_000),
    (BOS, "i'm", "on", 400_000_000),
    (BOS, "i'm", "going", 600_000_000),
    (BOS, "i'm", "not", 600_000_000),
    (BOS, "i'm", "sorry", 550_000_000),
    (BOS, "i'll", "be", 600_000_000),
    (BOS, "i'd", "like", 500_000_000),
    (BOS, "i'd", "love", 500_000_000),
    (BOS, "we're", "going", 500_000_000),
    (BOS, "we'll", "be", 500_000_000),
    (BOS, "we'll", "see", 450_000_000),
    (BOS, "it's", "not", 550_000_000),
    (BOS, "it's", "going", 500_000_000),
    ("how", "are", "you", 950_000_000),
    ("thank", "you", "for", 800_000_000),
    ("thank", "you", "so", 700_000_000),
    ("you", "so", "much", 750_000_000),
    ("let", "me", "know", 950_000_000),
    ("let", "me", "see", 600_000_000),
    ("see", "you", "soon", 650_000_000),
    ("see", "you", "later", 600_000_000),
    ("see", "you", "there", 550_000_000),
    ("see", "you", "tomorrow", 500_000_000),
    ("on", "my", "way", 850_000_000),
    ("by", "the", "way", 850_000_000),
    ("it", "feels", "like", 650_000_000),
    ("still", "feels", "like", 450_000_000),
    ("i", "feel", "like", 850_000_000),
    ("it", "looks", "like", 800_000_000),
    ("it", "sounds", "like", 650_000_000),
    ("i", "don't", "know", 1_400_000_000),
    ("i", "don't", "think", 1_100_000_000),
    ("i", "don't", "want", 1_000_000_000),
    ("i", "don't", "have", 900_000_000),
    ("i", "don't", "need", 650_000_000),
    ("i", "don't", "like", 650_000_000),
    ("i", "don't", "mind", 550_000_000),
    ("i", "didn't", "know", 800_000_000),
    ("i", "can't", "wait", 750_000_000),
    ("i", "want", "to", 1_200_000_000),
    ("i", "need", "to", 1_000_000_000),
    ("i", "have", "to", 1_000_000_000),
    ("i", "would", "like", 850_000_000),
    ("would", "you", "like", 800_000_000),
    ("do", "you", "want", 900_000_000),
    ("do", "you", "know", 850_000_000),
    ("do", "you", "have", 850_000_000),
    ("do", "you", "think", 800_000_000),
    ("what", "do", "you", 950_000_000),
    ("i'm", "going", "to", 1_100_000_000),
    ("it's", "going", "to", 850_000_000),
    ("we're", "going", "to", 850_000_000),
    ("you're", "going", "to", 700_000_000),
    ("going", "to", "be", 1_100_000_000),
    ("going", "to", "get", 650_000_000),
    ("going", "to", "do", 650_000_000),
    ("i'll", "be", "there", 750_000_000),
    ("we'll", "be", "there", 600_000_000),
    ("we'll", "see", "you", 550_000_000),
    ("i'd", "like", "to", 850_000_000),
    ("i'd", "love", "to", 800_000_000),
    ("nice", "to", "meet", 650_000_000),
    ("to", "meet", "you", 650_000_000),
    ("as", "soon", "as", 800_000_000),
    ("a", "lot", "of", 1_000_000_000),
    ("one", "of", "the", 1_100_000_000),
    ("at", "the", "same", 800_000_000),
    ("the", "same", "time", 800_000_000),
    ("for", "the", "first", 750_000_000),
    ("in", "front", "of", 850_000_000),
    ("out", "of", "the", 900_000_000),
    ("at", "the", "end", 750_000_000),
    ("in", "the", "middle", 700_000_000),
    ("a", "little", "bit", 700_000_000),
    ("tell", "me", "to", 550_000_000),
    ("want", "me", "to", 650_000_000),
    ("wants", "me", "to", 500_000_000),
    ("asked", "me", "to", 550_000_000),
    ("told", "me", "to", 600_000_000),
    ("help", "me", "to", 450_000_000),
    ("to", "too", "much", 10),  # guard: never boost "to too"
    ("way", "too", "much", 550_000_000),
    ("is", "too", "much", 500_000_000),
    ("it's", "too", "late", 550_000_000),
    ("it's", "too", "bad", 450_000_000),
    ("me", "too", EOS, 650_000_000),
    ("you", "too", EOS, 550_000_000),
    ("and", "me", "too", 450_000_000),
    ("what", "time", "is", 650_000_000),
    ("in", "its", "own", 500_000_000),
    ("on", "its", "own", 550_000_000),
]


def load_allowed_words(english_txt: Path) -> set[str]:
    allowed = {"i", "a", BOS, EOS}
    allowed.update(CONTRACTION_JOINS.values())
    allowed.update("where's when's that'll it'll there'll what'll who'll y'all would've could've should've might've must've needn't mustn't".split())
    # Keep swipe-only spellings out of the phrase and tap models.
    for line in english_txt.read_text(encoding="utf-8").splitlines()[:46_280]:
        w = line.strip().lower()
        if w and w not in EXCLUDED_WORDS:
            allowed.add(w)
    return allowed


def normalize_gb_tokens(raw_tokens: list[str]) -> list[str]:
    """Rejoin Google Books split contractions like ['I', \"'m\", 'not'] -> [\"i'm\", 'not']."""
    tokens = [t.lower() for t in raw_tokens]
    out: list[str] = []
    i = 0
    while i < len(tokens):
        if i + 2 < len(tokens) and tokens[i + 1] == "'" and (tokens[i], "'" + tokens[i + 2]) in CONTRACTION_JOINS:
            out.append(CONTRACTION_JOINS[(tokens[i], "'" + tokens[i + 2])])
            i += 3
        elif i + 1 < len(tokens) and (tokens[i], tokens[i + 1]) in CONTRACTION_JOINS:
            out.append(CONTRACTION_JOINS[(tokens[i], tokens[i + 1])])
            i += 2
        else:
            out.append(tokens[i])
            i += 1
    return out


SINGLE_TOKEN_CONTRACTIONS = {
    "cannot": "can't",
}


def derive_contracted_variants(tokens: list[str]) -> list[list[str]]:
    """Also emit conversational contracted forms from formal phrases (e.g. 'do not' or 'cannot')."""
    variants: list[list[str]] = []
    for i, tok in enumerate(tokens):
        if tok in SINGLE_TOKEN_CONTRACTIONS:
            variants.append(tokens[:i] + [SINGLE_TOKEN_CONTRACTIONS[tok]] + tokens[i + 1:])
    for i in range(len(tokens) - 1):
        pair = (tokens[i], tokens[i + 1])
        if pair in FORMAL_TO_CONTRACTED:
            variants.append(tokens[:i] + [FORMAL_TO_CONTRACTED[pair]] + tokens[i + 2:])
    return variants


def is_valid_token(tok: str, allowed: set[str]) -> bool:
    if tok in (BOS, EOS):
        return True
    if tok not in allowed or tok in EXCLUDED_WORDS:
        return False
    return bool(re.fullmatch(r"[a-z']{1,24}", tok))


def quantize_log_prob(log_prob: float) -> int:
    if log_prob <= LOG_MIN:
        return 1
    if log_prob >= LOG_MAX:
        return 255
    scaled = (log_prob - LOG_MIN) / (LOG_MAX - LOG_MIN)
    return max(1, min(255, int(round(scaled * 254.0)) + 1))


def load_pos_masks(pos_csv: Path, allowed: set[str]) -> dict[str, int]:
    """Build per-word POS bitmask from Google Books 1grams_pos.csv."""
    word_pos_counts: dict[str, dict[int, int]] = defaultdict(lambda: defaultdict(int))
    if pos_csv.exists():
        with pos_csv.open(encoding="utf-8") as f:
            reader = csv.DictReader(f)
            for row in reader:
                ngram = row["ngram"]
                if "_" not in ngram:
                    continue
                word_part, pos_part = ngram.rsplit("_", 1)
                bit = UD_TO_BIT.get(pos_part)
                if bit is None:
                    continue
                w = word_part.lower()
                if w not in allowed:
                    continue
                freq = int(row["freq"])
                word_pos_counts[w][bit] += freq

    masks: dict[str, int] = {}
    for w, counts in word_pos_counts.items():
        total = sum(counts.values())
        if total <= 0:
            continue
        mask = 0
        # Keep any POS accounting for >= 12% of the word's occurrences.
        for bit, c in counts.items():
            if c / total >= 0.12:
                mask |= (1 << bit)
        if mask == 0:
            top_bit = max(counts.items(), key=lambda kv: kv[1])[0]
            mask = 1 << top_bit
        masks[w] = mask

    for w, override in POS_OVERRIDES.items():
        masks[w] = override
    return masks


def compute_pos_matrix(bigrams: dict[tuple[str, str], int], pos_masks: dict[str, int]) -> list[int]:
    """Compute an 8x8 POS-to-POS log-odds transition matrix scaled by 32 into Int8."""
    pair_counts = [[0.0] * 8 for _ in range(8)]
    left_counts = [0.0] * 8
    right_counts = [0.0] * 8
    grand_total = 0.0

    for (w1, w2), count in bigrams.items():
        if w1 in (BOS, EOS) or w2 in (BOS, EOS):
            continue
        m1 = pos_masks.get(w1, 0)
        m2 = pos_masks.get(w2, 0)
        if not m1 or not m2:
            continue
        b1s = [b for b in range(8) if m1 & (1 << b)]
        b2s = [b for b in range(8) if m2 & (1 << b)]
        share = float(count) / (len(b1s) * len(b2s))
        for b1 in b1s:
            for b2 in b2s:
                pair_counts[b1][b2] += share
                left_counts[b1] += share
                right_counts[b2] += share
                grand_total += share

    matrix: list[int] = []
    for b1 in range(8):
        for b2 in range(8):
            if grand_total > 0 and left_counts[b1] > 0 and right_counts[b2] > 0:
                p_joint = (pair_counts[b1][b2] + 1.0) / grand_total
                p_indep = (left_counts[b1] / grand_total) * (right_counts[b2] / grand_total)
                pmi = math.log(p_joint / max(p_indep, 1e-12))
                clamped = max(-1.5, min(1.5, pmi))
                matrix.append(max(-127, min(127, int(round(clamped * 32.0)))))
            else:
                matrix.append(0)
    return matrix


# Short logistical messages are sparse in both books and topic-driven chats.
# Give these common continuations a prior, using the same count scale as above.
MESSAGE_CONTINUATIONS = {
    "let's": "go see do meet get make try talk grab start plan say find check",
    "can you": "help send please tell check call get",
    "could you": "please send help let tell",
    "can we": "meet talk get go do",
    "please": "let send call check help",
    "please let": "me us",
    "let's meet": "at up tomorrow",
    "i'm on": "my the",
    "on my": "way phone own",
    "i'm running": "late behind",
    "running late": "for today",
    "be right": "back there",
    "i'll be": "there back right home",
    "i'll call": "you back",
    "call me": "back when later",
    "talk to": "you me",
    "to you": "later soon",
    "see you": "soon later there tomorrow",
    "i miss": "you it",
    "i love": "you it that",
    "happy": "birthday to new",
    "happy birthday": "to hope",
    "where are": "you we they",
    "what are": "you your we",
    "what time": "is are do should",
    "where's": "the my your",
    "how's it": "going looking",
    "thank you": "for so very",
    "thanks for": "the your helping letting",
    "hey": "there how everyone",
    "my": "own phone friend way",
    "your": "own phone name help",
    "are you": "going sure ready free",
    "have a": "good great nice",
    "we can": "do go meet try",
    "i want": "to you a",
    "want to": "go get see do",
    "need to": "get go do",
    "cup of": "coffee tea",
    "i think": "it's that we",
    "it's": "not a the going been just so raining",
    "we're": "going not almost ready",
    "i'll": "be see get let call",
    "i'd": "like love rather",
    "we'd": "like love better",
    "could've": "been done had",
    "would've": "been done liked",
    "should've": "been done said",
}


def add_message_counts(bigrams: dict, trigrams: dict) -> None:
    for history, choices in MESSAGE_CONTINUATIONS.items():
        for rank, word in enumerate(choices.split()):
            key = (*history.split(), word)
            counts = bigrams if len(key) == 2 else trigrams
            counts[key] = max(counts[key], int(950_000_000 / (1 + 0.30 * rank)))


def add_dialogue_counts(path: Path, allowed: set[str], bigrams: dict, trigrams: dict) -> None:
    """Blend repeated English chat patterns into the book counts, without storing messages."""
    # Count a phrase at most once per conversation. People repeat the same topic,
    # names and facts across turns. Requiring several independent conversations
    # also filters isolated misspellings. Keep the curated evidence for ambiguous
    # spellings that frequently lose their apostrophe in the chat data itself.
    noisy = {"lets", "its", "ill", "id", "wed", "well", "were", "hell", "shed", "shell"}
    vocabulary = allowed - noisy
    pairs = Counter()
    triples = Counter()
    token = re.compile(r"[a-z]+(?:'[a-z]+)*|[^\sa-z]+")
    for conversation in json.loads(path.read_text(encoding="utf-8")).values():
        seen_pairs = set()
        seen_triples = set()
        for turn in conversation["content"]:
            prev2, prev1 = None, BOS
            for word in token.findall(turn["message"].lower().replace("’", "'")):
                if word not in vocabulary:
                    # Unknown words and punctuation interrupt the chain. Never
                    # stitch together fragments on opposite sides of a gap.
                    prev2, prev1 = None, BOS if word in (".", "!", "?") else None
                    continue
                if prev1 is not None:
                    seen_pairs.add((prev1, word))
                    if prev2 is not None:
                        seen_triples.add((prev2, prev1, word))
                prev2, prev1 = prev1, word
        pairs.update(seen_pairs)
        triples.update(seen_triples)

    # Match the scale of the book counts while bounding the influence of
    # recurring conversation prompts. Sort ties for reproducible pruning.
    for counts, target in ((pairs, bigrams), (triples, trigrams)):
        for key in sorted(k for k, n in counts.items() if n >= 6):
            # Pairs need the cap to limit topic-specific vocabulary. A triple
            # already contributes at most once per conversation and has a more
            # specific history. Capping it again erased distinctions among the
            # most frequent continuations (e.g. twenty options after BOS + I).
            support = min(counts[key], 1_000) if len(key) == 2 else counts[key]
            target[key] += support * 1_000_000


def build_model(
    english_txt: Path,
    data_dir: Path,
    output_path: Path,
    max_bigrams: int = 95_000,
    max_trigrams: int = 50_000,
) -> None:
    allowed = load_allowed_words(english_txt)
    pos_masks = load_pos_masks(data_dir / "1grams_pos.csv", allowed)

    raw_bigrams: dict[tuple[str, str], int] = defaultdict(int)
    raw_trigrams: dict[tuple[str, str, str], int] = defaultdict(int)

    # 1. Load SymSpell 242k bigrams (high coverage across English vocabulary).
    symspell_path = data_dir / "symspell_bigrams.txt"
    if not symspell_path.exists():
        raise FileNotFoundError(f"Missing {symspell_path}")
    for line in symspell_path.read_text(encoding="utf-8").splitlines():
        parts = line.split()
        if len(parts) != 3:
            continue
        w1, w2 = parts[0].lower(), parts[1].lower()
        if is_valid_token(w1, allowed) and is_valid_token(w2, allowed):
            raw_bigrams[(w1, w2)] += int(parts[2])

    web_counts = dict(raw_bigrams)

    # 2. Load Google Books 2-grams, 3-grams, 4-grams (English + Fiction, weighted toward dialogue).
    gb_scale = 8.0  # align Google Books 2010-2019 scale with SymSpell total scale
    for filename, mult in [
        ("2grams_english.csv", 0.6 * gb_scale),
        ("2grams_english-fiction.csv", 1.2 * gb_scale),
    ]:
        p = data_dir / filename
        if not p.exists():
            continue
        with p.open(encoding="utf-8") as f:
            for row in csv.DictReader(f):
                freq = int(int(row["freq"]) * mult)
                toks = normalize_gb_tokens(row["ngram"].split())
                if len(toks) == 2 and all(is_valid_token(t, allowed) for t in toks):
                    raw_bigrams[(toks[0], toks[1])] += freq
                for variant in derive_contracted_variants(toks):
                    if len(variant) == 2 and all(is_valid_token(t, allowed) for t in variant):
                        raw_bigrams[(variant[0], variant[1])] += int(freq * 0.45)

    for filename, mult in [
        ("3grams_english.csv", 0.6 * gb_scale),
        ("3grams_english-fiction.csv", 1.4 * gb_scale),
    ]:
        p = data_dir / filename
        if not p.exists():
            continue
        with p.open(encoding="utf-8") as f:
            for row in csv.DictReader(f):
                freq = int(int(row["freq"]) * mult)
                toks = normalize_gb_tokens(row["ngram"].split())
                if len(toks) == 3 and all(is_valid_token(t, allowed) for t in toks):
                    raw_trigrams[(toks[0], toks[1], toks[2])] += freq
                    raw_bigrams[(toks[0], toks[1])] += freq // 3
                    raw_bigrams[(toks[1], toks[2])] += freq // 3
                elif len(toks) == 2 and all(is_valid_token(t, allowed) for t in toks):
                    # Rejoined contraction from a 3-gram like "I 'm not" -> ["i'm", "not"]!
                    raw_bigrams[(toks[0], toks[1])] += int(freq * 1.5)
                for variant in derive_contracted_variants(toks):
                    if len(variant) == 2 and all(is_valid_token(t, allowed) for t in variant):
                        raw_bigrams[(variant[0], variant[1])] += int(freq * 0.45)
                    elif len(variant) == 3 and all(is_valid_token(t, allowed) for t in variant):
                        raw_trigrams[(variant[0], variant[1], variant[2])] += int(freq * 0.45)
                        raw_bigrams[(variant[0], variant[1])] += int(freq * 0.25)
                        raw_bigrams[(variant[1], variant[2])] += int(freq * 0.25)

    for filename, mult in [
        ("4grams_english.csv", 0.6 * gb_scale),
        ("4grams_english-fiction.csv", 1.5 * gb_scale),
    ]:
        p = data_dir / filename
        if not p.exists():
            continue
        with p.open(encoding="utf-8") as f:
            for row in csv.DictReader(f):
                freq = int(int(row["freq"]) * mult)
                toks = normalize_gb_tokens(row["ngram"].split())
                if len(toks) == 3 and all(is_valid_token(t, allowed) for t in toks):
                    # Rejoined contraction from 4-gram like "I 'm going to" -> ["i'm", "going", "to"]!
                    raw_trigrams[(toks[0], toks[1], toks[2])] += int(freq * 2.0)
                    raw_bigrams[(toks[0], toks[1])] += freq
                    raw_bigrams[(toks[1], toks[2])] += freq
                elif len(toks) == 4 and all(is_valid_token(t, allowed) for t in toks):
                    raw_trigrams[(toks[0], toks[1], toks[2])] += freq
                    raw_trigrams[(toks[1], toks[2], toks[3])] += freq
                for variant in derive_contracted_variants(toks):
                    if len(variant) == 3 and all(is_valid_token(t, allowed) for t in variant):
                        raw_trigrams[(variant[0], variant[1], variant[2])] += int(freq * 0.65)
                        raw_bigrams[(variant[0], variant[1])] += int(freq * 0.4)
                        raw_bigrams[(variant[1], variant[2])] += int(freq * 0.4)
                    elif len(variant) == 4 and all(is_valid_token(t, allowed) for t in variant):
                        raw_trigrams[(variant[0], variant[1], variant[2])] += int(freq * 0.45)
                        raw_trigrams[(variant[1], variant[2], variant[3])] += int(freq * 0.45)

    add_dialogue_counts(data_dir / "train.json", allowed, raw_bigrams, raw_trigrams)

    # Extremely frequent web boilerplate like "please upgrade" and "my products"
    # otherwise beats ordinary prose. Keep these pairs as backoff evidence but
    # compress their counts unless another corpus also supports them.
    for pair, count in web_counts.items():
        if count == raw_bigrams[pair] and count > 60_000_000:
            raw_bigrams[pair] = 60_000_000 + int(10_000_000 * math.log(count / 60_000_000))
    add_message_counts(raw_bigrams, raw_trigrams)

    # 3. Blend in curated conversational phrases & contractions.
    for w1, w2, weight in CONVERSATIONAL_BIGRAMS:
        if is_valid_token(w1, allowed) and is_valid_token(w2, allowed):
            raw_bigrams[(w1, w2)] = max(raw_bigrams[(w1, w2)], weight)
    for w1, w2, w3, weight in CONVERSATIONAL_TRIGRAMS:
        if weight <= 10:
            raw_trigrams.pop((w1, w2, w3), None)
            continue
        if all(is_valid_token(t, allowed) for t in (w1, w2, w3)):
            raw_trigrams[(w1, w2, w3)] = max(raw_trigrams[(w1, w2, w3)], weight)

    # Compute FULL outgoing totals BEFORE pruning so conditional probabilities stay well-calibrated.
    bigram_totals: dict[str, int] = defaultdict(int)
    for (w1, _w2), count in raw_bigrams.items():
        bigram_totals[w1] += count

    trigram_totals: dict[tuple[str, str], int] = defaultdict(int)
    for (w1, w2, _w3), count in raw_trigrams.items():
        trigram_totals[(w1, w2)] += count

    # Also compute POS transition matrix from full unpruned bigrams.
    pos_matrix = compute_pos_matrix(raw_bigrams, pos_masks)

    # Prune bigrams while preserving:
    # (a) all curated conversational/<bos>/<eos> bigrams
    # (b) top 10 successors of the top 1,500 words (for rich next-word prediction)
    # (c) highest-count remaining bigrams up to max_bigrams.
    keep_bigrams: set[tuple[str, str]] = set()
    for w1, w2, _ in CONVERSATIONAL_BIGRAMS:
        if (w1, w2) in raw_bigrams:
            keep_bigrams.add((w1, w2))

    by_first: dict[str, list[tuple[str, int]]] = defaultdict(list)
    for (w1, w2), count in raw_bigrams.items():
        by_first[w1].append((w2, count))
    top_first_words = sorted(bigram_totals.keys(), key=lambda w: bigram_totals[w], reverse=True)[:1_500]
    for w1 in top_first_words:
        succs = sorted(by_first[w1], key=lambda item: item[1], reverse=True)[:10]
        for w2, _ in succs:
            keep_bigrams.add((w1, w2))

    remaining = sorted(
        ((pair, c) for pair, c in raw_bigrams.items() if pair not in keep_bigrams),
        key=lambda item: item[1],
        reverse=True,
    )
    budget = max(0, max_bigrams - len(keep_bigrams))
    for pair, _ in remaining[:budget]:
        keep_bigrams.add(pair)

    # Prune trigrams while keeping all curated conversational trigrams.
    keep_trigrams: set[tuple[str, str, str]] = set()
    for w1, w2, w3, weight in CONVERSATIONAL_TRIGRAMS:
        if weight > 10 and (w1, w2, w3) in raw_trigrams:
            keep_trigrams.add((w1, w2, w3))
    rem_tri = sorted(
        ((tri, c) for tri, c in raw_trigrams.items() if tri not in keep_trigrams),
        key=lambda item: item[1],
        reverse=True,
    )
    tri_budget = max(0, max_trigrams - len(keep_trigrams))
    for tri, _ in rem_tri[:tri_budget]:
        keep_trigrams.add(tri)

    # Build compact vocabulary (ID 0 = <bos>, ID 1 = <eos>, then sorted words).
    vocab_words: set[str] = set()
    for w1, w2 in keep_bigrams:
        vocab_words.add(w1)
        vocab_words.add(w2)
    for w1, w2, w3 in keep_trigrams:
        vocab_words.add(w1)
        vocab_words.add(w2)
        vocab_words.add(w3)
    # Also include top 6,000 POS-tagged words so POS fallback works even for rare content words.
    for w in sorted(pos_masks.keys()):
        if len(vocab_words) >= 14_000:
            break
        vocab_words.add(w)

    vocab_words.discard(BOS)
    vocab_words.discard(EOS)
    vocab = [BOS, EOS] + sorted(vocab_words)
    if len(vocab) > 65_535:
        raise ValueError(f"Vocab too large for UInt16: {len(vocab)}")
    word_to_id = {w: idx for idx, w in enumerate(vocab)}

    # Quantize conditional log probabilities with mild Laplace smoothing so rare heads aren't overconfident.
    alpha_bi = 120_000_000.0
    alpha_tri = 80_000_000.0

    encoded_bigrams: list[tuple[int, int, int]] = []
    for w1, w2 in keep_bigrams:
        count = raw_bigrams[(w1, w2)]
        total = bigram_totals[w1]
        # Don't over-smooth <bos> or <eos>, whose totals are already curated/large.
        smooth = 0.0 if w1 == BOS or w2 == EOS else alpha_bi
        prob = count / max(1.0, total + smooth)
        q = quantize_log_prob(math.log(max(prob, 1e-12)))
        encoded_bigrams.append((word_to_id[w1], word_to_id[w2], q))
    encoded_bigrams.sort(key=lambda item: (item[0], item[1]))

    encoded_trigrams: list[tuple[int, int, int, int]] = []
    for w1, w2, w3 in keep_trigrams:
        count = raw_trigrams[(w1, w2, w3)]
        # Normalize over continuations from the same observations. The much
        # larger web bigram source has no corresponding trigram observations.
        # Smooth sparse histories, including rare sentence openings.
        prob = count / (trigram_totals[(w1, w2)] + alpha_tri)
        q = quantize_log_prob(math.log(max(prob, 1e-12)))
        encoded_trigrams.append((word_to_id[w1], word_to_id[w2], word_to_id[w3], q))
    encoded_trigrams.sort(key=lambda item: (item[0], item[1], item[2]))

    # Serialize compact binary format.
    buf = bytearray()
    buf += struct.pack("<4sHIIIff", MAGIC, VERSION, len(vocab), len(encoded_bigrams), len(encoded_trigrams), LOG_MIN, LOG_MAX)
    buf += struct.pack("<64b", *pos_matrix)
    for w in vocab:
        buf.append(pos_masks.get(w, 0))
    for w in vocab:
        raw = w.encode("utf-8")
        if len(raw) > 255:
            raise ValueError(f"Word too long: {w}")
        buf.append(len(raw))
        buf += raw
    for w1_id, w2_id, q in encoded_bigrams:
        buf += struct.pack("<HHB", w1_id, w2_id, q)
    for w1_id, w2_id, w3_id, q in encoded_trigrams:
        buf += struct.pack("<HHHB", w1_id, w2_id, w3_id, q)

    output_path.write_bytes(buf)
    print(
        f"Wrote {output_path} ({len(buf):,} bytes): "
        f"{len(vocab):,} vocab, {len(encoded_bigrams):,} bigrams, {len(encoded_trigrams):,} trigrams"
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="Build Keyboard/ContextModel.bin")
    parser.add_argument("--data-dir", type=Path, required=True, help="Directory with downloaded source files")
    parser.add_argument(
        "--english",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "Keyboard/English.txt",
    )
    parser.add_argument(
        "--output",
        type=Path,
        default=Path(__file__).resolve().parents[1] / "Keyboard/ContextModel.bin",
    )
    parser.add_argument("--max-bigrams", type=int, default=95_000)
    parser.add_argument("--max-trigrams", type=int, default=50_000)
    args = parser.parse_args()
    build_model(args.english, args.data_dir, args.output, args.max_bigrams, args.max_trigrams)
    return 0


if __name__ == "__main__":
    sys.exit(main())
