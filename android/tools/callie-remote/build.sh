#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Static ARMv7 build, outside the AOSP tree.
cd "$(dirname "$0")" &&
arm-linux-gnueabihf-gcc -static -O2 -marm -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard \
    -Wall -Werror -o callie-remote callie-remote.c 2>&1 | grep -v "statically linked" ;
arm-linux-gnueabihf-strip callie-remote && ls -la callie-remote
