#!/bin/bash
# SPDX-License-Identifier: Apache-2.0
# Builds CallieFrameworkOverlay.apk, for /vendor/overlay: build.sh AOSP OUT.apk
set -euo pipefail
A=$(realpath "$1"); O=$(realpath "$2"); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
cd "$(dirname "$0")"
AAPT2=$A/out/host/linux-x86/bin/aapt2; KEY=$A/build/make/target/product/security/platform
"$AAPT2" compile --dir res -o "$W/res.zip"
"$AAPT2" link -I "$A/out/target/product/callie/system/framework/framework-res.apk" --manifest AndroidManifest.xml \
    --min-sdk-version 33 --target-sdk-version 33 -o "$W/unsigned.apk" "$W/res.zip"
"$A/prebuilts/jdk/jdk17/linux-x86/bin/java" -jar "$A/prebuilts/sdk/tools/darwin/lib/apksigner.jar" sign \
    --key "$KEY.pk8" --cert "$KEY.x509.pem" --v4-signing-enabled false --out "$O" "$W/unsigned.apk"
