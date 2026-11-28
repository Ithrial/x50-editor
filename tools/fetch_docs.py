#!/usr/bin/env python3
"""Download Korg's published X50/microX documents into docs/ (they are NOT redistributed in this repo).

    python3 tools/fetch_docs.py

Fetches from Korg's own download servers, checks SHA-256, unpacks the MIDI Implementation zip and writes the
line-ending-normalised text files that tools/parse_spec.py and tools/parse_midifx.py read:
    docs/x50-midiimp.txt   docs/midifx.txt
The documents are Korg's property; they are fetched for your own use only (see README, "Korg documents").
If Korg moves a file, the hash check fails loudly instead of silently feeding the generator something else.
"""
import hashlib, io, sys, urllib.request, zipfile
from pathlib import Path

BASE = "https://cdn.korg.com/us/support/download/files/"
FILES = {  # name -> (cdn file, sha256 of the version the spec generator was verified against)
    "midiimp.zip":      ("ec2cd9fb0ab0927f1ecb8b27a295efcb.zip", "61d2f4082f4d44f29f12b7cc1fa0b7d7370f5519f7947fb677b56c741ef4e0d0"),
    "paramguide.pdf":   ("31975221f29b3b80fb15382403aae84d.pdf", "de17b99d3d7f3b9da2716cec6ad43f11829163a52e4dd02c81c4f335a886f583"),
    "editor-manual.pdf": ("c7d0f475857150beef986389a5d966e6.pdf", "5310532f7956e3809e05a6a4f7449ba88b12c5451db19f2febf8d63ffdc0d01b"),
}
DOCS = Path(__file__).resolve().parent.parent / "docs"


def fetch(cdn_name: str) -> bytes:
    req = urllib.request.Request(BASE + cdn_name + "?response-content-disposition=attachment", headers={"User-Agent": "Mozilla/5.0"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def main() -> int:
    DOCS.mkdir(exist_ok=True)
    got: dict[str, bytes] = {}
    for name, (cdn, sha) in FILES.items():
        path = DOCS / name
        data = path.read_bytes() if path.exists() else None
        if data is None or hashlib.sha256(data).hexdigest() != sha:
            print(f"downloading {name} …")
            data = fetch(cdn)
        digest = hashlib.sha256(data).hexdigest()
        if digest != sha:
            print(f"ERROR: {name} does not match the verified version (sha256 {digest}).\n"
                  f"Korg may have updated it. Check the spec generator against the new file, then update FILES.", file=sys.stderr)
            return 1
        path.write_bytes(data)
        got[name] = data
        print(f"ok  {name}  ({len(data):,} bytes)")

    z = zipfile.ZipFile(io.BytesIO(got["midiimp.zip"]))
    members = {Path(n).name.upper(): n for n in z.namelist() if not n.startswith("__MACOSX")}
    for member, out in (("X50_MICROX_MIDIIMP.TXT", "x50-midiimp.txt"), ("MIDIFX.TXT", "midifx.txt")):
        if member not in members:
            print(f"ERROR: {member} not found in midiimp.zip (found: {sorted(members)})", file=sys.stderr)
            return 1
        (DOCS / out).write_bytes(z.read(members[member]).replace(b"\r\n", b"\n"))
        print(f"ok  docs/{out}")
    print("\nNext: npm run spec   (regenerates src/generated/*.json from these documents)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
