#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Packs a built Android into filesystem.cpio.xz: pack.sh AOSP EXTRA OUT.cpio.xz
# EXTRA is a folder with what isn't part of the Android build, laid out like the
# stick: Mesa, drivers, firmware, app stores.
set -euo pipefail
A=$(realpath "$1"); EXTRA=$(realpath "$2"); OUT=$A/out/target/product/callie
HERE=$(cd "$(dirname "$0")" && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT

cp -a "$OUT/root/." "$W/"
mkdir -p "$W/system"; cp -a "$OUT/system/." "$W/system/"
for p in vendor odm; do
    if [ -d "$OUT/$p" ]; then rm -rf "${W:?}/$p"; cp -a "$OUT/$p" "$W/$p"; fi
done
cp -a --remove-destination "$OUT/ramdisk/." "$W/"
for d in apex linkerconfig data dev proc sys mnt metadata debug_ramdisk second_stage_resources acct config storage odm oem; do
    mkdir -p "$W/$d"
done
for l in product system_ext; do ln -sfn "/system/$l" "$W/$l"; done
ln -sfn /system/bin "$W/bin"
ln -sfn /system/etc "$W/etc"
ln -sfn /storage/self/primary "$W/sdcard"

# Not needed on this stick
grep -v '^#' "$HERE/trim-m4.txt" | while read -r p; do [ -z "$p" ] || eval rm -rf "\"$W\"/$p"; done
cp -a "$EXTRA/." "$W/"

python3 "$HERE/mkcpio.py" "$W" "$OUT" "$A/out/host/linux-x86/bin/fs_config" | xz -9 -T0 --check=crc32 > "$3"
