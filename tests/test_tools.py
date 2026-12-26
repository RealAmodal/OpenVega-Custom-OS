# SPDX-License-Identifier: GPL-3.0-only
"""python3 -m unittest discover tests"""
import gzip
import hashlib
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import cpio
import get_amazon_parts as parts
import package


class Startup(unittest.TestCase):
    def test_same_result_every_time(self):
        lines = ["# note", "dir bin 755", "link bin/sh busybox 777", "text etc/name 644 two words", "node dev/null 666 c 1 3"]
        made = cpio.pack(lines, ".")
        self.assertEqual(made, cpio.pack(lines, "."))
        self.assertIn(b"two words\n", gzip.decompress(made))


class AmazonParts(unittest.TestCase):
    def test_unpacks(self):
        self.assertEqual(parts.lz4(b"\x50hello"), b"hello")
        self.assertEqual(parts.lz4(b"\x12a\x01\x00\x10b"), b"a" * 7 + b"b")  # repeats what it is still writing
        self.assertEqual(parts.lz4(b"\xf0\x05" + b"x" * 20), b"x" * 20)

    def test_refuses_another_file(self):
        with tempfile.TemporaryDirectory() as folder:
            other = Path(folder, "other.swu")
            other.write_bytes(b"something else")
            with self.assertRaises(parts.Failed):
                parts.get([other], say=lambda words: None)
        with self.assertRaises(parts.Failed):
            parts.Squashfs(b"something else" * 9)


class Files(unittest.TestCase):
    def setUp(self):
        self.folder = tempfile.TemporaryDirectory()
        self.at = Path(self.folder.name)
        (self.at / "kernel.zImage").write_bytes(b"kernel")
        (self.at / "initramfs.cpio.gz").write_bytes(b"startup")
        self.zip = self.at / "image.zip"
        package.main(ROOT / "images" / "linux.json", self.at, self.zip)

    def tearDown(self):
        self.folder.cleanup()

    def test_sizes_and_checksums(self):
        with zipfile.ZipFile(self.zip) as made:
            about = json.loads(made.read("image.json"))
            for entry in about["files"].values():
                data = made.read(entry["path"])
                self.assertEqual((entry["size"], entry["sha256"]), (len(data), hashlib.sha256(data).hexdigest()))


if __name__ == "__main__":
    unittest.main()
