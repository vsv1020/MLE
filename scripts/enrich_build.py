#!/usr/bin/env python3
"""Compile compact authoring files into enrich patches (see `seeds.py enrich`).

    python3 scripts/enrich_build.py --lang fr [--seeds DIR] SRC.txt OUT.json

One line per operation, fields separated by "|":

    hw[#h] | tags              | TEXT | ZH     set tags (comma-separated; "-" leaves them) and,
                                               if TEXT/ZH are given, add an example to sense 1
    hw[#h] | =S.M              | TEXT | ZH     replace example M of sense S (quotes its current text)
    hw[#h] | +S                | TEXT | ZH     add an example to sense S

Lines starting with "//" are comments. Write the blanked form inline as {{form}} when the app
cannot blank the headword by itself (French matches the exact headword token only, so
conjugated, agreed, elided and multi-word forms need it); English gets a blank added
automatically when the headword appears verbatim. Straight double quotes in ZH become “”.

Replace targets are read from --seeds (default: the bundled packs). Point it at the packs as
released (e.g. a `git show` copy of the base commit) so that every replace quotes released text
even after the patches have been applied once.
"""
import argparse
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import seeds  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lang", default="en")
    ap.add_argument("--seeds", default=seeds.SEEDS)
    ap.add_argument("src")
    ap.add_argument("out")
    a = ap.parse_args()
    lang = a.lang

    idx = {}
    for name in seeds.PACKS_BY_LANG[lang]:
        with open(os.path.join(a.seeds, name + ".json"), encoding="utf-8") as f:
            for e in json.load(f)["entries"]:
                idx[seeds.entry_key(e["headword"], e.get("homograph", 1), lang)] = e

    entries, order, errs = {}, [], 0
    with open(a.src, encoding="utf-8") as f:
        lines = f.read().splitlines()
    for ln, line in enumerate(lines, 1):
        if not line.strip() or line.startswith("//"):
            continue
        parts = [x.strip() for x in line.split("|")]
        hwf, hom = parts[0], 1
        if "#" in hwf:
            hwf, h = hwf.split("#")
            hom = int(h)
        e = idx.get(seeds.entry_key(hwf, hom, lang))
        if e is None:
            print(f"{ln}: unknown {hwf}#{hom}")
            errs += 1
            continue
        k = (seeds.fold(hwf), hom)
        if k not in entries:
            entries[k] = {"headword": e["headword"], **({"homograph": hom} if hom != 1 else {})}
            order.append(k)
        ent = entries[k]
        op = parts[1] if len(parts) > 1 else ""
        sense, repl = 1, None
        if op.startswith("="):
            s, m = op[1:].split(".")
            sense = int(s)
            try:
                repl = e["senses"][sense - 1]["examples"][int(m) - 1]["text"]
            except (IndexError, KeyError):
                print(f"{ln}: no example {op} for {hwf}")
                errs += 1
                continue
        elif op.startswith("+"):
            sense = int(op[1:])
        elif op != "-":
            ent["tags"] = [t.strip() for t in op.split(",") if t.strip()]
        if len(parts) >= 4:
            text, zh = parts[2], parts[3]
            ex = {"sense": sense}
            if repl:
                ex["replace"] = repl
            cloze = None
            if "{{" in text:
                if text.count("{{") != 1 or text.count("}}") != 1:
                    print(f"{ln}: exactly one {{{{…}}}} blank per example: {text}")
                    errs += 1
                cloze = text
                text = text.replace("{{", "").replace("}}", "")
            q = [0]

            def curly(_):
                q[0] += 1
                return "“" if q[0] % 2 else "”"

            ex["text"] = text
            ex["zh"] = re.sub('"', curly, zh)
            if not cloze and not seeds.example_has_target(e["headword"], {"text": text}, lang):
                m = re.search(re.escape(e["headword"]), text, re.I) if lang == "en" else None
                if m:
                    cloze = text[:m.start()] + "{{" + m.group(0) + "}}" + text[m.end():]
                else:
                    print(f"{ln}: cannot blank {hwf}: {text}")
                    errs += 1
            if cloze:
                ex["cloze"] = cloze
            ent.setdefault("examples", []).append(ex)
        elif len(parts) != 2:
            print(f"{ln}: bad field count")
            errs += 1
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump({"entries": [entries[k] for k in order]}, f, ensure_ascii=False, indent=1)
        f.write("\n")
    print(f"{a.src}: {len(order)} entries, {errs} errors")
    return 1 if errs else 0


if __name__ == "__main__":
    sys.exit(main())
