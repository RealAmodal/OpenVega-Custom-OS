#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Packs a startup filesystem from a plain list, the same way every time.

  cpio.py LIST FILES_FOLDER OUT.cpio.gz

List lines:  dir PATH MODE | file PATH SOURCE MODE | link PATH TARGET MODE
             node PATH MODE TYPE MAJOR MINOR | text PATH MODE CONTENT
Everything belongs to root and has no date, so the result only depends on
the list and the files.
"""
import gzip
import io
import stat
import sys
from pathlib import Path

KINDS = {"dir": stat.S_IFDIR, "file": stat.S_IFREG, "text": stat.S_IFREG, "link": stat.S_IFLNK}


def entry(number, name, mode, data=b"", device=(0, 0)):
    label = name.encode() + b"\0"
    fields = (number, mode, 0, 0, 2 if stat.S_ISDIR(mode) else 1, 0, len(data), 0, 0, *device, len(label), 0)
    head = b"070701" + b"".join(b"%08X" % field for field in fields) + label
    return head + bytes(-len(head) % 4) + data + bytes(-len(data) % 4)


def pack(lines, files):
    out, number = io.BytesIO(), 0
    for line in lines:
        words = line.split()
        if not words or words[0].startswith("#"):
            continue
        kind, name = words[0], words[1].lstrip("/")
        data, device = b"", (0, 0)
        if kind == "node":
            mode = int(words[2], 8) | {"c": stat.S_IFCHR, "b": stat.S_IFBLK}[words[3]]
            device = (int(words[4]), int(words[5]))
        elif kind == "text":
            mode = int(words[2], 8) | KINDS[kind]
            data = line.split(None, 3)[3].encode() + b"\n"
        elif kind == "dir":
            mode = int(words[2], 8) | KINDS[kind]
        else:
            mode = int(words[3], 8) | KINDS[kind]
            data = (Path(files) / words[2]).read_bytes() if kind == "file" else words[2].encode()
        number += 1
        out.write(entry(number, name, mode, data, device))
    out.write(entry(0, "TRAILER!!!", 0))
    out.write(bytes(-out.tell() % 512))
    return gzip.compress(out.getvalue(), 9, mtime=0)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    Path(sys.argv[3]).write_bytes(pack(Path(sys.argv[1]).read_text().splitlines(), sys.argv[2]))
