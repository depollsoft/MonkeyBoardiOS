#!/usr/bin/env python3
"""Train an offline English next-word model. The keyboard ships only the quantized weights.

Inputs are English.txt, Topical-Chat conversations/train.json and the
hand-written English phrase lists here and in prepare-context-model.py.
See Keyboard/Words.md for sources, training and evaluation instructions.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
import struct
from collections import Counter
from pathlib import Path
from runpy import run_path

import numpy as np
import torch
from torch import nn


TRAIN_SHA256 = "39a079d8464ea5f44f0fd78dbc85fd4eed96303347cbf4f9301f823e3c0f437f"
SPECIAL = ["<bos>", "<unk>", "<num>", "<comma>"]
BOS, UNKNOWN, NUMBER, CLAUSE = range(len(SPECIAL))
# Match EnglishPredictor.history. Keep punctuation until address and
# sentence boundaries are known. Lowercasing first loses "Thanks.Now".
CHUNKS = re.compile(r'[\r\n\v\f\x85\u2028\u2029]+|[^\s\[\](){}“”"]+')
PARTS = re.compile(r"[.!?…,;:—–]|[^.!?…,;:—–-]+")
DOMAIN = re.compile(r"[A-Za-z0-9]\.[a-z0-9]")
RULES = run_path(str(Path(__file__).with_name("prepare-context-model.py")))
CONTRACTIONS = set(RULES["CONTRACTION_JOINS"].values()) | set(
    "it'd where's when's that'll it'll there'll what'll who'll y'all would've could've "
    "should've might've must've needn't mustn't ain't".split()
)
LITERALS = set("ill id lets its well were wed hell shell shed".split())
SEED = 36
HISTORY = 8
EMBEDDING = 64
HIDDEN = 384
FEATURES = 96
EPOCHS = 15
BATCH = 1024


# Short, original examples for everyday messages. Each line lists a
# history followed by equally weighted choices for the next word.
MESSAGE_EXAMPLES = """
she'll -> be get have see call
he'll -> be get have see call
he'd -> like love rather
she'd -> like love rather
it'd -> be make take
in <num> -> minutes days hours years
for <num> -> years days months hours
at <num> -> pm am
i will be -> there home late back at
i'll be there -> in soon at
i will be there -> in soon at
i'll be there in -> a about ten five
i'll be home -> in soon by late
i will call -> you back
i'll call you -> back later when tomorrow
i can call -> you back
can you call -> me when
can you pick -> up me
can you send -> me the it
could you send -> me the it
can you let -> me us
can i get -> a the some
can i call -> you back
i need you to -> know help call
i wanted to -> ask tell see check
i just wanted to -> say see ask check let
i just wanted to say -> thank hi hello thanks
i was wondering -> if what how
i was wondering if -> you we i
i was thinking about -> you it going
i'm going to -> be the get go make
i'm going to be -> late there a
i am going to be -> late there a
i'm on my -> way phone
i'm on my way -> home to now back
on my way -> home to now back
i just got -> home back a off
i just got home -> from and
i'm leaving -> now work in
i'm at -> the work home
i'm at the -> store airport office
i'm almost -> there done home
i'm stuck -> in at
i'll see you -> tomorrow soon later at
see you in -> a the ten five
see you at -> the home work
see you tomorrow -> morning at night
talk to you -> soon later tomorrow
i'll talk to -> you them
let me know -> if when what how
please let me know -> if when what
let me know when -> you you're
let me know if -> you that it
let me know what -> you time
let's go -> to for out
let's get -> together started some
let's grab -> lunch dinner coffee
let's have -> a dinner lunch
let's meet at -> the my your
let's try -> to it again
what time do -> you we
what time are -> you we
what time is -> it the
what time should -> we i
what time works -> for best
what are you -> doing up going
what are you doing -> today tonight tomorrow
what do you want -> to for me
what do you think -> about of
what do you want to -> do eat see
what do you -> think want mean need
how are you -> doing feeling today
how are you doing -> today now
how was -> your the it
how was your -> day weekend trip
how did -> you it that
how long will -> it you
when can -> we i you
where are you -> going at now
are you still -> there coming going here
are you free -> today tonight tomorrow
are you going to -> be the come
are we -> still going ready
are we still -> on going meeting
do you have -> a any time
do you have time -> to for
do you want to -> go come meet get
do you want me -> to or
would you like to -> go come meet
i would like to -> know see get make
i would love to -> see go come
we should -> go get meet try
should we -> go get meet
can we meet -> at tomorrow today
can we talk -> about later
does that -> work sound make
does that work -> for with
that works -> for great
that sounds -> great good like
sounds good -> to thanks
i need to get -> some a back
i need a -> new little few
i have a -> question few lot
i have been -> trying working looking
i am really -> sorry happy excited glad
i'm so -> sorry happy glad excited
i'm sorry -> about for i
i'm sorry i -> was didn't can't
i don't feel -> like well good
i can't wait to -> see hear try
looking forward to -> seeing it the
i hope you -> have are had feel
i hope you're -> doing feeling having
i hope you have -> a fun
have a great -> day weekend time night
have a good -> day night time
good morning -> how everyone hope
thank you so -> much
thank you for -> the your helping letting
thanks so much -> for i
thanks for letting -> me us
thank you for letting -> me us
thank you for your -> help time support
as soon as -> i you we possible
as soon as i -> get can know
i think we -> should can need
i don't think i -> can have will
i didn't get -> a to the
i don't know if -> you i we
i don't know what -> to i you
"""


def tokens(message):
    """Yield whole tokens including sentence and clause markers.

    >>> list(tokens("Meet Zoë at a@example.com"))
    ['meet', '<unk>', 'at', '<unk>']
    >>> list(tokens("Discuss 'the plan.' Now I"))
    ['discuss', 'the', 'plan', '<bos>', 'now', 'i']
    >>> list(tokens("Thanks.Now I’m here"))
    ['thanks', '<bos>', 'now', "i'm", 'here']
    >>> list(tokens("A well-known site, foo-bar.example.com has 25%"))
    ['a', 'well', 'known', 'site', '<comma>', '<unk>', 'has', '<num>']
    """
    message = message.replace("‘", "'").replace("’", "'")
    for chunk in CHUNKS.findall(message):
        if chunk.isspace():
            yield SPECIAL[BOS]
            continue
        if "@" in chunk or "://" in chunk or chunk.lower().startswith("www.") or DOMAIN.search(chunk):
            # Retain only punctuation outside the address.
            core = chunk.rstrip("'.!?…,;:—–")
            chunk = "@" + chunk[len(core):]
        for part in PARTS.findall(chunk):
            if part[0] in ".!?…":
                yield SPECIAL[BOS]
            elif part[0] in ",;:—–":
                yield SPECIAL[CLAUSE]
            else:
                word = part.strip("'")
                if not word:
                    continue
                number = word.strip("$£€%")
                if number.isascii() and number.isdigit():
                    yield SPECIAL[NUMBER]
                elif word.isascii() and all(c.isalpha() or c == "'" for c in word):
                    yield word.lower()
                else:
                    yield SPECIAL[UNKNOWN]


def messages(conversation):
    for turn in conversation["content"]:
        yield turn["message"]


def vocabulary(lexicon, conversations):
    # Count support by conversation, including a small set of common
    # lexicon entries even when absent from the article discussions.
    # Keep the same ranks as the keyboard. Exclude subtitle fragments
    # and use the supported apostrophized form for "wont".
    excluded = RULES["EXCLUDED_WORDS"] | {"wont", "ofthe", "forthe", "foryou", "ifyou", "thankyou"}
    allowed = (set(lexicon) | CONTRACTIONS | {"i", "a"}) - excluded
    frequency, support = Counter(), Counter()
    for conversation in conversations.values():
        seen = set()
        for message in messages(conversation):
            for token in tokens(message):
                if token in allowed:
                    seen.add(token)
                    frequency[token] += 1
        support.update(seen)
    words = SPECIAL + ["i", "a"] + [
        w for i, w in enumerate(lexicon)
        if w in allowed and (support[w] >= 6 or i < 1500 or w in LITERALS)
    ]
    words.extend(sorted(CONTRACTIONS.difference(words)))
    ranks = {word: i for i, word in enumerate(lexicon)}
    ranks["a"] = ranks["i"] = 1
    # Mix token frequency, conversation coverage and a rank-based fallback.
    # Normalize each source first so the weights don't depend on corpus size.
    token_total = sum(frequency.values())
    support_total = sum(support.values())
    rank_total = sum(1 / (ranks.get(w, 1500) + 6) for w in words)
    priors = [
        math.log(0.60 * frequency[w] / token_total + 0.15 * support[w] / support_total +
                 0.25 / (rank_total * (ranks.get(w, 1500) + 6)))
        for w in words
    ]
    return words, frequency, priors


def examples(words, conversations):
    ids = {word: i for i, word in enumerate(words)}
    if len(ids) != len(words) or len(ids) > 65535:
        raise ValueError("Expected a unique vocabulary with 16-bit word IDs")
    # Match EnglishPredictor's input normalization. Preserve real words
    # such as "ill" and "well". Use the common contraction for "wont".
    for word in words:
        if "'" in word:
            ids.setdefault(word.replace("'", ""), ids[word])
    rows = []
    for conversation in conversations.values():
        for message in messages(conversation):
            history = [BOS] * HISTORY
            for token in tokens(message):
                index = ids.get(token, UNKNOWN)
                if index == BOS:
                    history = [BOS] * HISTORY
                    continue
                if index == CLAUSE and history[-1] == CLAUSE:
                    continue
                if index >= len(SPECIAL):
                    rows.append(history + [index])
                history = history[1:] + [index]
                if len(rows) == 100_000:
                    yield np.array(rows, dtype=np.int32)
                    rows = []
    if rows:
        yield np.array(rows, dtype=np.int32)
    yield message_examples(ids)


def message_examples(ids):
    # Sample short message contexts from the hand-authored text priors
    # already used by the n-gram model. They offset topic-heavy conversations.
    pairs, triples = Counter(), Counter()
    RULES["add_message_counts"](pairs, triples)
    for left, right, weight in RULES["CONVERSATIONAL_BIGRAMS"]:
        pairs[left, right] = max(weight, pairs[left, right])
    for first, second, word, weight in RULES["CONVERSATIONAL_TRIGRAMS"]:
        triples[first, second, word] = max(weight, triples[first, second, word])
    rows = []
    for phrase, count in [*pairs.items(), *triples.items()]:
        if any(word not in ids for word in phrase):
            continue
        repeats = min(800, count // (3_000_000 if len(phrase) == 2 else 1_200_000))
        example = [BOS] * (HISTORY + 1 - len(phrase)) + [ids[word] for word in phrase]
        # A short phrase can occur mid-sentence as well as at the start.
        interior = repeats // 4
        rows.extend([example] * (repeats - interior))
        example = example.copy()
        example[-len(phrase) - 1] = UNKNOWN
        rows.extend([example] * interior)
    for line in MESSAGE_EXAMPLES.strip().splitlines():
        history, choices = line.split(" -> ")
        context = [ids.get(w, UNKNOWN) for w in history.split()]
        prefix = ([BOS] * HISTORY + context)[-HISTORY:]
        continuations = choices.split()
        for word in continuations:
            if word not in ids:
                raise ValueError(f"Unknown message completion {word}")
            rows.extend([prefix + [ids[word]]] * (300 // len(continuations)))
    return np.array(rows, dtype=np.int32)


class Predictor(nn.Module):
    def __init__(self, words, frequency):
        super().__init__()
        self.emb = nn.Embedding(len(words), EMBEDDING)
        self.n = nn.Sequential(
            nn.Flatten(), nn.Linear(EMBEDDING * HISTORY, HIDDEN),
            nn.ReLU(), nn.Dropout(0.23), nn.Linear(HIDDEN, FEATURES), nn.Tanh(),
        )
        self.out = nn.Linear(FEATURES, len(words))
        nn.init.normal_(self.emb.weight, std=0.2)
        with torch.no_grad():
            self.out.bias.copy_(torch.tensor([math.log(frequency[w] + 5) - 6 for w in words]))

    def forward(self, x):
        inputs = self.emb(x)
        if self.training:
            # A keyboard often has to predict after names and incomplete words.
            mask = (torch.rand((*x.shape, 1), device=x.device) < 0.035) & (x[:, :, None] >= len(SPECIAL))
            inputs = torch.where(mask, self.emb.weight[UNKNOWN], inputs)
        return self.out(self.n(inputs))


def train(words, frequency, conversations, device):
    torch.manual_seed(SEED)
    rng = np.random.default_rng(SEED)
    model = Predictor(words, frequency).to(device)
    data = np.concatenate(list(examples(words, conversations)))
    print(f"{len(words)} tokens, {len(data)} training targets")
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.002)
    for epoch in range(1, EPOCHS + 1):
        if epoch > EPOCHS * 0.68:
            for group in optimizer.param_groups:
                group["lr"] *= 0.60
        batches = torch.from_numpy(data[rng.permutation(len(data))]).long().to(device).split(BATCH)
        loss_sum = 0
        for batch in batches:
            logits = model(batch[:, :-1])
            loss = nn.functional.cross_entropy(logits, batch[:, -1])
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            optimizer.step()
            loss_sum += loss.detach()
        print(f"Epoch {epoch}/{EPOCHS}, loss {loss_sum.item() / len(batches):.5f}", flush=True)
    return model.cpu().eval()


def export(model, words, priors, output):
    # Little endian, row-major. A per-row scale keeps small word vectors
    # precise when the largest weights are quantized to signed bytes.
    data = bytearray(struct.pack("<4s6H", b"MKWP", 2, HISTORY, EMBEDDING, HIDDEN, FEATURES, len(words)))

    def floats(array):
        data.extend(np.asarray(array, dtype="<f4").tobytes())

    def quantized(weight):
        matrix = weight.detach().numpy()
        scale = np.maximum(np.max(np.abs(matrix), axis=1, keepdims=True), 1e-8) / 127
        floats(scale)
        data.extend(np.rint(matrix / scale).clip(-127, 127).astype(np.int8).tobytes())

    for word in words:
        raw = word.encode("ascii")
        if not 1 <= len(raw) <= 32:
            raise ValueError(f"Invalid vocabulary entry {word!r}")
        data.append(len(raw))
        data.extend(raw)
    floats(priors)
    quantized(model.emb.weight)
    for layer in (model.n[1], model.n[4], model.out):
        quantized(layer.weight)
        floats(layer.bias.detach().numpy())
    output.write_bytes(data)
    print(f"Wrote {output}, {len(data):,} bytes, SHA256 {hashlib.sha256(data).hexdigest()}")


if __name__ == "__main__":
    root = Path(__file__).resolve().parents[1]
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("train", type=Path, help="Pinned Topical-Chat train.json")
    parser.add_argument("--english", type=Path, default=root / "Keyboard/English.txt")
    parser.add_argument("--output", type=Path, default=root / "Keyboard/EnglishPredictor.bin")
    parser.add_argument("--device", choices=["cpu", "mps"], default="cpu")
    args = parser.parse_args()
    raw = args.train.read_bytes()
    if hashlib.sha256(raw).hexdigest() != TRAIN_SHA256:
        raise ValueError("Expected the pinned training split (see Keyboard/Words.md)")
    torch.set_num_threads(4)
    torch.use_deterministic_algorithms(args.device == "cpu")
    corpus = json.loads(raw)
    # The swipe-only supplement is outside the predictor's training vocabulary.
    lex = args.english.read_text(encoding="utf-8").lower().splitlines()[:46_280]
    words, frequency, priors = vocabulary(lex, corpus)
    model = train(words, frequency, corpus, args.device)
    export(model, words, priors, args.output)
