#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Makes an image or chainloader file for OpenVega.

  package.py DESCRIPTION.json FILES_FOLDER OUT.zip

The description lists each file's name under "files". Sizes and checksums are
filled in here. The same input always gives the same output.
"""
import hashlib
import json
import sys
import zipfile
from pathlib import Path

DATE = (2026, 12, 5, 0, 0, 0)


def add(archive, name, data=None, path=None):
    entry = zipfile.ZipInfo(name, DATE)
    entry.external_attr = 0o644 << 16
    entry.compress_type = zipfile.ZIP_STORED if name.endswith((".xz", ".gz", ".zImage")) else zipfile.ZIP_DEFLATED
    with archive.open(entry, "w") as out:
        if path:
            with path.open("rb") as source:
                while block := source.read(1 << 20):
                    out.write(block)
        else:
            out.write(data)


def main(description, folder, out):
    about = json.loads(Path(description).read_text())
    kind = about["format"].split("-")[1]
    paths = {}
    for name, entry in about["files"].items():
        path = paths[name] = Path(folder, entry["path"])
        with path.open("rb") as source:
            digest = hashlib.file_digest(source, "sha256").hexdigest()
        about["files"][name] = {"path": path.name, "size": path.stat().st_size, "sha256": digest}
    with zipfile.ZipFile(out, "w") as archive:
        add(archive, f"{kind}.json", (json.dumps(about, indent=2) + "\n").encode())
        for name, path in paths.items():
            add(archive, path.name, path=path)
        for extra in about.get("extra", []):
            add(archive, Path(extra).name, path=Path(folder, extra))


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    main(*sys.argv[1:])
