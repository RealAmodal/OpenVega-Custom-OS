#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
"""Gets the parts of Vega OS that are not in this repository, from Amazon's own update files.

  get_amazon_parts.py FOLDER                 download them, about 31 MB
  get_amazon_parts.py FOLDER A.swu B.swu     take them from update files you already have

FOLDER then has stock.zImage, for kernel/build.py, and firmware/, for Android's
/vendor/firmware. Every file is checked: it is exactly the right one, or nothing is written.
"""
import hashlib
import http.client
import struct
import sys
import urllib.request
import zlib
from pathlib import Path

AMAZON = "https://d1s31zyz7dcc2d.cloudfront.prod.ota-cloudfront.net/"
KERNEL = {  # Vega OS 261026-532N, inside boot.img
    "name": "532N", "url": AMAZON + "2026/10/27/6e7521c2-c904-4f69-945b-1f638bb00539/amzn-image-swupdate-callie.swu",
    "whole": 399861760, "at": 901788, "size": 7688376}
VENDOR = {  # Vega OS 260320-102N, the packed vendor image. The same files are in every version from 505N to 547N
    "name": "102N", "url": AMAZON + "2026/3/20/e1c7a25f-81f5-4d01-9025-a267e3486757/amzn-image-swupdate-callie.swu",
    "whole": 1018194944, "at": 995229984, "size": 22964206}
KERNEL_SHA256 = "8972319ccc5601501bcef33c3fba55f535827b6ddfc70dc1853d122ec3d1d3f5"
FIRMWARE = {  # name in Android: name in Vega OS, SHA-256
    "EEPROM_MT7663.bin": ("EEPROM_MT7663.bin", "c0f11fcd8cad82c227fabc0b2fc4872be994f288fa21b7f7e4443fe8cd3504bf"),
    "TxPwrLimit_MT76x3.dat": ("TxPwrLimit_MT76x3.dat", "e4b7b25a1571bca04259f51f35c1ca48cc290fbd54c489bba7911c521c6bd18e"),
    "WIFI_RAM_CODE_MT7663.bin": ("WIFI_RAM_CODE_MT7663.bin", "303bae0c8e52c920628dec05fb48656cc42422593dc6a7d5786e6f2df013bea9"),
    "bt.cfg": ("bt.cfg", "20b6cfb978ef6bfc44ba2e581f99f325660be78fe1a29f3e4e6c65c7c272cb34"),
    "mt7663_patch_e2_hdr.bin": ("mt7663_patch_e2_hdr.bin", "1bace07471dac7d0a761474fa4de6fb8265dc4b99f3ce5117274f4415927ffc0"),
    "woble_setting.bin": ("woble_setting_7663.bin", "61c2eb02c8ac16d22ec2c5e339ae1adca15872a8a945b439c1d5b2cc777ec70c"),
    "woble_setting_7663.bin": ("woble_setting_7663.bin", "61c2eb02c8ac16d22ec2c5e339ae1adca15872a8a945b439c1d5b2cc777ec70c"),
}


class Failed(Exception):
    """What went wrong, in words for the person using it."""


def lz4(data):
    """One LZ4 block, unpacked."""
    out, at = bytearray(), 0
    while True:
        token, at = data[at], at + 1
        count = token >> 4
        if count == 15:
            while (more := data[at]) == 255:
                count, at = count + 255, at + 1
            count, at = count + more, at + 1
        out += data[at:at + count]
        at += count
        if at >= len(data):
            return bytes(out)
        back, at = data[at] | data[at + 1] << 8, at + 2
        count = (token & 15) + 4
        if count == 19:
            while (more := data[at]) == 255:
                count, at = count + 255, at + 1
            count, at = count + more, at + 1
        while count:  # what it repeats can overlap what it writes
            piece = out[-back:][:count]
            out += piece
            count -= len(piece)


class Squashfs:
    """Reads files out of the kind of disk image Vega OS is made of."""

    def __init__(self, data):
        self.data = data
        magic, _, _, self.block = struct.unpack_from("<4sIII", data)
        packing, = struct.unpack_from("<H", data, 20)
        if magic != b"hsqs" or packing != 5:
            raise Failed("This is not a disk image of Vega OS.")
        self.root, = struct.unpack_from("<Q", data, 32)
        self.inodes, self.folders, self.ends = struct.unpack_from("<QQQ", data, 64)

    def table(self, start, offset, count):
        """count bytes of a table, which is stored in packed pieces of 8 KB."""
        out = b""
        while len(out) < offset + count:
            size, = struct.unpack_from("<H", self.data, start)
            piece = self.data[start + 2:start + 2 + (size & 0x7FFF)]
            out += piece if size & 0x8000 else lz4(piece)
            start += 2 + (size & 0x7FFF)
        return out[offset:offset + count]

    def inode(self, where):
        start, offset = self.inodes + (where >> 16), where & 0xFFFF
        kind, = struct.unpack("<H", self.table(start, offset, 2))
        return kind, lambda skip, form: struct.unpack(form, self.table(start, offset + skip, struct.calcsize(form)))

    def find(self, path):
        where = self.root
        for name in path.split("/"):
            kind, get = self.inode(where)
            if kind == 1:
                start, _, size, offset = get(16, "<IIHH")
            elif kind == 8:
                _, size, start, _, _, offset = get(16, "<IIIIHH")
            else:
                raise Failed(f"{path} is not in this version of Vega OS.")
            data, at, where = self.table(self.folders + start, offset, size - 3), 0, None
            while at < len(data) and where is None:
                count, base, _ = struct.unpack_from("<III", data, at)
                at += 12
                for _ in range(count + 1):
                    offset, _, _, length = struct.unpack_from("<HhHH", data, at)
                    if data[at + 8:at + 9 + length].decode() == name:
                        where = base << 16 | offset
                    at += 9 + length
            if where is None:
                raise Failed(f"{path} is not in this version of Vega OS.")
        return where

    def read(self, path):
        kind, get = self.inode(self.find(path))
        if kind == 2:
            (at, end, offset, size), skip = get(16, "<IIII"), 32
        elif kind == 9:
            (at, size, _, _, end, offset, _), skip = get(16, "<QQQIIII"), 56
        else:
            raise Failed(f"{path} is not a file.")
        whole = end == 0xFFFFFFFF  # its last piece is not shared with other files
        out = b""
        for packed in get(skip, f"<{-(-size // self.block) if whole else size // self.block}I"):
            out += self.piece(at, packed) if packed else bytes(min(self.block, size - len(out)))
            at += packed & 0xFFFFFF
        if not whole:
            table, = struct.unpack_from("<Q", self.data, self.ends + end // 512 * 8)
            start, packed = struct.unpack("<QI", self.table(table, end % 512 * 16, 12))
            out += self.piece(start, packed)[offset:offset + size % self.block]
        return out

    def piece(self, at, packed):
        data = self.data[at:at + (packed & 0xFFFFFF)]
        return data if packed & 1 << 24 else lz4(data)


def take(part, own, far):
    """One piece of an update file: from a file on this computer, or only that piece from Amazon."""
    for path in own:
        if path.stat().st_size == part["whole"]:
            with path.open("rb") as file:
                file.seek(part["at"])
                return file.read(part["size"])
    if own:
        raise Failed(f"None of these files is the {part['name']} update.")
    first, last = part["at"], part["at"] + part["size"] - 1
    try:
        with urllib.request.urlopen(urllib.request.Request(part["url"], headers={"Range": f"bytes={first}-{last}"}), timeout=30) as source:
            if source.status != 206 or not source.headers.get("Content-Range", "").endswith(f"/{part['whole']}"):
                raise Failed(f"Amazon's {part['name']} update has changed.")
            data = bytearray()
            while block := source.read(1 << 18):
                data += block
                far(len(data) / part["size"])
            return bytes(data)
    except (OSError, http.client.HTTPException) as why:
        raise Failed(f"Could not download the {part['name']} update from Amazon: {why}")


def get(own=(), say=print, far=lambda part: None):
    """The parts: {file name: content}."""
    say("Kernel, from 532N")
    parts = {"stock.zImage": take(KERNEL, own, far)}
    say("Wi-Fi and Bluetooth firmware, from 102N")
    try:
        vendor = Squashfs(zlib.decompress(take(VENDOR, own, far), 31))
        parts |= {f"firmware/{name}": vendor.read(f"lib/firmware/{theirs}") for name, (theirs, _) in FIRMWARE.items()}
    except (zlib.error, struct.error, IndexError):
        raise Failed("The download is damaged. Try again.")
    wanted = {"stock.zImage": KERNEL_SHA256} | {f"firmware/{name}": digest for name, (_, digest) in FIRMWARE.items()}
    for name, data in parts.items():
        if hashlib.sha256(data).hexdigest() != wanted[name]:
            raise Failed(f"{name} is not the right file.")
    return parts


def main(folder, *own):
    for name, data in get([Path(one) for one in own]).items():
        path = Path(folder, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        print(f"  {len(data):>9,}  {path}")
    print("All files are exactly right.")


if __name__ == "__main__":
    if len(sys.argv) < 2 or sys.argv[1].startswith("-"):
        sys.exit(__doc__)
    try:
        main(*sys.argv[1:])
    except (Failed, OSError) as why:
        sys.exit(str(why))
