#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Write a newc cpio of an Android root tree with AOSP fs_config ownership/modes.

mkbootfs hard-codes uid/gid 0 (it only builds root-owned ramdisks), which breaks
services such as logd (0550 logd:logd). This asks the host `fs_config` tool for
uid/gid/mode of every path and writes them into the archive.

  mkcpio.py <stage_dir> <product_out> <fs_config_tool>  > root.cpio

File capabilities are not representable in cpio; they are reported on stderr.
"""
import os
import stat
import subprocess
import sys

stage, product_out, tool = sys.argv[1:4]
out = sys.stdout.buffer

entries = []  # (relpath, is_dir)
for root, dirs, files in os.walk(stage):
    dirs.sort()
    rel_root = os.path.relpath(root, stage)
    for name in sorted(dirs) + sorted(files):
        rel = name if rel_root == "." else f"{rel_root}/{name}"
        full = os.path.join(stage, rel)
        is_dir = os.path.isdir(full) and not os.path.islink(full)
        entries.append((rel, is_dir))

query = "".join(f"{rel}/\n" if is_dir else f"{rel}\n" for rel, is_dir in entries)
result = subprocess.run([tool, "-D", product_out, "-C"], input=query.encode(),
                        capture_output=True, check=True)
lines = result.stdout.decode().splitlines()
if len(lines) != len(entries):
    sys.exit(f"fs_config returned {len(lines)} lines for {len(entries)} paths")

inode = 300000
capped = 0


def emit(name, mode, uid, gid, data, nlink=1):
    global inode
    inode += 1
    name_b = name.encode() + b"\0"
    header = "070701" + "".join(f"{v:08x}" for v in (
        inode, mode, uid, gid, nlink, 0, len(data), 0, 0, 0, 0, len(name_b), 0))
    blob = header.encode() + name_b
    blob += b"\0" * (-len(blob) % 4)
    out.write(blob)
    out.write(data)
    out.write(b"\0" * (-len(data) % 4))


for (rel, is_dir), line in zip(entries, lines):
    fields = line.split()
    uid, gid, perm = int(fields[1]), int(fields[2]), int(fields[3], 8)
    caps = next((int(f.split("=", 1)[1], 16) for f in fields[4:]
                 if f.startswith("capabilities=")), 0)
    if caps:
        capped += 1
        print(f"mkcpio: capabilities 0x{caps:x} dropped for {rel}", file=sys.stderr)
    full = os.path.join(stage, rel)
    st = os.lstat(full)
    if stat.S_ISLNK(st.st_mode):
        emit(rel, stat.S_IFLNK | 0o777, uid, gid, os.readlink(full).encode())
    elif stat.S_ISDIR(st.st_mode):
        emit(rel, stat.S_IFDIR | perm, uid, gid, b"", nlink=2)
    elif stat.S_ISREG(st.st_mode):
        with open(full, "rb") as f:
            emit(rel, stat.S_IFREG | perm, uid, gid, f.read())
    else:
        print(f"mkcpio: skipping special file {rel}", file=sys.stderr)

emit("TRAILER!!!", 0, 0, 0, b"")
print(f"mkcpio: {len(entries)} entries, {capped} with dropped capabilities", file=sys.stderr)
