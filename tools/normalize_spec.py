#!/usr/bin/env python3
"""Stage 2: normalise data/spec.json -> data/spec.norm.json and verify byte/bit coverage.

- classifies reserved fields, cleans names, parses value ranges (signed, enums, lookups)
- expands "Same as ..." copy / repeat blocks (shifting byte offsets and parameter-change IDs)
- applies a short, documented ERRATA list for typos in Korg's published spec
- verifies every dump byte is accounted for (field / name / fx / reserved) with no bit overlap

Exit code 1 if errors (gaps, overlaps, unresolved copies) are found in the requested tables.
"""
import copy, json, re, sys, pathlib

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
from parse_spec import parse_values  # noqa: E402

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "data" / "spec.json"
OUT = ROOT / "data" / "spec.norm.json"

DUMP_TABLES = ["1", "2", "3", "4", "7", "8", "10"]
COMBI_TO_MULTI_ID_SHIFT = 0x19   # Multi parameter-change IDs = Combination IDs + 0x19 (25) for the shared blocks

# Typos in the published spec, each justified from the spec itself. Verified against hardware at gate G2.
ERRATA = [
    {"table": "1", "match": {"name": "LOW SAMPLE NO.", "byte": 138}, "set": {"bits_msb": [0, 5]},
     "reason": "MSB listed as b0~~6 but bit 6 is LOW REVERSE; HI SAMPLE NO. (same layout) says b0~~5."},
]


def nbytes(f):
    return f.get("nbytes", 1)


def width_bits(f):
    if f.get("bits"):
        lo, hi = f["bits"]
        return hi - lo + 1
    return 8 * nbytes(f)


def prep(f):
    if f["kind"] == "field":
        if re.search(r"reserved", f["name"], re.I):
            f["kind"] = "reserved"
        else:
            f["width"] = width_bits(f)
            f["values"] = parse_values(f.get("data", ""), f["width"])
            if "only for X50" in f.get("data", ""):
                f["device"] = "X50"
            elif "only for microX" in f.get("data", ""):
                f["device"] = "microX"
            if "OSC1 only" in f.get("data", ""):
                f["osc1_only"] = True
    elif f["kind"] == "name":
        f["name"] = re.split(r"\(Head\)", f["text"], flags=re.I)[0].strip() or "NAME"
    f.pop("_cont", None)
    return f


def apply_errata(table, fields):
    applied = []
    for e in ERRATA:
        if e["table"] != table:
            continue
        for f in fields:
            if all(f.get(k) == v for k, v in e["match"].items()):
                f.update(e["set"])
                f.setdefault("errata", []).append(e["reason"])
                applied.append({"match": e["match"], "reason": e["reason"]})
    return applied


def pid(p):
    """first numeric parameter id, if this para is a plain [id, sub] list"""
    if isinstance(p, list) and p and isinstance(p[0], int):
        return p[0]
    if isinstance(p, dict) and "alt" in p:
        return p["alt"][0]
    return None


def shift_para(p, did):
    if isinstance(p, list) and p and isinstance(p[0], int):
        return [p[0] + did] + p[1:]
    if isinstance(p, dict) and "alt" in p:
        return {"alt": [p["alt"][0] + did, p["alt"][1]]}
    return p


def sortkey(f):
    return (f["byte"] if f.get("byte") is not None else -1, f["bits"][0] if f.get("bits") else 0)


def retitle(section, dest_section, r):
    """Section label for the r-th (0-based) repeat of a block."""
    for pat in (r"TIMBRE (\d+)", r"TRACK (\d+)", r"STEP (\d+)"):
        m = re.search(pat, section)
        if m:
            return section[:m.start(1)] + str(int(m.group(1)) + r + 1).zfill(len(m.group(1))) + section[m.end(1):]
    return f"{dest_section or section} #{r + 2}".strip()


def expand(fields, done):
    fields = sorted(fields, key=sortkey)
    out, notes = [], []
    for f in fields:
        if f["kind"] != "copy":
            out.append(f)
            continue
        a, b = f.get("src", [None, None])
        if a is None and f.get("src_text") and re.search(r"tone 00", f["src_text"], re.I):
            a = b = f["byte"] - 1
        if a is None:
            out.append({**f, "kind": "unresolved_copy"})
            continue
        # destination extent: trust the stated byte count and the END number (start numbers carry typos)
        start, end = f["byte"], f["end"]
        slen0 = (b - a + 1) if a is not None else 0
        if f.get("count") and f["count"] != end - start + 1 and slen0 and (end - start + 1) % slen0 != 0:
            notes.append(f"copy block {start}~{end}: stated {f['count']} bytes; start corrected to {end - f['count'] + 1}")
            start = end - f["count"] + 1
        total = end - start + 1
        pool = done[str(f["src_table"])] if f.get("src_table") else out
        src = [g for g in pool if g["kind"] in ("field", "reserved", "name", "fx") and a <= g["byte"] <= b]
        slen = b - a + 1
        reps = total // slen if total % slen == 0 else 1
        dest_p = f["paras"][0] if f.get("paras") else None
        dest_last = f["paras"][-1] if f.get("paras") else None
        src_subs = sorted({g["para"][1] for g in src if isinstance(g.get("para"), list) and len(g["para"]) == 2
                           and isinstance(g["para"][0], int)} |
                          {g["para"]["sub"] for g in src if isinstance(g.get("para"), dict) and "sub" in g["para"]})
        stride = sub_base = 0
        if reps > 1 and src_subs and isinstance(dest_p, (list, dict)) and isinstance(dest_last, (list, dict)):
            ds = dest_p["sub"] if isinstance(dest_p, dict) else (dest_p[1] if len(dest_p) > 1 else None)
            de = dest_last["sub"] if isinstance(dest_last, dict) else (dest_last[1] if len(dest_last) > 1 else None)
            if ds is not None and de is not None and (de - ds + 1) == reps * len(src_subs):
                stride, sub_base = len(src_subs), ds - src_subs[0]
        src_ids = [pid(g.get("para")) for g in src if pid(g.get("para")) is not None]
        dest_id = dest_p[0] if isinstance(dest_p, list) and dest_p and isinstance(dest_p[0], int) else None
        if f.get("src_table") == 2:
            did = COMBI_TO_MULTI_ID_SHIFT
        else:
            did = (dest_id - min(src_ids)) if (dest_id is not None and src_ids and reps == 1) else 0
        base_sec = src[0]["section"] if src else ""
        if f.get("alt_side"):      # Drumkit LOWER block: PARA No. is the right-hand side of 'x/y'; HIGHER keeps the left
            for g in src:
                if isinstance(g.get("para"), dict) and "alt" in g["para"]:
                    g["_alt"] = g["para"]["alt"]
                    g["para"] = [g["_alt"][0]]
        for r in range(reps):
            for g in src:
                c = copy.deepcopy(g)
                if f.get("src_table") == 2 and c.get("kind") == "fx" and c.get("paras"):
                    # effect-parameter blocks are addressed like fields: Multi ID = Combination ID + 0x19 (verified on hardware)
                    c["paras"] = [shift_para(x, did) if isinstance(x, list) else x for x in c["paras"]]
                c["byte"] += start - a + r * slen
                if "end" in c:
                    c["end"] += start - a + r * slen
                if f.get("alt_side") and "_alt" in c:
                    c["para"] = [c["_alt"][1]]
                p = c.get("para")
                if reps == 1 and p is not None and not f.get("alt_side"):
                    c["para"] = shift_para(p, did)
                elif reps > 1 and p is not None:
                    if stride:
                        if isinstance(p, dict) and "sub" in p:
                            p["sub"] += r * stride + sub_base
                        elif isinstance(p, list) and len(p) == 2:
                            p[1] += r * stride + sub_base
                    elif isinstance(p, dict) and "idx" in p:
                        p["index"] = p["index"] + r + 1
                if reps == 1:
                    sec = c["section"]
                    c["section"] = f["section"] + sec[len(base_sec):] if sec.startswith(base_sec) else f["section"]
                else:
                    c["section"] = retitle(c["section"], f["section"], r)
                if f.get("src_table") == 2:
                    c["section"] = "COMBI-SHARED " + c["section"]
                c["cloned_from"] = g["byte"]
                if reps > 1:
                    c["repeat_index"] = r + 1
                if c.get("osc1_only"):
                    continue
                out.append(c)
    return sorted(out, key=sortkey), notes


# TONE ADJUST layout, stated explicitly in the spec (Table 2 lines "TIMBRE 1 TONE ADJUST PARAMETER 1 / 2~~6 / TIMBRE 2~~8"):
#   per timbre/track: 6 parameters x 4 bytes = [DESTINATION, reserved, ADJUST VALUE MSB, LSB]
#   PARAMETER CHANGE: ID = nn + timbre/track, SUB = 2*param (DESTINATION) / 2*param+1 (ADJUST VALUE)
# The generic repeat expansion cannot express this nested pattern, so addresses and section names are derived from it
# here and every expected field must be found exactly once (the pass fails loudly otherwise).
TONE_ADJUST = {"combination": (352, 8, "TIMBRE"), "multi": (576, 16, "TRACK")}


def fix_tone_adjust(tname, fields):
    if tname not in TONE_ADJUST:
        return
    base, units, label = TONE_ADJUST[tname]
    seen = set()
    for f in fields:
        if f["kind"] != "field" or not (base <= f["byte"] < base + units * 24):
            continue
        t, rem = divmod(f["byte"] - base, 24)
        p, off = divmod(rem, 4)
        if (off, f["name"]) not in ((0, "DESTINATION"), (2, "ADJUST VALUE")):
            raise SystemExit(f"{tname}: unexpected field {f['name']} at byte {f['byte']} inside TONE ADJUST")
        key = (t, p, off)
        if key in seen:
            raise SystemExit(f"{tname}: duplicate TONE ADJUST field {key}")
        seen.add(key)
        f["para"] = {"idx": "nn", "sub": 2 * p + (0 if off == 0 else 1), "index": t}
        f["section"] = f"{label} {t + 1} TONE ADJUST PARAMETER {p + 1}"
        if t:
            f["repeat_index"] = t
        else:
            f.pop("repeat_index", None)
    if len(seen) != units * 6 * 2:
        raise SystemExit(f"{tname}: TONE ADJUST has {len(seen)} fields, expected {units * 12}")


def bitmask(lo, hi):
    return sum(1 << k for k in range(lo, hi + 1))


def coverage(fields, size):
    """Return (errors, warnings). Errors: gaps, overlaps, unresolved. Warnings: unlisted bits (preserved on write)."""
    problems, warns = [], []
    cover = {i: [] for i in range(size)}
    for f in fields:
        if f["kind"] == "unresolved_copy":
            problems.append(f"unresolved copy at {f['byte']}")
            continue
        if f["kind"] in ("name", "fx", "reserved", "unknown_range") and "end" in f:
            rng = range(f["byte"], f["end"] + 1)
        else:
            rng = range(f["byte"], f["byte"] + nbytes(f))
        for i in rng:
            if i not in cover:
                problems.append(f"byte {i} beyond size {size}: {f.get('name')}")
                continue
            cover[i].append(f)
    for i, fs in cover.items():
        if not fs:
            problems.append(f"gap: byte {i} has no field")
            continue
        used = 0
        for f in fs:
            if nbytes(f) > 1:
                m = bitmask(*f["bits_msb"]) if (f["byte"] == i and f.get("bits_msb")) else 0xFF
            elif f.get("bits"):
                m = bitmask(*f["bits"])
            else:
                m = 0xFF
            if used & m:
                problems.append(f"bit overlap in byte {i}: {[x.get('name') for x in fs]}")
            used |= m
        if used != 0xFF:
            missing = [k for k in range(8) if not used & (1 << k)]
            warns.append(f"unlisted bits in byte {i} ({[x.get('name') for x in fs]}): bits {missing}")
    return problems, warns


# ---------------------------------------------------------------------------------------------------------
# Slim, UI-ready emission
# ---------------------------------------------------------------------------------------------------------
PIECEWISE = {   # hand-transcribed from the lookup notes (**1-5, **1-7) whose text form is not machine friendly
    "1-5": {"unit": "ms", "special": [[0x61, "KeyOff"]],
            "segments": [[0x00, 0x19, 0, 2], [0x1A, 0x28, 60, 10], [0x29, 0x38, 250, 50], [0x39, 0x60, 1100, 100]]},
    "1-7": {"unit": "", "signed": True,
            "segments": [[-115, -61, -12.0, 0.2], [-60, -51, -1.0, 0.05], [-50, 50, -0.5, 0.01],
                         [51, 60, 0.55, 0.05], [61, 115, 1.2, 0.2]]},
}
NOTE_NAMES = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
NUM = r"[+-]?\d+(?:\.\d+)?"


def clean_label(s):
    return re.sub(r"\s*\(only for [^)]*\)", "", s).strip()


def lookup_options(items, mask):
    opts = []
    for it in items:
        lo, hi, label = it["lo"], it["hi"], it["label"]
        if lo == hi:
            opts.append([lo & mask, label])
            continue
        m = re.match(r"^(.*?)(\d+)\s*~~\s*(.*?)(\d+)\s*$", label)
        for k, raw in enumerate(range(lo, hi + 1)):
            if m:
                opts.append([raw & mask, f"{m.group(1)}{int(m.group(2)) + k:0{len(m.group(2))}d}"])
            else:
                opts.append([raw & mask, f"{label} ({raw})"])
    return opts


def derive_ui(f, lookups, table_id):
    v = f.get("values", {})
    width = f["width"]
    mask = (1 << width) - 1
    if v.get("lookup"):
        lk = v["lookup"]
        if lk in PIECEWISE:
            return {"type": "piecewise", **PIECEWISE[lk]}
        items = lookups.get(lk, [])
        if items:
            return {"type": "enum", "options": lookup_options(items, mask)}
        return {"type": "raw", "min": 0, "max": mask, "lookup": lk}
    mt = re.fullmatch(r"TONE(\d+)~~(\d+)", f.get("name", "").strip())
    if mt and width == int(mt.group(2)) - int(mt.group(1)) + 1:      # arp-pattern tone enable bits: one flag per bit
        a = int(mt.group(1))
        return {"type": "bitflags", "labels": [f"Tone {a + i}" for i in range(width)]}
    me = re.fullmatch(r"\s*(" + HEXP + r")\s*~~\s*(" + HEXP + r")\s*,\s*(\d+)\s*:\s*(.*?)\s*~~\s*(\d+)\s*:\s*(\S+)(?:\s*\(([\d.]+) step\))?\s*",
                      v.get("raw", ""))
    if me:                                                             # e.g. Master EQ: "00~~31 , 0:20Hz ~~ 49:1.00kHz"
        lo, hi = int(me.group(1), 16), int(me.group(2), 16)
        ui = {"type": "num", "min": lo, "max": hi, "signed": False, "ends": [me.group(4).strip(), me.group(6)]}
        lab_lo = re.fullmatch(r"([\d.]+)", me.group(4).strip())
        if me.group(7) and lab_lo:                                      # Mid Q: linear, 0.5 + 0.1 * n
            ui["scale"], ui["offset"] = float(me.group(7)), float(lab_lo.group(1))
        return ui
    ch = v.get("choices", [])
    if not ch:
        return {"type": "raw", "min": 0, "max": mask}
    singles = [c for c in ch if c["lo"] == c["hi"]]
    ranges = [c for c in ch if c["lo"] != c["hi"]]
    if not ranges:
        return {"type": "enum", "options": [[c["lo"] & mask, c["label"]] for c in singles]}
    if len(ranges) == 1 and singles and (ranges[0]["hi"] - ranges[0]["lo"]) <= 15:   # e.g. BUS SELECT: 06~~07:1~~2
        return {"type": "enum", "options": sorted(lookup_options(ch, mask), key=lambda o: o[0])}
    r = max(ranges, key=lambda c: c["hi"] - c["lo"])
    ui = {"type": "num", "min": r["lo"], "max": r["hi"], "signed": r["lo"] < 0 or r.get("signed", False)}
    if singles:
        ui["specials"] = [[c["lo"] & mask, c["label"]] for c in singles]
    lab = r["label"]
    if re.match(r"^C-1\s*~~\s*G9", lab):
        ui["type"] = "note"
        return ui
    m = re.match(r"^\s*(" + NUM + r")\s*~~\s*(" + NUM + r")\s*(.*)$", lab)
    if m and r["hi"] > r["lo"]:
        a, b = float(m.group(1)), float(m.group(2))
        ui["scale"] = (b - a) / (r["hi"] - r["lo"])
        ui["offset"] = a - r["lo"] * ui["scale"]
        unit = re.sub(r"\(.*?\)", "", m.group(3)).strip(" []")
        if unit:
            ui["unit"] = unit
    else:
        ui["hint"] = lab
    if "(X50)" in f.get("data", ""):
        mx = re.search(r"\(X50\)\s*(?:" + HEXP + r"~~?)?(" + HEXP + r")", f["data"])
        if mx:
            ui["max"] = int(mx.group(1), 16)
    return ui


HEXP = r"[0-9A-Fa-f]+"


# Corrections to the *meaning* of a field, each proven against the real X50 factory data (full backup, 2026-11-27).
UI_ERRATA = [
    {"table": "1", "name": "LOW SAMPLE NO.", "set": {"specials": [[4095, "(none)"]]},
     "reason": "Spec lists 0~469, but 13 of 512 factory programs store 0xFFF here, which behaves as an unset/none sentinel."},
    {"table": "3", "name": "VEL Z BOTTOM", "set": {"min": 0},
     "reason": "Spec lists 1~127, but factory Multi 000 (16 tracks) stores 0."},
]


def apply_ui_errata(tname, e, applied):
    for x in UI_ERRATA:
        if x["table"] == tname and x["name"] == e["name"] and e.get("ui", {}).get("type") in ("num", "enum"):
            e["ui"].update(x["set"])
            if x["name"] not in [a["name"] for a in applied if a["table"] == tname]:
                applied.append({"table": tname, "name": x["name"], "reason": x["reason"]})


def para_out(p):
    if isinstance(p, list) and p and all(isinstance(x, int) for x in p):
        return p
    if isinstance(p, dict) and "idx" in p:
        return {"idx": p["idx"], "sub": p["sub"], "index": p["index"]}
    return None


def emit_slim(spec):
    out = {"schema": 1, "source": spec["source"], "tables": {}}
    # Lookup notes are numbered globally ("**1-3" is defined in Table 1 but used by Tables 2 and 3 too).
    pool = {}
    for tt in spec["tables"].values():
        for k, v in tt.get("lookups", {}).items():
            pool.setdefault(k, v)
    for n in DUMP_TABLES:
        t = spec["tables"][n]
        lookups = {**pool, **t["lookups"]}
        fields = []
        ui_errata = out.setdefault("uiErrata", [])
        for f in t["fields"]:
            k = f["kind"]
            base = {"byte": f["byte"], "section": f["section"]}
            if k == "field":
                e = {**base, "id": f"{n}:{f['byte']}" + (f".{f['bits'][0]}" if f.get("bits") else ""), "name": f["name"],
                     "width": f["width"], "ui": derive_ui(f, lookups, n)}
                if f.get("nbytes", 1) > 1:
                    e["nbytes"] = f["nbytes"]
                    if f.get("bits_msb"):
                        e["bitsMsb"] = f["bits_msb"]
                elif f.get("bits"):
                    e["bits"] = f["bits"]
                if e["name"].endswith("Effect Type") and e["byte"] in (32, 56, 76) and n in ("1", "2", "3"):
                    e["ui"] = {"type": "effectType", "max": 89}       # option labels come from effects.json (midifx.txt)
                apply_ui_errata(n, e, ui_errata)
                if para_out(f.get("para")):
                    e["para"] = para_out(f["para"])
                if f.get("device"):
                    e["device"] = f["device"]
                if f.get("repeat_index"):
                    e["repeat"] = f["repeat_index"]
                fields.append(e)
            elif k in ("name", "fx", "reserved"):
                e = {**base, "kind": k, "end": f.get("end", f["byte"])}
                if k == "name":
                    e["name"] = f["name"]
                if k == "fx" and f.get("paras") and isinstance(f["paras"][0], list):
                    e["paraId"] = f["paras"][0][0]
                if f.get("repeat_index"):
                    e["repeat"] = f["repeat_index"]
                fields.append(e)
            elif k == "unknown_range":
                fields.append({**base, "kind": "raw", "end": f["end"], "text": f.get("text", "")})
        out["tables"][t["name"]] = {"id": int(n), "size": t["size"], "idxBases": t.get("idx_bases"), "fields": fields,
                                    "errata": t.get("errata", []), "notes": t.get("notes", [])}
    return out


def main():
    spec = json.loads(SRC.read_text())
    report, done = {}, {}
    for n in sorted(spec["tables"], key=int):
        t = spec["tables"][n]
        fl = [prep(f) for f in t["fields"]]
        if n not in DUMP_TABLES:      # parameter-number-only tables (5, 6, 9): no dump byte layout
            t["fields"], t["size"], report[n], t["warnings"] = fl, 0, [], []
            continue
        t["non_dump"] = [f for f in fl if f.get("byte") is None]   # e.g. ARPEGGIATOR SELECT ("not dump data")
        fl = [f for f in fl if f.get("byte") is not None]
        t["errata"] = apply_errata(n, fl)
        fl, t["notes"] = expand(fl, done)
        fix_tone_adjust(t["name"], fl)
        size = max((f.get("end", f["byte"] + nbytes(f) - 1) for f in fl), default=-1) + 1
        t["fields"], t["size"] = fl, size
        done[n] = fl
        report[n], t["warnings"] = coverage(fl, size)
    OUT.write_text(json.dumps(spec, indent=1))
    slim = emit_slim(spec)
    for t in slim["tables"].values():
        for f in t["fields"]:
            u = f.get("ui")
            if u and u.get("options"):
                u["options"] = [[v, clean_label(l)] for v, l in u["options"]]
    gen = ROOT / "src" / "generated" / "spec.json"
    gen.parent.mkdir(parents=True, exist_ok=True)
    gen.write_text(json.dumps(slim, separators=(",", ":")))
    want = sys.argv[1:] or list(spec["tables"])
    bad = 0
    for n in want:
        probs, t = report[n], spec["tables"][n]
        print(f"TABLE {n} {t['name']}: size={t['size']} fields={len(t['fields'])} errors={len(probs)} warnings={len(t.get('warnings', []))}")
        for note in t.get("notes", []):
            print("    note:", note)
        for p in probs[:30]:
            print("   ", p)
        bad += len(probs)
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
