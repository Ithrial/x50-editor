#!/usr/bin/env python3
"""Real-data check: every effect parameter in every program of captured bank dumps must fall inside the
range midifx.txt declares for that program's effect type. Exercises effect-table parse + byte offsets + bit widths."""
import json, pathlib, collections, sys
ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
FX = json.loads((ROOT / "src/generated/effects.json").read_text())["effects"]
DIR = ROOT / "captures/private/2026-11-27-banks"
SLOTS = {"IFX": (16, 32), "MFX1": (40, 56), "MFX2": (60, 76)}   # (param block start, type byte)

def unpack7(b):
    out = bytearray()
    for i in range(0, len(b), 8):
        g = b[i:i+8]
        for k, v in enumerate(g[1:]): out.append(v | (((g[0] >> k) & 1) << 7))
    return bytes(out)

stats = collections.Counter(); bad = collections.defaultdict(list); types = collections.Counter()
for f in sorted(DIR.glob("B*.syx")):
    raw = f.read_bytes(); assert raw[4] == 0x4C, hex(raw[4])
    data = unpack7(raw[8:-1]); assert len(data) % 444 == 0, len(data)
    for pi in range(len(data) // 444):
        prog = data[pi*444:(pi+1)*444]
        for slot, (base, tb) in SLOTS.items():
            t = prog[tb]; types[(slot, t)] += 1
            if t == 0: stats["no_effect"] += 1; continue
            e = FX.get(str(t))
            if e is None: stats["type_unknown"] += 1; bad["type"].append((f.name, pi, slot, t)); continue
            for p in e["params"]:
                parts = p.get("parts") or [{"ofs": p["ofs"], "bits": p.get("bits") or [7, 0]}]
                v = 0; w = 0
                for pt in parts:                      # parts are most-significant first
                    hb, lb = pt["bits"]; pw = hb - lb + 1
                    v = (v << pw) | ((prog[base + pt["ofs"]] >> lb) & ((1 << pw) - 1)); w += pw
                lo, hi = p["lo"], p["hi"]
                if p["signed"]:
                    sv = v - (1 << w) if v >= (1 << (w - 1)) else v
                    slo = lo - (512 if lo >= 256 else 256) if lo >= (256 if lo >= 256 else 128) else lo
                    ok = slo <= sv <= hi
                else:
                    ok = lo <= v <= hi
                stats["params"] += 1
                if not ok:
                    stats["out_of_range"] += 1
                    bad[(t, e["name"], p["name"])].append((f.name, pi, slot, v, (lo, hi), w))
print(dict(stats)); print("programs:", sum(1 for _ in DIR.glob('B*.syx')) * 128)
print("effect types in use:", len({t for (_, t) in types if t}), "of 89")
for k, v in list(bad.items())[:15]: print("BAD", k, len(v), v[:2])
sys.exit(1 if stats["out_of_range"] or stats["type_unknown"] else 0)
