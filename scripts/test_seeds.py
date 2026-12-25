#!/usr/bin/env python3
"""Tests for scripts/seeds.py.   python3 scripts/test_seeds.py"""
import copy
import io
import json
import os
import re
import shutil
import sys
import tempfile
import unittest
from contextlib import redirect_stdout

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import seeds  # noqa: E402


def entry(headword, example, homograph=None, **extra):
    e = {"headword": headword, "phonetic": "/x/", "cefr": "B1", "frequencyRank": 100,
         "senses": [{"partOfSpeech": "noun", "definition": "a thing", "translations": {"zh": "东西"},
                     "examples": [{"text": example, "translations": {"zh": "例句。"}}]}]}
    if homograph:
        e = {"headword": headword, "homograph": homograph, **{k: v for k, v in e.items() if k != "headword"}}
    e.update(extra)
    return e


def pack(name, entries, version=1):
    return {"packName": name, "version": version, "languageCode": "en",
            "deck": {"name": name, "summary": "s"}, "entries": entries}


class EnrichTests(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.mkdtemp()
        self.packs = {
            "en_core_a1_a2": pack("en_core_a1_a2", [entry("book", "I read a book.")]),
            "en_core_b1_b2": pack("en_core_b1_b2", [
                entry("budget", "We are over budget."),
                entry("bow", "Take a bow.", homograph=2),
                entry("lend", "Lend me a pen."),
            ], version=3),
            "en_core_c1": pack("en_core_c1", [entry("mandate", "The committee has a mandate to improve school meals.")]),
        }
        for name, p in self.packs.items():
            with open(os.path.join(self.dir, name + ".json"), "w", encoding="utf-8") as f:
                json.dump(p, f, ensure_ascii=False, indent=1)
                f.write("\n")

    def tearDown(self):
        shutil.rmtree(self.dir)

    def write_patch(self, body, name="p.json"):
        path = os.path.join(self.dir, name)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(body, f, ensure_ascii=False)
        return path

    def run_enrich(self, *paths):
        out = io.StringIO()
        with redirect_stdout(out):
            code = seeds.cmd_enrich(list(paths), "en", seeds_dir=self.dir)
        return code, out.getvalue()

    def read(self, name):
        with open(os.path.join(self.dir, name + ".json"), encoding="utf-8") as f:
            return f.read()

    def test_adds_replaces_tags_and_is_idempotent(self):
        patch = self.write_patch({"entries": [
            {"headword": "mandate", "tags": ["law-politics", "business"], "examples": [
                {"sense": 1, "replace": "The committee has a mandate to improve school meals.",
                 "text": "The new government has a clear mandate for tax reform.", "zh": "新政府获得了推行税制改革的明确授权。"},
                {"sense": 1, "text": "Shareholders gave the board a mandate to sell the unit.", "zh": "股东授权董事会出售该部门。"},
            ]},
            {"headword": "lend", "examples": [
                {"sense": 1, "text": "The bank lent them half the price.", "zh": "银行借给他们一半的房款。",
                 "cloze": "The bank {{lent}} them half the price."}]},
        ]})
        untouched_before = self.read("en_core_a1_a2")
        code, out = self.run_enrich(patch)
        self.assertEqual(code, 0, out)
        c1 = json.loads(self.read("en_core_c1"))
        self.assertEqual(c1["version"], 2)
        m = c1["entries"][0]
        self.assertEqual(m["tags"], ["law-politics", "business"])
        self.assertEqual(list(m)[:5], ["headword", "phonetic", "cefr", "frequencyRank", "tags"])
        texts = [x["text"] for x in m["senses"][0]["examples"]]
        self.assertEqual(texts, ["The new government has a clear mandate for tax reform.",
                                 "Shareholders gave the board a mandate to sell the unit."])
        b = json.loads(self.read("en_core_b1_b2"))
        self.assertEqual(b["version"], 4)
        self.assertEqual(b["entries"][2]["senses"][0]["examples"][1]["cloze"], "The bank {{lent}} them half the price.")
        # Untouched pack: same bytes, same version.
        self.assertEqual(self.read("en_core_a1_a2"), untouched_before)

        snapshot = {n: self.read(n) for n in self.packs}
        code, out = self.run_enrich(patch)
        self.assertEqual(code, 0, out)
        self.assertEqual({n: self.read(n) for n in self.packs}, snapshot)
        self.assertIn("unchanged", out)

    def test_untouched_entries_keep_their_bytes(self):
        patch = self.write_patch({"entries": [{"headword": "budget", "tags": ["finance"]}]})
        before = self.read("en_core_b1_b2")
        self.assertEqual(self.run_enrich(patch)[0], 0)
        after = self.read("en_core_b1_b2")
        removed = [l for l in before.splitlines() if l not in after.splitlines()]
        self.assertEqual(removed, [' "version": 3,'])

    def test_homograph_identifies_entry(self):
        ok = self.write_patch({"entries": [{"headword": "bow", "homograph": 2, "tags": ["culture-arts"]}]})
        self.assertEqual(self.run_enrich(ok)[0], 0)
        bad = self.write_patch({"entries": [{"headword": "bow", "tags": ["culture-arts"]}]}, "bad.json")
        code, out = self.run_enrich(bad)
        self.assertEqual(code, 1)
        self.assertIn("no such entry", out)

    def assertRejected(self, body, message):
        before = {n: self.read(n) for n in self.packs}
        code, out = self.run_enrich(self.write_patch(body))
        self.assertEqual(code, 1, out)
        self.assertIn(message, out)
        self.assertEqual({n: self.read(n) for n in self.packs}, before, "nothing may be written")

    def test_rejects_unknown_entry(self):
        self.assertRejected({"entries": [{"headword": "zebra", "tags": ["nature"]}]}, "no such entry")

    def test_rejects_unknown_tag(self):
        self.assertRejected({"entries": [{"headword": "budget", "tags": ["money"]}]}, "unknown tags")

    def test_rejects_too_many_tags(self):
        self.assertRejected({"entries": [{"headword": "budget", "tags": ["finance", "business", "home"]}]},
                            "tags must be")

    def test_rejects_example_without_zh(self):
        self.assertRejected({"entries": [{"headword": "budget", "examples": [
            {"sense": 1, "text": "The budget is tight this quarter.", "zh": ""}]}]}, "zh translation missing")

    def test_rejects_unblankable_second_example(self):
        # Only the first example of sense 1 was ever checked; every added one must be.
        self.assertRejected({"entries": [{"headword": "lend", "examples": [
            {"sense": 1, "text": "The bank lent them the money.", "zh": "银行把钱借给了他们。"}]}]},
            "cannot blank")

    def test_rejects_bad_cloze(self):
        self.assertRejected({"entries": [{"headword": "lend", "examples": [
            {"sense": 1, "text": "The bank lent them the money.", "zh": "银行借钱给他们。",
             "cloze": "The bank {{lent}} them money."}]}]}, "cloze must equal text")

    def test_rejects_missing_replace_target(self):
        self.assertRejected({"entries": [{"headword": "budget", "examples": [
            {"sense": 1, "replace": "Not there.", "text": "The budget is tight.", "zh": "预算很紧。"}]}]},
            "no example")

    def test_rejects_missing_sense(self):
        self.assertRejected({"entries": [{"headword": "budget", "examples": [
            {"sense": 2, "text": "The budget is tight.", "zh": "预算很紧。"}]}]}, "does not exist")

    def test_one_bad_patch_blocks_all(self):
        self.write_patch({"entries": [{"headword": "budget", "tags": ["finance"]}]}, "a.json")
        self.write_patch({"entries": [{"headword": "budget", "tags": ["nope"]}]}, "b.json")
        before = self.read("en_core_b1_b2")
        code, _ = self.run_enrich(os.path.join(self.dir, "a.json"), os.path.join(self.dir, "b.json"))
        self.assertEqual(code, 1)
        self.assertEqual(self.read("en_core_b1_b2"), before)

    def test_changed_translation_updates_in_place(self):
        add = {"sense": 1, "text": "The budget is tight this quarter.", "zh": "这个季度预算很紧。"}
        self.assertEqual(self.run_enrich(self.write_patch({"entries": [{"headword": "budget", "examples": [add]}]}))[0], 0)
        add2 = dict(add, zh="本季度预算吃紧。")
        self.assertEqual(self.run_enrich(self.write_patch({"entries": [{"headword": "budget", "examples": [add2]}]}))[0], 0)
        exs = json.loads(self.read("en_core_b1_b2"))["entries"][0]["senses"][0]["examples"]
        self.assertEqual(len(exs), 2)
        self.assertEqual(exs[1]["translations"]["zh"], "本季度预算吃紧。")


class IntroRankTests(unittest.TestCase):
    def check(self, entries):
        with tempfile.TemporaryDirectory() as tmp:
            path = os.path.join(tmp, "pack.json")
            with open(path, "w", encoding="utf-8") as f:
                json.dump(pack("p", entries), f)
            out = io.StringIO()
            with redirect_stdout(out):
                code = seeds.cmd_check([path], "en")
            return code, out.getvalue()

    def test_optional_and_unique(self):
        code, out = self.check([entry("book", "I read a book.", introRank=1),
                                entry("budget", "We are over budget.", introRank=2),
                                entry("lend", "Lend me a pen.")])
        self.assertEqual(code, 0, out)

    def test_rejects_repeat_within_a_pack(self):
        code, out = self.check([entry("book", "I read a book.", introRank=1),
                                entry("budget", "We are over budget.", introRank=1)])
        self.assertEqual(code, 1)
        self.assertIn("introRank 1 is already used by 'book'", out)

    def test_rejects_values_that_are_not_positive_integers(self):
        for bad in (0, -3, "1", 1.5, True, None):
            code, out = self.check([entry("book", "I read a book.", introRank=bad)])
            self.assertEqual(code, 1, repr(bad))
            self.assertIn("introRank must be an int", out)

    def test_bundled_starter_packs_rank_120_words(self):
        for lang in ("th", "fr"):
            with open(os.path.join(seeds.SEEDS, lang + "_starter.json"), encoding="utf-8") as f:
                ranks = sorted(e["introRank"] for e in json.load(f)["entries"] if "introRank" in e)
            self.assertEqual(ranks, list(range(1, 121)), lang)


class RepositoryTests(unittest.TestCase):
    def test_swift_display_names_match_topics(self):
        topics = seeds.load_topics()
        with open(os.path.join(seeds.ROOT, "VocabLoop", "Core", "Models", "TopicTag.swift"), encoding="utf-8") as f:
            swift = f.read()
        pairs = dict(re.findall(r'"([a-z-]+)": "([^"]+)"', swift))
        self.assertEqual(pairs, topics)

    def test_bundled_packs_are_in_sync_with_patches(self):
        """Every committed patch applies cleanly and has already been applied."""
        for lang in seeds.PACKS_BY_LANG:
            patch_dir = os.path.join(seeds.ENRICH, lang)
            if not os.path.isdir(patch_dir):
                continue
            tmp = tempfile.mkdtemp()
            try:
                for name in seeds.PACKS_BY_LANG[lang]:
                    shutil.copy(os.path.join(seeds.SEEDS, name + ".json"), tmp)
                out = io.StringIO()
                with redirect_stdout(out):
                    code = seeds.cmd_enrich([patch_dir], lang, seeds_dir=tmp)
                self.assertEqual(code, 0, out.getvalue())
                for name in seeds.PACKS_BY_LANG[lang]:
                    with open(os.path.join(tmp, name + ".json"), encoding="utf-8") as a, \
                            open(os.path.join(seeds.SEEDS, name + ".json"), encoding="utf-8") as b:
                        self.assertEqual(a.read(), b.read(), f"{name}: run `seeds.py enrich --lang {lang}`")
            finally:
                shutil.rmtree(tmp)

    def test_bundled_tags_are_known(self):
        topics = seeds.load_topics()
        for lang, packs in seeds.PACKS_BY_LANG.items():
            if not os.path.isdir(os.path.join(seeds.ENRICH, lang)):
                continue
            for name in packs:
                with open(os.path.join(seeds.SEEDS, name + ".json"), encoding="utf-8") as f:
                    for e in json.load(f)["entries"]:
                        for t in e.get("tags") or []:
                            self.assertIn(t, topics, f"{name}: {e['headword']}")


if __name__ == "__main__":
    unittest.main()
