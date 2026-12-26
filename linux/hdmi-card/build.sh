#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Build callie-hdmi-card (static ARMv7 EABI5 hard-float) and, when a user-mode
# qemu-arm is available (QEMU_ARM=path or qemu-arm[-static] on PATH), render
# sample.ppm -> sample.png from sample.txt. Host only; never touches a device.
set -euo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out="$here/callie-hdmi-card"
CC=${CC:-arm-linux-gnueabihf-gcc}

"$CC" -std=c11 -O2 -Wall -Wextra -Werror -static \
    -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard \
    -ffunction-sections -fdata-sections -Wl,--gc-sections \
    -I/usr/arm-linux-gnueabihf/include \
    -o "$out" "$here/callie_hdmi_card.c"
arm-linux-gnueabihf-strip --strip-all "$out"
chmod 0755 "$out"

# must be a static 32-bit ARM EABI5 hard-float executable
file "$out" | grep -q 'ELF 32-bit LSB executable, ARM, EABI5.*statically linked'
readelf -h "$out" | grep -q 'Version5 EABI, hard-float ABI'
if readelf -l "$out" | grep -q -e INTERP -e DYNAMIC; then
    echo 'not static' >&2; exit 1
fi
file "$out"
readelf -A "$out" | grep -E 'Tag_CPU_arch:|Tag_ABI_VFP_args|Tag_FP_arch' || true

qemu=${QEMU_ARM:-$(command -v qemu-arm || command -v qemu-arm-static || true)}
if [ -z "$qemu" ]; then
    echo 'qemu-arm not found: skipping PPM test (set QEMU_ARM=...)'
else
    sample="$here/sample.txt"
    if [ ! -f "$sample" ]; then
        printf '%b\n' \
            'BOOT: RAM-ONLY CUSTOM KERNEL 6.1.25 (LOADER HANDOFF TEST)' \
            'DTB: MT8698 FULL DEVICE TREE / EMMC DISABLED' \
            'INIT: /init PID 1 -> callie-hdmi-card' \
            'DRM: /dev/dri/card0  HDMI-A-1  1920x1080 XRGB8888 DUMB' \
            'WATCHDOG: SERVICED' \
            'USB: ACM GADGET /dev/ttyGS0\r' \
            '\ttab + UTF-8 caf\xc3\xa9 + a long line that is truncated at the right edge of the card ...... END' \
            'LINE 8' 'LINE 9' 'LINE 10' 'LINE 11' 'LINE 12' \
            'LINE 13 MUST NOT APPEAR' >"$sample"
    fi
    "$qemu" "$out" --ppm "$here/sample.ppm" "$sample"
    python3 -I - "$here/sample.ppm" "$here/sample.png" <<'PY'
import struct, sys, zlib
data = open(sys.argv[1], 'rb').read()
fields, pos = [], 0
while len(fields) < 4:
    while data[pos:pos + 1].isspace():
        pos += 1
    end = pos
    while not data[end:end + 1].isspace():
        end += 1
    fields.append(data[pos:end]); pos = end
pos += 1
assert fields[0] == b'P6' and fields[3] == b'255'
w, h = int(fields[1]), int(fields[2])
px = data[pos:pos + w * h * 3]
assert len(px) == w * h * 3
raw = b''.join(b'\0' + px[y * w * 3:(y + 1) * w * 3] for y in range(h))
def chunk(t, d):
    return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)
png = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0)) \
    + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')
open(sys.argv[2], 'wb').write(png)
print('png', sys.argv[2], w, h)
PY
    rm -f "$here/sample.ppm"
fi

ls -l "$out"
sha256sum "$out"
