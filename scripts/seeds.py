#!/usr/bin/env python3
"""Validate and merge word-pack content (English, French, Thai).

    python3 scripts/seeds.py check [--lang en|fr|th] FILE...    # validate chunk files (JSON arrays)
    python3 scripts/seeds.py merge [--lang en|fr|th] CHUNK_DIR  # merge chunks into VocabLoop/Resources/Seeds
    python3 scripts/seeds.py enrich [--lang en|fr|th] [--dry-run] [PATCH...]
                                     # apply enrichment patches (default: content/enrich/<lang>/*.json)

--lang defaults to en.

A chunk file is a JSON array of entries in the SeedEntry shape (see SeedPack.swift). Its level is
taken from each entry's "cefr". "introRank" is optional: the order the beginner track introduces
words in, an integer of 1 or more, unique within a pack. Merge keeps every entry already in the packs, drops invalid or
duplicate entries (a word judged at two levels goes to the lower one), sorts by frequency rank and
bumps each pack's version so installed apps re-import it.

Enrich edits entries that are already in the packs: it sets topic tags (from TOPICS, the fixed
vocabulary in content/enrich/topics.json), adds examples to a sense and replaces examples. A patch
file is a JSON object:

    {"entries": [
      {"headword": "mandate", "homograph": 1,            # homograph optional, defaults to 1
       "tags": ["law-politics", "business"],             # optional; sets the entry's tags exactly
       "examples": [                                     # optional
         {"sense": 1, "text": "...", "zh": "..."},                     # add (appended to the sense)
         {"sense": 1, "text": "...", "zh": "...", "cloze": "... {{form}} ..."},
         {"sense": 1, "replace": "old example text", "text": "...", "zh": "..."}   # replace in place
       ]}
    ]}

Entries are found the way merge identifies them (folded headword + homograph) in any pack of the
language. Every patch is validated before anything is written: unknown entries, unknown tags,
missing translations and examples the app cannot blank are errors, and nothing is written if any
patch has one. Re-running a patch changes nothing; a pack's version is bumped only when its
content changed, and untouched entries keep their bytes, so diffs stay reviewable.
"""
import glob
import json
import unicodedata
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SEEDS = os.path.join(ROOT, "VocabLoop", "Resources", "Seeds")

PACKS_BY_LANG = {
    "en": {
        "en_core_a1_a2": {"A1", "A2"},
        "en_core_b1_b2": {"B1", "B2"},
        "en_core_c1": {"C1", "C2"},
    },
    # The starter packs keep their names (installed decks are keyed by slug) and hold A1–A2,
    # like en_core_a1_a2; B1–B2 and C1 are Plus packs, as in English.
    "fr": {"fr_starter": {"A1", "A2"}, "fr_core_b1_b2": {"B1", "B2"}, "fr_core_c1": {"C1", "C2"}},
    "th": {"th_starter": {"A1", "A2"}, "th_core_b1_b2": {"B1", "B2"}, "th_core_c1": {"C1", "C2"}},
}
PACKS = PACKS_BY_LANG["en"]

HEADWORD_PATTERNS = {
    "en": r"[a-z][a-z' -]*[a-z]|[a-z]",
    # Lower-case French letters, with the apostrophes, hyphens and spaces of
    # "aujourd'hui", "peut-être" and "pomme de terre".
    "fr": r"[a-zàâäçéèêëîïôöùûüÿœæ][a-zàâäçéèêëîïôöùûüÿœæ' -]*[a-zàâäçéèêëîïôöùûüÿœæ]|[a-zàâäçéèêëîïôöùûüÿœæ]",
    # Thai script only (U+0E00–U+0E7F), spaces allowed inside.
    "th": r"[\u0E00-\u0E7F][\u0E00-\u0E7F ]*[\u0E00-\u0E7F]|[\u0E00-\u0E7F]",
}
LEVEL_ORDER = ["A1", "A2", "B1", "B2", "C1", "C2"]
POS = {
    "noun", "verb", "adjective", "adverb", "preposition", "conjunction", "pronoun",
    "determiner", "interjection", "phrasal verb", "idiom", "phrase", "number", "modal verb",
    "auxiliary verb", "article", "exclamation", "particle", "classifier",
}


def surface_forms(headword):
    """Mirror of ClozeMasker.surfaceForms(.englishSuffixes)."""
    base = headword.lower()
    forms = {base}
    if len(base) <= 2:
        return forms
    forms |= {base + s for s in ("s", "es", "ed", "d", "ing", "er", "est")}
    if base.endswith("e"):
        stem = base[:-1]
        forms |= {stem + s for s in ("ing", "ed", "er", "est")}
    if base.endswith("y"):
        stem = base[:-1]
        forms |= {stem + s for s in ("ies", "ied", "ier", "iest")}
    if len(base) >= 3:
        last, middle, first = base[-1], base[-2], base[-3]
        if last not in "aeiouwxy" and middle in "aeiou" and first not in "aeiou":
            forms |= {base + last + s for s in ("ed", "ing", "er", "est")}
    return forms


def fold(text):
    """Mirror of ClozeMasker.fold: case- and diacritic-insensitive."""
    decomposed = unicodedata.normalize("NFD", text.lower())
    return "".join(c for c in decomposed if not unicodedata.combining(c)).strip()


def example_has_target(headword, example, lang="en"):
    if "cloze" in example and example["cloze"]:
        return "{{" in example["cloze"]
    if lang == "th":
        # Thai has no spaces between words: ClozeMasker searches for the headword as a substring.
        return headword in example["text"]
    if lang == "fr":
        # exactOnly: a whole token equal to the headword (apostrophes are word characters, so
        # "l'eau" does not contain the token "eau"). A multi-word headword needs an authored blank.
        if " " in headword:
            return False
        tokens = re.findall(r"[\w'\u2019]+", example["text"])
        return any(fold(t) == fold(headword) for t in tokens)
    text = example["text"].lower()
    if " " in headword:
        # ClozeMasker matches single tokens only, so a phrase always needs an authored blank.
        return False
    # Apostrophes count as word characters in ClozeMasker, so a quote mark glued to a word
    # ('Yes) hides it — mirror that rather than being more forgiving than the app.
    tokens = re.findall(r"[a-z']+", text)
    forms = surface_forms(headword)
    return any(t in forms for t in tokens)


def check_entry(e, lang="en"):
    """Return a list of problems (empty when valid)."""
    p = []
    hw = e.get("headword")
    if not isinstance(hw, str) or not hw.strip() or hw != hw.strip():
        return ["missing or untrimmed headword"]
    if not re.fullmatch(HEADWORD_PATTERNS[lang], hw):
        p.append({"th": "headword must be Thai script",
                  "fr": "headword must be lower-case French letters (spaces, hyphens, apostrophes allowed)"}
                 .get(lang, "headword must be lower-case letters (spaces, hyphens, apostrophes allowed)"))
    ph = e.get("phonetic")
    if lang == "th":
        # Thai uses a romanisation (RTGS-style, no tone marks) rather than IPA.
        if not isinstance(ph, str) or not re.fullmatch(r"[a-z][a-z' -]*", ph):
            p.append("phonetic must be a lower-case romanisation like 'sawatdi'")
        tone = (e.get("grammarNotes") or {}).get("toneMarks")
        if not isinstance(tone, str) or "·" not in tone:
            p.append("grammarNotes.toneMarks required, like 'sa-wàt-dii · 低, 低, 中'")
    elif not isinstance(ph, str) or not re.fullmatch(r"/[^/]+/", ph):
        p.append("phonetic must look like /.../")
    if e.get("cefr") not in LEVEL_ORDER:
        p.append("cefr must be one of A1..C2")
    r = e.get("frequencyRank")
    if not isinstance(r, int) or not 1 <= r <= 40000:
        p.append("frequencyRank must be an int 1..40000")
    if "introRank" in e:
        i = e["introRank"]
        if not isinstance(i, int) or isinstance(i, bool) or i < 1:
            p.append("introRank must be an int of 1 or more")
    senses = e.get("senses")
    if not isinstance(senses, list) or not senses:
        return p + ["at least one sense required"]
    for i, s in enumerate(senses):
        tag = f"sense {i + 1}"
        if s.get("partOfSpeech") not in POS:
            p.append(f"{tag}: partOfSpeech {s.get('partOfSpeech')!r} not in {sorted(POS)}")
        if not isinstance(s.get("definition"), str) or len(s["definition"].strip()) < 3:
            p.append(f"{tag}: definition missing")
        zh = (s.get("translations") or {}).get("zh")
        if not isinstance(zh, str) or not zh.strip():
            p.append(f"{tag}: translations.zh missing")
        examples = s.get("examples")
        if i == 0 and (not isinstance(examples, list) or not examples):
            p.append(f"{tag}: at least one example required")
            continue
        for j, ex in enumerate(examples or []):
            if not isinstance(ex.get("text"), str) or not ex["text"].strip():
                p.append(f"{tag} example {j + 1}: text missing")
                continue
            if not (ex.get("translations") or {}).get("zh"):
                p.append(f"{tag} example {j + 1}: translations.zh missing")
            if "reading" in ex and (not isinstance(ex["reading"], str) or not ex["reading"].strip()):
                p.append(f"{tag} example {j + 1}: reading must be a non-empty string")
            if ex.get("cloze"):
                stripped = ex["cloze"].replace("{{", "").replace("}}", "")
                if stripped != ex["text"] or ex["cloze"].count("{{") != 1:
                    p.append(f"{tag} example {j + 1}: cloze must equal text with exactly one {{{{…}}}}")
        first = (senses[0].get("examples") or [None])[0]
        if i == 0 and first and first.get("text") and not example_has_target(hw, first, lang):
            p.append("first example does not contain the headword or a regular inflection "
                     "(rephrase, or add \"cloze\" marking the irregular form)")
    return p


def load(path):
    with open(path, encoding="utf-8") as f:
        data = json.load(f)
    if isinstance(data, dict):
        data = data.get("entries", [])
    return data


def cmd_check(paths, lang="en"):
    bad = 0
    total = 0
    seen = {}
    ranks = {}  # (pack or chunk file, introRank) → headword
    for path in paths:
        for e in load(path):
            total += 1
            problems = check_entry(e, lang)
            hw = e.get("headword")
            # The app's stable ID folds case and accents (Entry.normalize), so "ou" and "où"
            # collide unless one carries a homograph number. Thai tone marks are not folded.
            key = (hw if lang == "th" else fold(hw or ""), e.get("homograph", 1))
            if key in seen:
                problems.append(f"duplicate of the entry in {seen[key]} (same headword once accents are ignored; "
                                "add \"homograph\": 2 if both are needed)")
            seen.setdefault(key, os.path.basename(path))
            rank = e.get("introRank")
            if isinstance(rank, int) and not isinstance(rank, bool):
                if (path, rank) in ranks:
                    problems.append(f"introRank {rank} is already used by {ranks[(path, rank)]!r}")
                ranks.setdefault((path, rank), hw)
            if problems:
                bad += 1
                print(f"{os.path.basename(path)}: {hw!r}: " + "; ".join(problems))
    print(f"{total} entries, {bad} with problems")
    return 1 if bad else 0


def cmd_merge(chunk_dir, lang="en"):
    PACKS = PACKS_BY_LANG[lang]
    packs = {}
    for name in PACKS:
        with open(os.path.join(SEEDS, name + ".json"), encoding="utf-8") as f:
            packs[name] = json.load(f)

    def pack_for(level):
        return next(n for n, levels in PACKS.items() if level in levels)

    # The app's identity for an entry: headword folded like Entry.normalize (accents and case,
    # but not Thai tone marks), plus the homograph number — so poste (job, homograph 2) is a
    # different word from la poste.
    def key(e):
        hw = e["headword"]
        return (hw if lang == "th" else fold(hw), e.get("homograph", 1))

    # Existing content always wins: it was reviewed by hand.
    owner = {}
    for name, pack in packs.items():
        for e in pack["entries"]:
            owner[key(e)] = name

    candidates = {}
    rejected = 0
    for path in sorted(glob.glob(os.path.join(chunk_dir, "*.json"))):
        for e in load(path):
            if check_entry(e, lang):
                rejected += 1
                continue
            k = key(e)
            if k in owner:
                continue
            prev = candidates.get(k)
            if prev is None or LEVEL_ORDER.index(e["cefr"]) < LEVEL_ORDER.index(prev["cefr"]):
                candidates[k] = e

    added = {n: 0 for n in PACKS}
    for _, e in candidates.items():
        name = pack_for(e["cefr"])
        packs[name]["entries"].append(e)
        added[name] += 1

    for name, pack in packs.items():
        pack["entries"].sort(key=lambda e: (e.get("frequencyRank") or 10**9, e["headword"]))
        pack["version"] = pack["version"] + 1
        with open(os.path.join(SEEDS, name + ".json"), "w", encoding="utf-8") as f:
            json.dump(pack, f, ensure_ascii=False, indent=1)
            f.write("\n")
        print(f"{name}: +{added[name]} → {len(pack['entries'])} entries (v{pack['version']})")
    print(f"rejected {rejected} invalid entries")


ENRICH = os.path.join(ROOT, "content", "enrich")


def load_topics():
    """The fixed topic vocabulary shared by every language: {tag: Chinese display name}."""
    with open(os.path.join(ENRICH, "topics.json"), encoding="utf-8") as f:
        return json.load(f)["topics"]


MAX_TAGS = 2


def entry_key(headword, homograph, lang):
    return (headword if lang == "th" else fold(headword), homograph or 1)


def word_count(text, lang):
    if lang == "th":
        return None
    return len(re.findall(r"[\w'\u2019-]+", text))


def _example_obj(op):
    ex = {"text": op["text"], "translations": {"zh": op["zh"]}}
    if op.get("cloze"):
        ex["cloze"] = op["cloze"]
    return ex


def _with_tags(entry, tags):
    """The entry with its tags set, keeping key order (tags go after frequencyRank, as in the
    hand-written entries)."""
    if "tags" in entry:
        out = dict(entry)
        out["tags"] = list(tags)
        return out
    out = {}
    placed = False
    for k, v in entry.items():
        if k in ("grammarNotes", "senses") and not placed:
            out["tags"] = list(tags)
            placed = True
        out[k] = v
    if not placed:
        out["tags"] = list(tags)
    return out


def enrich_packs(packs, patches, lang, topics):
    """Apply patches to packs ({name: pack dict}) in place.

    patches: [(source name, patch dict)]. Returns (errors, warnings, stats). When errors is
    non-empty the packs may be partly modified and must not be written.
    """
    errors, warnings = [], []
    stats = {"tags": 0, "added": 0, "replaced": 0, "updated": 0}
    index = {}
    for name, pack in packs.items():
        for i, e in enumerate(pack["entries"]):
            index[entry_key(e["headword"], e.get("homograph", 1), lang)] = (name, i)
    all_texts = {}
    for name, pack in packs.items():
        for e in pack["entries"]:
            for s in e["senses"]:
                for ex in s.get("examples") or []:
                    all_texts.setdefault(ex["text"], e["headword"])

    for src, patch in patches:
        items = patch.get("entries") if isinstance(patch, dict) else None
        if not isinstance(items, list):
            errors.append(f"{src}: a patch is an object with an \"entries\" array")
            continue
        for item in items:
            hw = item.get("headword")
            where = f"{src}: {hw!r}"
            if not isinstance(hw, str):
                errors.append(f"{src}: entry without a headword")
                continue
            hom = item.get("homograph", 1)
            loc = index.get(entry_key(hw, hom, lang))
            if loc is None:
                errors.append(f"{where}: no such entry (homograph {hom}) in the {lang} packs")
                continue
            unknown = set(item) - {"headword", "homograph", "tags", "examples", "note"}
            if unknown:
                errors.append(f"{where}: unknown keys {sorted(unknown)}")
            name, i = loc
            entry = packs[name]["entries"][i]
            before = json.dumps(entry, ensure_ascii=False, sort_keys=True)

            if "tags" in item:
                tags = item["tags"]
                if (not isinstance(tags, list) or not tags or len(tags) > MAX_TAGS
                        or len(set(tags)) != len(tags)):
                    errors.append(f"{where}: tags must be 1–{MAX_TAGS} distinct topics")
                else:
                    bad = [t for t in tags if t not in topics]
                    if bad:
                        errors.append(f"{where}: unknown tags {bad}; use one of {sorted(topics)}")
                    elif entry.get("tags") != tags:
                        entry = _with_tags(entry, tags)
                        stats["tags"] += 1

            for op in item.get("examples") or []:
                n = op.get("sense", 1)
                if not isinstance(n, int) or not 1 <= n <= len(entry["senses"]):
                    errors.append(f"{where}: sense {n!r} does not exist")
                    continue
                text, zh = op.get("text"), op.get("zh")
                if not isinstance(text, str) or not text.strip() or text != text.strip():
                    errors.append(f"{where}: example text missing or untrimmed")
                    continue
                if not isinstance(zh, str) or not zh.strip():
                    errors.append(f"{where}: {text!r}: zh translation missing")
                    continue
                cloze = op.get("cloze")
                if cloze is not None:
                    if (not isinstance(cloze, str) or cloze.count("{{") != 1
                            or cloze.replace("{{", "").replace("}}", "") != text):
                        errors.append(f"{where}: {text!r}: cloze must equal text with exactly one {{{{…}}}}")
                        continue
                new_ex = _example_obj(op)
                if not example_has_target(entry["headword"], new_ex, lang):
                    errors.append(f"{where}: {text!r}: the app cannot blank the headword here "
                                  "(rephrase, or add \"cloze\" marking the form used)")
                    continue
                wc = word_count(text, lang)
                if wc is not None and not 4 <= wc <= 20:
                    warnings.append(f"{where}: {text!r}: {wc} words")
                sense = dict(entry["senses"][n - 1])
                exs = list(sense.get("examples") or [])
                texts = [x["text"] for x in exs]
                # A patch carries no romanization: keep the one the same sentence already has.
                if text in texts and exs[texts.index(text)].get("reading"):
                    new_ex = {**new_ex, "reading": exs[texts.index(text)]["reading"]}
                if "replace" in op:
                    old = op["replace"]
                    if old in texts:
                        if text in texts and text != old:
                            errors.append(f"{where}: {text!r} is already an example of sense {n}")
                            continue
                        j = texts.index(old)
                        if exs[j] != new_ex:
                            exs[j] = new_ex
                            stats["replaced" if text != old else "updated"] += 1
                    elif text in texts:
                        j = texts.index(text)
                        if exs[j] != new_ex:
                            exs[j] = new_ex
                            stats["updated"] += 1
                    else:
                        errors.append(f"{where}: sense {n} has no example {old!r} to replace")
                        continue
                else:
                    if text in texts:
                        j = texts.index(text)
                        if exs[j] != new_ex:
                            exs[j] = new_ex
                            stats["updated"] += 1
                    else:
                        owner = all_texts.get(text)
                        if owner is not None and owner != entry["headword"]:
                            warnings.append(f"{where}: {text!r} is also an example of {owner!r}")
                        exs.append(new_ex)
                        all_texts.setdefault(text, entry["headword"])
                        stats["added"] += 1
                sense["examples"] = exs
                senses = list(entry["senses"])
                senses[n - 1] = sense
                entry = dict(entry)
                entry["senses"] = senses

            if json.dumps(entry, ensure_ascii=False, sort_keys=True) != before:
                for problem in check_entry(entry, lang):
                    errors.append(f"{where}: {problem}")
                packs[name]["entries"][i] = entry
    return errors, warnings, stats


def cmd_enrich(paths, lang="en", dry_run=False, seeds_dir=None):
    seeds_dir = seeds_dir or SEEDS
    if not paths:
        paths = [os.path.join(ENRICH, lang)]
    files = []
    for path in paths:
        if os.path.isdir(path):
            files += sorted(glob.glob(os.path.join(path, "*.json")))
        else:
            files.append(path)
    patches = []
    for path in files:
        with open(path, encoding="utf-8") as f:
            patches.append((os.path.basename(path), json.load(f)))
    topics = load_topics()
    packs, originals = {}, {}
    for name in PACKS_BY_LANG[lang]:
        with open(os.path.join(seeds_dir, name + ".json"), encoding="utf-8") as f:
            originals[name] = f.read()
        packs[name] = json.loads(originals[name])
    errors, warnings, stats = enrich_packs(packs, patches, lang, topics)
    for w in warnings:
        print("warning: " + w)
    if errors:
        for e in errors:
            print("error: " + e)
        print(f"{len(errors)} errors in {len(files)} patch files; nothing written")
        return 1
    for name, pack in packs.items():
        body = json.loads(originals[name])
        body["version"] = pack["version"]
        if json.dumps(body, ensure_ascii=False) == json.dumps(pack, ensure_ascii=False):
            print(f"{name}: unchanged (v{pack['version']})")
            continue
        pack["version"] += 1
        if not dry_run:
            with open(os.path.join(seeds_dir, name + ".json"), "w", encoding="utf-8") as f:
                json.dump(pack, f, ensure_ascii=False, indent=1)
                f.write("\n")
        print(f"{name}: changed → v{pack['version']}" + (" (dry run)" if dry_run else ""))
    print(f"{len(files)} patch files: {stats['tags']} entries retagged, {stats['added']} examples added, "
          f"{stats['replaced']} replaced, {stats['updated']} updated")
    return 0


if __name__ == "__main__":
    args = sys.argv[1:]
    lang = "en"
    if len(args) >= 2 and args[1] == "--lang":
        lang = args[2] if len(args) > 2 else ""
        args = [args[0]] + args[3:]
    dry_run = "--dry-run" in args
    args = [a for a in args if a != "--dry-run"]
    if lang not in PACKS_BY_LANG:
        print(f"unknown --lang {lang!r}; use one of {sorted(PACKS_BY_LANG)}")
        sys.exit(2)
    if len(args) >= 2 and args[0] == "check":
        sys.exit(cmd_check(args[1:], lang))
    if len(args) >= 1 and args[0] == "enrich":
        sys.exit(cmd_enrich(args[1:], lang, dry_run))
    if len(args) == 2 and args[0] == "merge":
        cmd_merge(args[1], lang)
    else:
        print(__doc__)
        sys.exit(2)
