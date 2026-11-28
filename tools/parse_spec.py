#!/usr/bin/env python3
"""Parse Korg's X50/microX MIDI Implementation text tables into JSON.

Input : docs/x50-midiimp.txt   (CRLF-stripped copy of Korg's published spec)
Output: data/spec.json         (field definitions per table) + coverage report on stdout

Clean-room: reads only Korg's published documentation.
"""
import json, re, sys, pathlib

ROOT = pathlib.Path(__file__).resolve().parent.parent
SRC = ROOT / "docs" / "x50-midiimp.txt"
OUT = ROOT / "data" / "spec.json"

TABLE_NAMES = {1: "program", 2: "combination", 3: "multi", 4: "global", 5: "combi_play",
               6: "prog_play", 7: "drumkit", 8: "arp_pattern", 9: "arp_global", 10: "ext_control"}

HEX = r"[0-9A-Fa-f]+"


def load_tables(lines):
    """Return {n: (start_idx, end_idx)} line ranges per [ TABLE n ]."""
    starts = []
    for i, l in enumerate(lines):
        m = re.match(r"\s*\[ TABLE (\d+) \]", l)
        if m:
            starts.append((int(m.group(1)), i))
    rng = {}
    for k, (n, i) in enumerate(starts):
        end = starts[k + 1][1] if k + 1 < len(starts) else len(lines)
        rng[n] = (i, end)
    return rng


def split_lookups(block):
    """Split a table block into (table_lines, lookups{'1-4': text})."""
    table, look, cur = [], {}, None
    for l in block:
        m = re.match(r"^\*\*(\d+-\d+)\s*:?(.*)$", l)
        if m:
            cur = m.group(1)
            look[cur] = [m.group(2)]
        elif cur and not l.startswith("|") and not l.startswith("+") and l.strip():
            look[cur].append(l)
        elif cur and not l.strip():
            cur = None
        elif not cur:
            table.append(l)
    return table, {k: "\n".join(v) for k, v in look.items()}


def parse_lookup(text, tag):
    """Parse '0 : Off   1 : Pitch EG ...' lookups into [{lo,hi,label}]."""
    items = []
    # entries separated by 2+ spaces or newlines; key like '1D~~7C' or '0' then ':'
    for m in re.finditer(r"(?:^|\s{2,}|\n)\s*(" + HEX + r")(?:~~(" + HEX + r"))?\s*:\s*(.+?)(?=\s{2,}|\n|$)", text):
        lo = int(m.group(1), 16)
        hi = int(m.group(2), 16) if m.group(2) else lo
        items.append({"lo": lo, "hi": hi, "label": m.group(3).strip()})
    return items


BIT_RE = re.compile(r"(?:bit\s*(\d)|b\s*(\d)(?:\s*(?:~~?|,)\s*b?\s*(\d))?)", re.I)


def parse_bits(cell):
    """Return (lo,hi) bit range from a first-column cell, or None for whole byte."""
    s = cell.replace("-", " ")
    m = BIT_RE.search(s)
    if not m:
        return None
    if m.group(1) is not None:
        b = int(m.group(1))
        return (b, b)
    a = int(m.group(2))
    b = int(m.group(3)) if m.group(3) is not None else a
    return (min(a, b), max(a, b))


def parse_para(cell):
    c = cell.strip()
    if not c or set(c) <= set("-:"):
        return None
    m = re.fullmatch(r"(" + HEX + r")\s*,\s*(" + HEX + r")", c)
    if m:
        return [int(m.group(1), 16), int(m.group(2), 16)]
    m = re.fullmatch(r"(nn?)\s*,\s*(" + HEX + r")", c)
    if m:
        return {"idx": m.group(1), "sub": int(m.group(2), 16), "index": 0}
    m = re.fullmatch(r"(" + HEX + r")\s*/\s*(" + HEX + r")", c)
    if m:
        return {"alt": [int(m.group(1), 16), int(m.group(2), 16)]}
    m = re.fullmatch(r"(" + HEX + r")", c)
    if m:
        return [int(m.group(1), 16)]
    return c  # unparsed raw (e.g. '0C,??' 'n,00')


def parse_values(data, width_bits):
    """Parse the DATA(Hex):VALUE cell(s) into choices + flags. Best effort; raw text always kept."""
    d = data.strip()
    out = {"raw": d}
    mask = (1 << width_bits) - 1
    m = re.search(r"\*\*(\d+-\d+)", d)
    if m:
        out["lookup"] = m.group(1)
    # strip device qualifiers for choice parsing
    dd = re.sub(r"\((?:microX|X50)\)", "", d)
    parts = [p.strip() for p in re.split(r",(?![^()]*\))", dd) if p.strip()]
    choices = []
    for p in parts:
        mm = re.match(r"^(" + HEX + r")\s*(?:~~?\s*(" + HEX + r"))?\s*:\s*(.*)$", p)
        if not mm:
            continue
        lo = int(mm.group(1), 16)
        hi = int(mm.group(2), 16) if mm.group(2) else lo
        label = mm.group(3).strip()
        # Signed range: e.g. 9D~~63 (lo > hi) or FF (> mask) for narrow fields
        if lo > hi:
            lo -= (1 << (max(8, len(mm.group(1)) * 4)))
            signed = True
        elif lo > mask:
            lo = lo - (1 << ((lo.bit_length() + 7) // 8 * 8))
            signed = True
            hi = lo if not mm.group(2) else hi
        else:
            signed = False
        choices.append({"lo": lo, "hi": hi, "label": label, "signed": signed})
    if choices:
        out["choices"] = choices
    return out


def clean_name(s):
    return re.sub(r"\s+", " ", s.strip())


def parse_table(n, tlines, has_para):
    fields = []        # emitted fields
    section = ""
    group = []         # rows within current '+'-delimited group
    notes = []

    def finish_group():
        nonlocal group
        if not group:
            return
        rows, nums = group, []
        for g in group:
            nums += g["nums"]
        group = []
        emit(rows, sorted(set(nums)))

    def emit(rows, nums):
        data_rows = []
        for r in rows:
            if r["kind"] == "row":
                data_rows.append(r)
            elif r["kind"] == "datacont" and data_rows:
                data_rows[-1]["xdata"] = r["data"]
                data_rows[-1]["xpara"] = r["para"]
        if not data_rows:
            return
        # multi-number groups => range (name head/tail, IFX, Same-as, reserved)
        if len(nums) >= 2:
            a, b = nums[0], nums[-1]
            text = " ".join(clean_name(" ".join(r["cells"][1:-1] if has_para else r["cells"][1:])) for r in data_rows)
            para_cells = [r["para"] for r in data_rows if r.get("para") is not None]
            f = {"table": n, "section": section, "byte": a, "end": b, "len": b - a + 1, "text": text,
                 "paras": [p for p in para_cells]}
            mc = re.search(r"\(\s*(?:\d+\s*\*\s*\d+\s*=\s*)?(\d+)\s*Bytes?\s*\)", text)
            if mc:
                f["count"] = int(mc.group(1))
            if re.search(r"right side of '/'", text):
                f["alt_side"] = 1
            if re.search(r"same as\s+combi\.", text, re.I):
                f["src_table"] = 2
            if re.search(r"\(Head\)", text, re.I):
                f["kind"] = "name"
                f["name"] = re.sub(r"\s*\(Head\)|\s*\(Tail\)|:|\s{2,}", " ", text).split("(Tail)")[0].strip()
            elif "midifx" in text.lower():
                f["kind"] = "fx"
            elif "same as" in text.lower():
                f["kind"] = "copy"
                mm = re.search(r"\((\d+)\s*~~?\s*(\d+)\)", text)
                if mm:
                    f["src"] = [int(mm.group(1)), int(mm.group(2))]
                else:
                    ms = re.search(r"same as\s+(.*?)\s*(?:\(\d+ Bytes\))", text, re.I)
                    f["src_text"] = ms.group(1) if ms else text
            elif "reserved" in text.lower():
                f["kind"] = "reserved"
            else:
                f["kind"] = "unknown_range"
            fields.append(f)
            return
        # single byte: collect bit rows
        byte = nums[0] if nums else None
        for r in data_rows:
            name = clean_name(r["cells"][1])
            if not name and r["cont"]:
                continue
            fields.append({"table": n, "section": section, "byte": byte, "bits": r["bits"],
                           "name": name,
                           "data": (" ".join(r["cells"][2:-1] if has_para else r["cells"][2:]) + " " + r.get("xdata", "")).strip(),
                           "para": r.get("xpara") or r.get("para"), "kind": "field", "_cont": r["cont"]})

    for raw in tlines:
        l = raw.rstrip()
        if not l.strip():
            continue
        if l.startswith("+"):
            finish_group()
            continue
        if not l.startswith("|"):
            continue
        body = re.sub(r"^\|+", "", l)
        # '|+-----+-----+ data text |  para  |'  (data/para spanning an MSB/LSB pair)
        if body.startswith("+") and body.count("|") == 1 and body.rstrip().endswith("|") and body.count("+") >= 3:
            toks = body.rstrip().rstrip("|").split("+")
            data_txt = " ".join(t.strip() for t in toks[1:-1] if t.strip() and set(t.strip()) != {"-"})
            group.append({"kind": "datacont", "data": data_txt, "para": parse_para(toks[-1]) if has_para else None, "nums": []})
            continue
        if body.startswith("+") and "|" in body:
            cs = body.split("|")
            if cs and cs[-1].strip() == "":
                cs = cs[:-1]
            if len(cs) >= 2:
                data_txt = cs[0].rsplit("+", 1)[-1].strip()
                dpara = parse_para(cs[-1]) if has_para else None
                group.append({"kind": "datacont", "data": data_txt, "para": dpara, "nums": []})
                continue
        # group-separator that carries a byte number:  ' 108 ------+----...+'
        if "+" in body and "------" in body.split("+")[0]:
            nums = [int(x) for x in re.findall(r"^\s*(\d+)\s*-{3,}", body)]
            group.append({"kind": "sep", "nums": nums})
            continue
        cells = body.split("|")
        # drop trailing '' cell from closing '|'
        if cells and cells[-1].strip() == "":
            cells = cells[:-1]
        # header lines
        if re.search(r"No\.\s*\(bit\)", body):
            continue
        # section header: single cell, no column structure
        if len(cells) == 1 and cells[0].strip():
            finish_group()
            section = clean_name(cells[0])
            continue
        if len(cells) == 2 and has_para and re.match(r"^\s*(\d+|:)\s*$", cells[0]):
            cells = cells + [""]        # number + free text (range descriptions with no PARA column)
        if len(cells) < 3:
            continue
        c0 = cells[0]
        if re.match(r"^\s*\(\d+", c0):      # '(79)' cross-reference annotation rows in Table 3
            continue
        m = re.match(r"^\s*(\d+)\b", c0)
        nums = [int(m.group(1))] if m else []
        bits = parse_bits(c0)
        cont = (not nums) and (not c0.strip(" -:")) and not cells[1].strip()
        para = parse_para(cells[-1]) if has_para else None
        # ':' continuation in c0 (range marker), e.g. '   :   '
        group.append({"kind": "row", "cells": cells, "nums": nums, "bits": bits, "para": para, "cont": cont})
    finish_group()
    return fields


def merge_msb_lsb(fields):
    """Merge '(MSB)' + '(LSB)' pairs into one 2-byte field."""
    out, i = [], 0
    while i < len(fields):
        f = fields[i]
        nm = f.get("name", "")
        if f.get("kind") == "field" and re.search(r"\(MSB\)|MSB\)?$", nm, re.I) and i + 1 < len(fields):
            g = fields[i + 1]
            if g.get("kind") == "field" and re.search(r"\(LSB\)|LSB\)?$", g.get("name", ""), re.I) and g["byte"] == f["byte"] + 1:
                h = dict(g)
                h["name"] = re.sub(r"\s*\(?(MSB|LSB)\)?", "", nm, flags=re.I).strip()
                h["byte"] = f["byte"]
                h["nbytes"] = 2
                h["data"] = (f["data"] + " " + g["data"]).strip()
                h["para"] = g.get("para") or f.get("para")
                h["bits_msb"] = f["bits"]
                out.append(h)
                i += 2
                continue
        out.append(f)
        i += 1
    return out


def main():
    lines = [l.rstrip("\n") for l in SRC.read_text().splitlines()]
    rng = load_tables(lines)
    result = {"source": "Korg X50/microX MIDI Implementation v1.0 (2006-03-09)", "tables": {}}
    for n, (a, b) in sorted(rng.items()):
        block = lines[a:b]
        tlines, lookups = split_lookups(block)
        has_para = any("PARA No." in l for l in block[:8])
        hdr = " ".join(block[:4])
        mb = re.search(r"\((" + HEX + r")~~(" + HEX + r")/(" + HEX + r")~~(" + HEX + r")", hdr)
        bases = {"n": int(mb.group(1), 16), "nn": int(mb.group(3), 16)} if mb else None
        fields = parse_table(n, tlines, has_para)
        fields = merge_msb_lsb(fields)
        result["tables"][str(n)] = {"name": TABLE_NAMES.get(n, f"table{n}"), "has_para": has_para, "idx_bases": bases,
                                    "lookups": {k: parse_lookup(v, k) for k, v in lookups.items()},
                                    "lookups_raw": lookups, "fields": fields}
    OUT.parent.mkdir(exist_ok=True)
    OUT.write_text(json.dumps(result, indent=1))
    for n, t in result["tables"].items():
        fl = t["fields"]
        kinds = {}
        for f in fl:
            kinds[f["kind"]] = kinds.get(f["kind"], 0) + 1
        mx = max((f.get("end", f["byte"] + f.get("nbytes", 1) - 1) for f in fl if f.get("byte") is not None), default=-1)
        print(f"TABLE {n} {t['name']}: {len(fl)} entries {kinds} max_byte={mx} lookups={list(t['lookups'])}")


if __name__ == "__main__":
    main()
