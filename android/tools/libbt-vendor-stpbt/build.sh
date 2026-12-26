#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Out-of-tree bionic build. Output: libbt-vendor.so -> /vendor/lib/libbt-vendor.so.
set -euo pipefail
D=$(cd "$(dirname "$0")" && pwd); A=$D/../../aosp
CC=$A/prebuilts/clang/host/linux-x86/clang-r450784d/bin/clang
V=android_vendor.33_arm_armv8-2a_cortex-a55
I=$A/out/soong/.intermediates/bionic/libc
$CC -target armv7a-linux-androideabi33 -march=armv8.2-a -mfloat-abi=softfp -mthumb \
  -O2 -Wall -Werror -fPIC -fvisibility=hidden -nostdinc \
  -isystem $A/bionic/libc/include -isystem $A/bionic/libc/kernel/uapi \
  -isystem $A/bionic/libc/kernel/uapi/asm-arm -isystem $A/bionic/libc/kernel/android/uapi \
  -isystem $A/prebuilts/clang/host/linux-x86/clang-r450784d/lib64/clang/14.0.6/include \
  -I $A/hardware/interfaces/bluetooth/1.0/default \
  -shared -nostdlib -Wl,-soname,libbt-vendor.so -Wl,--no-undefined -Wl,-z,defs \
  $I/crtbegin_so/$V/crtbegin_so.o "$D/bt_vendor_stpbt.c" \
  $I/libc/${V}_shared/libc.so $A/out/soong/.intermediates/bionic/libdl/libdl/${V}_shared/libdl.so \
  $I/crtend_so/$V/obj/bionic/libc/arch-common/bionic/crtend_so.o -fuse-ld=lld -o "$D/libbt-vendor.so"
$A/prebuilts/clang/host/linux-x86/clang-r450784d/bin/llvm-strip --strip-unneeded "$D/libbt-vendor.so"
ls -la "$D/libbt-vendor.so"
