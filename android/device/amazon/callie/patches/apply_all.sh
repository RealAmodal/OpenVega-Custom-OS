#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Applies all patches to an Android 13 source tree: apply_all.sh AOSP
set -e
cd "$(dirname "$0")"
for patch in apply_nosel.py apply_minigbm.py apply_nobpf.py apply_hwc_headless.py; do
    python3 "$patch" "$1"
done
