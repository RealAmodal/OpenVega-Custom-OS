#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -e
cd "$(dirname "$0")"
arm-linux-gnueabihf-gcc -static -O2 -marm -march=armv7-a -mfpu=vfpv3-d16 -mfloat-abi=hard -Wall -Werror -o callie-klog callie-klog.c
arm-linux-gnueabihf-strip callie-klog
ls -la callie-klog
