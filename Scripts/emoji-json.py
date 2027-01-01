#!/usr/bin/env python3
"""Packaging/emoji.json from github/gemoji's db/emoji.json (MIT, its notice in Packaging/gemoji-LICENSE.txt), the English
keywords of Unicode's CLDR (Unicode License v3, its notice in Packaging/CLDR-LICENSE.txt) and Pilot's own words for
emoji (Scripts/emoji-words.txt).

Each emoji keeps gemoji's order and is trimmed to its emoji (e), its name (n), its aliases and tags but the name itself
as sorted keywords (k) and its category (c), which the emoji grid heads its blocks with (EmojiSearch, EmojiGrid). Then
what people mean by it: our own words with the emoji's place on their line (o), and the words of CLDR's keywords that
neither its name nor gemoji holds (w, one string).

    cldr=https://raw.githubusercontent.com/unicode-org/cldr-json/49.1.0/cldr-json
    curl -sSfLo /tmp/gemoji.json https://raw.githubusercontent.com/github/gemoji/master/db/emoji.json
    curl -sSfLo /tmp/cldr.json $cldr/cldr-annotations-full/annotations/en/annotations.json
    curl -sSfLo /tmp/cldr-derived.json $cldr/cldr-annotations-derived-full/annotationsDerived/en/annotations.json
    python3 Scripts/emoji-json.py /tmp/gemoji.json /tmp/cldr.json /tmp/cldr-derived.json > Packaging/emoji.json
"""
import json
import os
import re
import sys


def load(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def words(text):
    """Lower-case words, split as EmojiSearch.words splits what is typed."""
    return [w for w in re.split(r"[\W_]+", text.lower()) if w]


def bare(emoji):
    """Without the emoji-style mark, which CLDR leaves out and an editor may drop."""
    return emoji.replace("\ufe0f", "")


def own_words(path, known):
    """{bare emoji: {word: place}}; a word on two lines or an emoji gemoji lacks stops the run."""
    own, seen = {}, {}
    with open(path, encoding="utf-8") as f:
        for number, line in enumerate(f, 1):
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            typed, found = line.rsplit(":", 1)
            glyphs = [bare(e) for e in found.split()]
            unknown = [e for e in glyphs if e not in known]
            if unknown or len(set(glyphs)) != len(glyphs):
                sys.exit(f"{path}:{number}: an emoji twice, or not gemoji's: {unknown or glyphs}")
            for word in (" ".join(words(w)) for w in typed.split(",")):
                if len(word) < 2 or word in seen:
                    sys.exit(f"{path}:{number}: '{word}' is on line {seen.get(word)} too, or too short to search for")
                seen[word] = number
                for place, e in enumerate(glyphs):
                    own.setdefault(e, {})[word] = place
    return own


gemoji = load(sys.argv[1])
cldr = {**load(sys.argv[3])["annotationsDerived"]["annotations"], **load(sys.argv[2])["annotations"]["annotations"]}
cldr = {bare(e): entry.get("default", []) for e, entry in cldr.items()}
own = own_words(os.path.join(os.path.dirname(os.path.abspath(__file__)), "emoji-words.txt"), {bare(g["emoji"]) for g in gemoji})

trimmed = []
for g in gemoji:
    e, keywords = bare(g["emoji"]), sorted(set(g["aliases"] + g["tags"]) - {g["description"]})
    held = set(words(" ".join([g["description"]] + keywords)))
    # A letter or a clock's digits alone are no word anyone searches by.
    extra = sorted({w for k in cldr.get(e, []) for w in words(k) if len(w) > 1 and not re.fullmatch(r"\d{1,2}", w)} - held)
    row = {"e": g["emoji"], "n": g["description"], "k": keywords, "c": g["category"]}
    if e in own:
        row["o"] = own[e]
    if extra:
        row["w"] = " ".join(extra)
    trimmed.append(row)
sys.stdout.write(json.dumps(trimmed, ensure_ascii=False, separators=(",", ":")))
