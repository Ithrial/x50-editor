#!/usr/bin/env python3
"""Parse Korg's TRITON-series effect parameter structure file (midifx.txt) -> data/effects.json

Each effect: id (decimal, as printed), name, params[{ofs, bits, name, lo, hi, signed, value, sub, dmod, note}].
Also: the effect-type list for the X50/microX (ids 0..89), dynamic-modulation source list (*1), and footnotes (*2..*6).
Rows that cannot be parsed are reported and kept verbatim in `unparsed` — never silently dropped.
"""
import json, re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "midifx.txt"
OUT = ROOT / "data" / "effects.json"

HEX = r"[0-9A-Fa-f]+"


def cells(line):
    return [c.strip() for c in line.strip().strip("|").split("|")]


def parse_bits(c):
    c = c.strip()
    if not c:
        return None
    m = re.fullmatch(r"(\d)\s*~\s*(\d)", c)
    if m:
        a, b = int(m.group(1)), int(m.group(2))
        return [a, b]                       # as printed: high bit first
    m = re.fullmatch(r"(\d)", c)
    return [int(m.group(1))] * 2 if m else "bad"


def parse_range(c):
    c = c.strip()
    m = re.fullmatch(r"(" + HEX + r")\s*~\s*(" + HEX + r")", c)
    if m:
        return int(m.group(1), 16), int(m.group(2), 16), len(m.group(1))
    m = re.fullmatch(r"(" + HEX + r")", c)
    if m:
        v = int(m.group(1), 16)
        return v, v, len(m.group(1))
    return None


def out_effects(effects, order):
    for i in order:
        if i > 89:
            continue
        e = effects[i]
        ps = []
        for p in e["params"]:
            if p.get("reserved"):
                continue
            w, parts = width_of(p)
            q = {"ofs": p["ofs"], "name": p["name"], "sub": p["sub"], "lo": p["lo"], "hi": p["hi"], "signed": p["signed"], "text": p["value"], "width": w}
            if "bits" in p:
                q["bits"] = p["bits"]
            if len(parts) > 1:
                q["parts"] = parts
            if p.get("dmodSrc"):
                q["dmod"] = True
            ps.append(q)
        yield {"id": i, "name": e["name"], "params": ps, **({"sharesWith": e["sharesWith"]} if "sharesWith" in e else {})}


# Documented typos in Korg's published midifx.txt, confirmed against real X50 program data (see tools/dev/check_effects.py).
ERRATA = {
    (14, "Sampling Freq: Amt"): {
        "why": "Data printed as 10~F0 but Value is -48.00~+48.00kHz: it is a signed 9-bit field, i.e. 110~0F0 (-240..+240). "
               "Real X50 programs store 0 here, which the printed range forbids.",
        "set": {"lo": 0x110, "hi": 0xF0, "signed": True},
    },
}


def width_of(p):
    parts = p.get("parts") or [{"ofs": p["ofs"], "bits": p.get("bits") or [7, 0]}]
    return sum(abs(a - b) + 1 for a, b in (pt["bits"] for pt in parts)), parts


def need_bits(p):
    lo, hi = p["lo"], p["hi"]
    if p["signed"]:
        bw = 8 * ((max(lo, hi).bit_length() + 7) // 8) if False else None
        # lo is the two's-complement image of the negative minimum at its own printed width
        return None
    return max(lo, hi).bit_length()


def main():
    lines = SRC.read_text(errors="replace").replace("\r", "").splitlines()
    effects, cur, unparsed, order = {}, None, [], []
    pending_ofs = None
    for ln, line in enumerate(lines, 1):
        if re.match(r"^(Dynamic Modulation Source List|Modulation Source List)", line):
            cur = None                                  # trailing source tables are parsed separately
            continue
        hdr = re.findall(r"(\d{2,3}):\s*([^,]+?)\s*(?:,|$)", line) if re.match(r"^\d{2,3}:\s*\S", line) else []
        if hdr:
            cur = {"id": int(hdr[0][0]), "name": hdr[0][1], "params": [], "line": ln}
            if len(hdr) > 1:                            # e.g. '52: Reverb Hall, 53: ...' share one parameter table
                cur["alsoIds"] = [{"id": int(i), "name": n} for i, n in hdr[1:]]
            effects[cur["id"]] = cur
            order.append(cur["id"])
            pending_ofs = None
            continue
        if cur is None or not line.startswith("|") or "OFS" in line:
            continue
        cs = cells(line)
        if len(cs) != 6:
            unparsed.append({"effect": cur["id"], "line": ln, "text": line.strip(), "why": f"{len(cs)} cells"})
            continue
        ofs_s, bit_s, name, data, value, sub = cs
        if ofs_s:
            if not ofs_s.isdigit():
                unparsed.append({"effect": cur["id"], "line": ln, "text": line.strip(), "why": "bad OFS"})
                continue
            pending_ofs = int(ofs_s)
        bits = parse_bits(bit_s)
        if bits == "bad":
            unparsed.append({"effect": cur["id"], "line": ln, "text": line.strip(), "why": "bad bits"})
            continue
        if not name and not data and not value and not sub and pending_ofs is not None and cur["params"] \
                and not cur["params"][-1].get("reserved"):
            prev = cur["params"][-1]
            prev.setdefault("parts", [{"ofs": prev["ofs"], "bits": prev.get("bits") or [7, 0]}])
            prev["parts"].append({"ofs": pending_ofs, "bits": bits or [7, 0]})
            continue
        if name.lower().startswith("(reserved") and pending_ofs is not None:
            q = {"ofs": pending_ofs, "reserved": True, "derived": True, "bits": bits or None, "line": ln}
            if re.fullmatch(r"\d+", sub):
                q["sub"] = int(sub)
            for fn in re.findall(r"\(\*(\d)\)", value):
                q.setdefault("notes", []).append(fn)
            cur["params"].append(q)
            continue
        if not name and not data and not value and not sub and pending_ofs is not None:
            cur["params"].append({"ofs": pending_ofs, "reserved": True, "bits": parse_bits(bit_s) or None, "line": ln})
            continue
        if pending_ofs is None or not name:
            unparsed.append({"effect": cur["id"], "line": ln, "text": line.strip(), "why": "no ofs/name"})
            continue
        rng = parse_range(data)
        p = {"ofs": pending_ofs, "name": name, "value": value, "line": ln}
        if bits:
            p["bits"] = bits
        if rng:
            lo, hi, digits = rng
            p["lo"], p["hi"] = lo, hi
            p["signed"] = lo > hi                      # e.g. D8~00 = -40..0, 9C~64 = -100..+100
            p["wide"] = digits > 2                     # e.g. 00~03520 style multi-byte data
        else:
            p["dataRaw"] = data
        if re.fullmatch(r"\d+", sub):
            p["sub"] = int(sub)
        elif sub:
            p["subRaw"] = sub
        if "(*1)" in value:
            p["dmodSrc"] = True
        for fn in re.findall(r"\(\*(\d)\)", value):
            p.setdefault("notes", []).append(fn)
        cur["params"].append(p)
    # dynamic-modulation source list (*1)
    dmod, mode = {}, False
    for line in lines:
        if re.search(r"Source List\s*\(\*1\)|Dynamic Modulation Source List", line) and "*2" not in line:
            mode = True
            continue
        if mode:
            m = re.match(r"^\|\s*(\d+)\s*\|\s*(.+?)\s*\|\s*$", line)
            if m and m.group(1).isdigit():
                dmod[int(m.group(1))] = m.group(2)
            elif line.startswith("Dynamic Modulation Source List(*2)"):
                break
            elif dmod and not line.strip().startswith(("|", "+")) and line.strip():
                break
    for i in list(order):
        for a in effects[i].get("alsoIds", []):
            effects[a["id"]] = {"id": a["id"], "name": a["name"], "params": effects[i]["params"], "sharesWith": i, "line": effects[i]["line"]}
            order.append(a["id"])
    order.sort()
    applied = []
    for (eid, pname), fix in ERRATA.items():
        hit = [p for p in effects[eid]["params"] if p.get("name") == pname]
        if len(hit) != 1:
            print(f"ERRATA target not found uniquely: {eid} {pname}"); sys.exit(1)
        hit[0].update(fix["set"]); hit[0]["errata"] = True
        applied.append({"effect": eid, "param": pname, "why": fix["why"]})
    slim = {"dmodSources": dmod, "effects": {}, "errata": applied}
    for e in out_effects(effects, order):
        slim["effects"][str(e["id"])] = e
    (ROOT / "src" / "generated" / "effects.json").write_text(json.dumps(slim, separators=(",", ":")))
    out = {"source": "Korg midifx.txt v1.6 (TRITON series effect parameter structure)", "x50_max_id": 89,
           "effects": [effects[i] for i in order], "dmodSources": dmod, "unparsed": unparsed}
    OUT.write_text(json.dumps(out, indent=1))
    n = len(order)
    pcount = sum(len(e["params"]) for e in out["effects"])
    x50 = [e for e in out["effects"] if e["id"] <= 89]
    print(f"effects parsed: {n} (X50 ids 1..89: {len(x50)}), parameters: {pcount}, dmod sources: {len(dmod)}, unparsed rows: {len(unparsed)}")
    for u in unparsed[:15]:
        print("  UNPARSED", u)
    missing = [i for i in range(1, 90) if i not in effects]
    print("missing ids in 1..89:", missing)
    return 0


if __name__ == "__main__":
    sys.exit(main())
