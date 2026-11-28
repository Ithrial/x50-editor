#!/usr/bin/env python3
"""G3 hardware write test: prove ONE parameter change alters exactly ONE field in the X50's edit buffer.

Safe by design: PARAMETER CHANGE only touches the *current edit buffer* (no WRITE request is ever sent, so stored
patches are untouched). The script restores the original value and the original front-panel mode in a `finally`.

Run from the Linux host that has the Mac bridge:  python3 tools/hw/g3_param_change.py
Needs: ssh key access to the Mac, /tmp/syxtool compiled there (tools/mac/syxtool.swift).
"""
import subprocess, sys, pathlib, time, json, shlex

import os
MAC = os.environ.get("X50_MAC") or sys.exit("set X50_MAC=user@mac-host (key-only SSH to the Mac the X50 is plugged into)")
ROOT = pathlib.Path(__file__).resolve().parent.parent.parent
OUT = ROOT / "captures" / "private" / "2026-11-27-g3"
OUT.mkdir(parents=True, exist_ok=True)
SPEC = json.loads((ROOT / "src" / "generated" / "spec.json").read_text())

PROG_EDIT, COMBI_PLAY = 3, 0


def ssh(cmd, timeout=60):
    r = subprocess.run(["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8", MAC, cmd],
                       capture_output=True, text=True, timeout=timeout)
    if r.returncode != 0:
        raise RuntimeError(f"ssh failed: {r.stderr.strip() or r.stdout.strip()}")
    return r.stdout


def syx(tag, *msgs, quiet: float = 2):
    """Send hex messages via syxtool, return list of received messages (bytes), also saved locally."""
    args = " ".join(shlex.quote(m) for m in msgs)
    out = ssh(f"cd /tmp && mkdir -p x50g3 && find x50g3 -name '{tag}-*.syx' -delete && ./syxtool 'x50 sound' 'x50' {quiet} /tmp/x50g3/{tag} {args}")
    rx = []
    for i in range(int([l for l in out.splitlines() if l.startswith('received')][0].split()[1])):
        subprocess.run(["scp", "-q", "-o", "BatchMode=yes", f"{MAC}:/tmp/x50g3/{tag}-{i:03d}.syx", str(OUT / f"{tag}-{i:03d}.syx")], check=True)
        rx.append((OUT / f"{tag}-{i:03d}.syx").read_bytes())
    return rx


def unpack7(b):
    out = bytearray()
    for i in range(0, len(b), 8):
        grp = b[i:i + 8]
        for k, v in enumerate(grp[1:]):
            out.append(v | (((grp[0] >> k) & 1) << 7))
    return bytes(out)


def cur_prog(tag):
    rx = [m for m in syx(tag, "f0 42 30 7a 10 00 f7") if len(m) > 5 and m[4] == 0x40]
    if len(rx) != 1:
        raise RuntimeError(f"expected 1 current-program dump, got {len(rx)}")
    return unpack7(rx[0][6:-1])    # header = 1 reserved byte after fn


def mode_state():
    rx = [m for m in syx("mode", "f0 42 30 7a 12 f7") if len(m) > 5 and m[4] == 0x42]
    return rx[0][5]


def set_mode(m):
    rx = syx("modechg", f"f0 42 30 7a 4e {m:02x} f7")
    codes = [("ack" if r[4] == 0x23 else f"fn{r[4]:02x}") for r in rx if len(r) > 4]
    time.sleep(0.4)
    return codes


def pchange(mode, pid, sub, value):
    u = value & 0x3FFF
    msg = f"f0 42 30 7a 41 {mode:02x} {(pid >> 7) & 0x7f:02x} {pid & 0x7f:02x} {(sub >> 7) & 0x7f:02x} {sub & 0x7f:02x} {(u >> 7) & 0x7f:02x} {u & 0x7f:02x} f7"
    rx = syx("pchg", msg, quiet=1.5)
    return [("ack" if r[4] == 0x23 else "ERR" if r[4] == 0x24 else f"fn{r[4]:02x}") + (f":{r[5]:02x}" if r[4] == 0x24 else "") for r in rx if len(r) > 4]


def diff(a, b):
    return [(i, a[i], b[i]) for i in range(min(len(a), len(b))) if a[i] != b[i]]


def main():
    prog = {f["id"]: f for f in SPEC["tables"]["program"]["fields"] if "id" in f}
    target = prog["1:96"]                     # TEMPO — arpeggiator tempo, harmless and audible only with the arp running
    pid, sub = target["para"]
    assert target["name"] == "TEMPO" and target["byte"] == 96 and (pid, sub) == (28, 0), target
    start_mode = mode_state()
    print(f"start mode = {start_mode} (0=Combi Play)")
    restored, orig, changed = False, None, False
    try:
        print("mode change ->", set_mode(PROG_EDIT), "now", mode_state())
        base = cur_prog("base")
        orig = base[96]
        new = orig + 7 if orig + 7 <= 240 else orig - 7
        print(f"baseline current program: {bytes(base[:16]).decode('latin1')!r}, TEMPO byte[96]={orig}; will set {new}")

        changed = True
        print("PARAMETER CHANGE tempo ->", new, "reply:", pchange(PROG_EDIT, pid, sub, new))
        after = cur_prog("after")
        d = diff(base, after)
        print("diff after change (offset, was, now):", d)
        ok_change = (d == [(96, orig, new)])

        print("PARAMETER CHANGE tempo -> original", orig, "reply:", pchange(PROG_EDIT, pid, sub, orig))
        back = cur_prog("restored")
        d2 = diff(base, back)
        print("diff after restore:", d2)
        ok_restore = (d2 == [])
        restored = True
        print(f"\nG3 RESULT: single-field change {'PASS' if ok_change else 'FAIL'}; restore bit-exact {'PASS' if ok_restore else 'FAIL'}")
        return 0 if (ok_change and ok_restore) else 1
    finally:
        # best-effort safety net: put the value and the mode back no matter what happened
        try:
            if changed and not restored and orig is not None:
                print("CLEANUP: restoring tempo to", orig, "reply:", pchange(PROG_EDIT, pid, sub, orig))
            print("mode restore ->", set_mode(start_mode), "now", mode_state())
        except Exception as e:     # noqa: BLE001
            print("cleanup error:", e)


if __name__ == "__main__":
    sys.exit(main())
