#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""Makes the custom kernel from the one in Vega OS 261026-532N.

  build.py STOCK.zImage OUT.zImage

Needs arm-linux-gnueabihf-gcc and 7z. The result:
- skips one OP-TEE call that never returns after a handoff, so HDMI can come back
- records boot progress in a memory page that survives a restart
- restarts the stick when nothing takes over the watchdog within two minutes
- names itself CALLIE-CKP3-C, so a running copy can be recognised
"""
import hashlib, shutil, struct, subprocess, sys, tempfile, zlib
from pathlib import Path

HERE = Path(__file__).resolve().parent
STOCK = '8972319ccc5601501bcef33c3fba55f535827b6ddfc70dc1853d122ec3d1d3f5'
TESTED = '26cd595214f83d232f809bf4b5097943bed6b12e963f000cd348b60a21350e7e'  # the one that ran on hardware
KBASE = 0xc0008000
X = 'arm-linux-gnueabihf-'

if len(sys.argv) != 3:
    sys.exit(__doc__)
stock, out = Path(sys.argv[1]).read_bytes(), Path(sys.argv[2])
if hashlib.sha256(stock).hexdigest() != STOCK:
    sys.exit('This is not the kernel of Vega OS 261026-532N.')
stage, deadline_j = 82, 12000
BUILD = Path(tempfile.mkdtemp(prefix='openvega-kernel-'))

def run(*a):
    subprocess.run(a, check=True, cwd=BUILD)

run(X+'gcc', '-c', '-march=armv7-a', '-mfloat-abi=soft', f'-DDEADLINE_J={deadline_j}',
    '-x', 'assembler-with-cpp', HERE / 'stubs.S', '-o', 'stubs.o')
run(X+'ld', '-Ttext=0xc08eec58', '-e', 'kwdt_entry', 'stubs.o', HERE / 'kernel-syms.ld', '-o', 'stubs.elf')
run(X+'objcopy', '-O', 'binary', '-j', '.text', 'stubs.elf', 'stubs.bin')
run(X+'gcc', '-c', '-march=armv7-a', '-mfloat-abi=soft', f'-DRUN_STAGE={stage}',
    '-x', 'assembler-with-cpp', HERE / 'installer.S', '-o', 'installer.o')
run(X+'objcopy', '-O', 'binary', '-j', '.text', 'installer.o', 'installer.bin')
syms = {}
for line in subprocess.run([X+'nm', 'stubs.elf'], capture_output=True, text=True, check=True, cwd=BUILD).stdout.split('\n'):
    p = line.split()
    if len(p) == 3:
        syms[p[2]] = int(p[0], 16)

IN0, IN_END = 0x6fd8, 0x75507d  # where the compressed kernel sits in the zImage
img = bytearray(zlib.decompressobj(31).decompress(stock[IN0:IN_END]))
banner = b'Linux version 6.1.25-mainline+'
assert img.count(banner) == 2
img = bytearray(img.replace(banner, b'Linux version 6.1.25-OPENVEGA+'))
def rd(va): return struct.unpack_from('<I', img, va - KBASE)[0]
def wr(va, w): struct.pack_into('<I', img, va - KBASE, w)
def branch(site, target, link):
    off = (target - (site + 8)) >> 2
    assert -(1 << 23) <= off < (1 << 23)
    return (0xeb000000 if link else 0xea000000) | (off & 0xffffff)

stubs = (BUILD / 'stubs.bin').read_bytes()
assert len(stubs) <= 0xba4, len(stubs)
assert rd(0xc08eec58) == 0xe92d4ff0            # kwdt_thread: push {r4-r11,lr}
img[0xc08eec58 - KBASE:0xc08eec58 - KBASE + len(stubs)] = stubs

log = []
def patch(site, expect, new):
    got = rd(site)
    assert got == expect, f'{site:#x}: {got:#010x} != {expect:#010x}'
    wr(site, new); log.append(f'{site:#x}: {expect:08x} -> {new:08x}')

def repl_call(site, orig_target, stub, link=True):
    patch(site, branch(site, orig_target, link), branch(site, syms[stub], link))

patch(0xc0101f9c, 0xe12fff36, branch(0xc0101f9c, syms['stub_initcall'], True))   # blx r6
repl_call(0xc1001404, 0xc0285528, 'pre_1')
repl_call(0xc1001408, 0xc0102614, 'pre_2')
repl_call(0xc100140c, 0xc1001154, 'pre_3')
repl_call(0xc1001414, 0xc1018058, 'call_4')
repl_call(0xc1001428, 0xc1001ac8, 'pre_6')
repl_call(0xc1001434, 0xc101bd00, 'pre_7', link=False)
repl_call(0xc0bdf698, 0xc0be1e54, 'pre_8')
repl_call(0xc0bdf69c, 0xc10011a8, 'pre_9')
repl_call(0xc0bdf6a0, 0xc0157f1c, 'pre_10')
repl_call(0xc0bdf6ac, 0xc01149a8, 'pre_11')
repl_call(0xc0bdf6c4, 0xc01a9160, 'pre_12')
repl_call(0xc0bdf6c8, 0xc0114994, 'pre_13')
repl_call(0xc0bdf6dc, 0xc01a2e84, 'pre_14')
repl_call(0xc0bdf6e0, 0xc037d85c, 'pre_15')
repl_call(0xc0bdf6f0, 0xc0bb5388, 'call_16')
repl_call(0xc0bdf738, 0xc0bb5388, 'call_18')
patch(0xc0bb5bec, 0xe92d000f, branch(0xc0bb5bec, syms['stub_panic'], False))      # panic
patch(0xc0157d18, branch(0xc0157d18, 0xc01579dc, False), branch(0xc0157d18, syms['stub_reboot'], False))
patch(0xc0734a0c, 0xe590221c, branch(0xc0734a0c, syms['stub_should_ping'], False))
for fn, stub, first in ((0xc081ab64, 'wrap_26', 0xe92d4010), (0xc081d86c, 'wrap_28', 0xe92d47f0),
                        (0xc0814e88, 'wrap_30', 0xe92d4010)):
    patch(fn, first, branch(fn, syms[stub], False))
for fn, stub, first in ((0xc010bc5c, 'hook_die', 0xe92d4ff0), (0xc08eccbc, 'hook_mrdump', 0xe92d4ff0),
                        (0xc0156e9c, 'hook_emerg', 0xe92d4010), (0xc010a694, 'hook_mrestart', 0xe92d41f0)):
    patch(fn, first, branch(fn, syms[stub], False))
# DISABLE_SHM_CACHE returns 2 (EBUSY) forever after a handoff
patch(0xc0bc1768, 0xebf1a011, 0xe1a00000); log.append('optee_probe: skip __optee_disable_shm_cache(unmapped)')

old = b'Fri Mar  9 12:34:56 UTC 2018'
new = b'CALLIE-CKP3-C 2026-12-05 v3c'
assert len(old) == len(new)
n = img.count(old); assert n == 4, n
img = bytearray(img.replace(old, new)); log.append(f'version string x{n}: {new.decode()}')

# compress with 7-Zip, re-wrap as a plain gzip member
with tempfile.TemporaryDirectory() as td:
    ip = Path(td) / 'Image'; ip.write_bytes(img)
    subprocess.run(['7z', 'a', '-tgzip', '-mx=9', '-mpass=15', '-mfb=258', str(ip) + '.gz', str(ip)],
                   check=True, stdout=subprocess.DEVNULL)
    gz = (Path(td) / 'Image.gz').read_bytes()
assert gz[:3] == b'\x1f\x8b\x08'
flg = gz[3]; p = 10
if flg & 4: p += 2 + struct.unpack_from('<H', gz, p)[0]
if flg & 8: p = gz.index(b'\0', p) + 1
if flg & 16: p = gz.index(b'\0', p) + 1
if flg & 2: p += 2
d = zlib.decompressobj(-15); body = d.decompress(gz[p:])
assert body == bytes(img) and d.eof
deflate = gz[p:len(gz) - len(d.unused_data)]
member = b'\x1f\x8b\x08\x00\x00\x00\x00\x00\x02\x03' + deflate + struct.pack('<II', zlib.crc32(img), len(img))

z = bytearray(stock)
assert z[IN0:IN0 + 3] == b'\x1f\x8b\x08' and struct.unpack_from('<I', z, IN_END - 4)[0] == len(img)
assert len(member) <= IN_END - IN0, (len(member), IN_END - IN0)
z[IN0:IN_END] = member + bytes(IN_END - IN0 - len(member))
struct.pack_into('<I', z, IN_END - 4, len(img))
inst = (BUILD / 'installer.bin').read_bytes()
assert len(inst) <= 0x180 and struct.unpack_from('<I', z, 0x92c)[0] == 0xe1a0f004
z[0x6C94:0x6C94 + len(inst)] = inst
struct.pack_into('<I', z, 0x92C, 0xEA000000 | (((0x6C94 - (0x92C + 8)) >> 2) & 0xffffff))
# self-check: decompress what the boot decompressor will see
chk = zlib.decompressobj(31).decompress(bytes(z[IN0:IN_END]))
assert chk == bytes(img)
out.write_bytes(z)
shutil.rmtree(BUILD)
print('\n'.join(log))
made = hashlib.sha256(z).hexdigest()
print('sha256', made, '(the kernel that ran on hardware)' if made == TESTED else '(not the kernel that ran on hardware)')
