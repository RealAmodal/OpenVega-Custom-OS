#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Out-of-tree build of Mesa 26.2.8 (Gallium panfrost, EGL + GLES) for
# 32-bit ARM Android 13 (armeabi-v7a, API 33). Touches nothing under aosp/
# except reading the vendor libdrm.so and libdrm headers.
#
#   build.sh            # all steps (each step skips if done)
#   build.sh STEP...    # ndk venv hostdeps host androidpc android stage
#
# Outputs:  third_party/mesa-android-stage/vendor/lib{,/egl}/*.so   (stripped, device layout)
#           third_party/mesa-build-android/                          (unstripped build tree)
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
FP=$(cd "$HERE/../.." && pwd)
TP=$FP/third_party
MESA_SRC=${MESA_SRC:-$TP/mesa-src/mesa-26.2.8}
AOSP=$FP/aosp
AOSP_OUT=$AOSP/out/target/product/callie

NDK_VER=r27d
NDK_ZIP=android-ndk-$NDK_VER-linux.zip
# Published by Google: https://github.com/android/ndk/wiki/Unsupported-Downloads (r27d)
NDK_SHA1=22105e410cf29afcf163760cc95522b9fb981121
NDK=$TP/ndk/android-ndk-$NDK_VER

VENV=$TP/venv
MESON=$VENV/bin/meson
HS=$TP/host-sysroot                 # extracted (not installed) Ubuntu dev .debs
HOST_PC=$TP/host-pc
HOST_BUILD=$TP/mesa-build-host
HOST_TOOLS=$TP/mesa-host-tools      # mesa_clc, vtn_bindgen2, panfrost_compile
ANDROID_PC=$TP/android-pc
ANDROID_LIBS=$TP/android-link-libs  # device libs used only at link time
ANDROID_BUILD=$TP/mesa-build-android
STAGE=$TP/mesa-android-stage
JOBS=${JOBS:-12}

HOST_DEBS="llvm-18-dev llvm-18 llvm-18-tools libclang-18-dev libclang-cpp18-dev
           libllvmspirvlib-18-dev libllvmspirvlib18.1 spirv-tools spirv-headers libdrm-dev"

export PATH="$VENV/bin:$PATH"       # Mesa looks up python3 (needs mako, yaml) on PATH

log() { printf '\n=== %s\n' "$*"; }

step_ndk() {
  [ -x "$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" ] && return
  log "NDK $NDK_VER"
  mkdir -p "$TP/ndk-dl" "$TP/ndk"
  [ -f "$TP/ndk-dl/$NDK_ZIP" ] ||
    curl -sS -o "$TP/ndk-dl/$NDK_ZIP" "https://dl.google.com/android/repository/$NDK_ZIP"
  echo "$NDK_SHA1  $TP/ndk-dl/$NDK_ZIP" | sha1sum -c -
  (cd "$TP/ndk" && unzip -q "$TP/ndk-dl/$NDK_ZIP")
}

step_venv() {
  [ -x "$MESON" ] && "$VENV/bin/python" -c 'import mako, yaml, packaging' 2>/dev/null && return
  log "Python venv (meson, mako, pyyaml, packaging)"
  python3 -m venv "$VENV"
  "$VENV/bin/pip" install -q meson mako pyyaml packaging
}

# Host LLVM 18 / clang / SPIRV-LLVM-Translator / SPIRV-Tools / libdrm dev files:
# apt-get download + dpkg-deb -x into $HS (no root, no system changes). The
# runtime libLLVM.so.18.1 / libclang-cpp.so.18.1 are the host's installed ones.
step_hostdeps() {
  [ -f "$HOST_PC/.done" ] && return
  log "host dev packages -> $HS"
  mkdir -p "$TP/host-debs" "$HS" "$HOST_PC"
  (cd "$TP/host-debs" && apt-get download $HOST_DEBS)
  for d in "$TP"/host-debs/*.deb; do dpkg-deb -x "$d" "$HS"; done
  local L=$HS/usr/lib/llvm-18/lib
  for f in /usr/lib/llvm-18/lib/libLLVM.so.18.1 /usr/lib/llvm-18/lib/libclang-cpp.so.18.1; do
    [ -e "$f" ] || { echo "missing host runtime $f (packages libllvm18 / libclang-cpp18)"; exit 1; }
    ln -sfn "$f" "$L/$(basename "$f")"
  done
  ln -sfn /usr/lib/llvm-18/lib/libLLVM.so.18.1 "$L/libLLVM.so.1"
  ln -sfn /usr/lib/llvm-18/lib/clang "$L/clang"          # opencl-c.h (libclang-common-18-dev)
  ln -sfn /usr/lib/x86_64-linux-gnu/libdrm.so.2 "$HS/usr/lib/x86_64-linux-gnu/libdrm.so"
  [ "$("$L/../bin/llvm-config" --shared-mode)" = shared ] || { echo "llvm-config not in shared mode"; exit 1; }
  # Relocate the .pc files to $HS (LLVMSPIRVLib.pc also has the wrong libdir).
  for pc in "$HS"/usr/lib/x86_64-linux-gnu/pkgconfig/{LLVMSPIRVLib,SPIRV-Tools,libdrm}.pc \
            "$HS"/usr/share/pkgconfig/SPIRV-Headers.pc; do
    sed -e "s|^prefix=/usr|prefix=$HS/usr|" \
        -e "s|^includedir=/usr|includedir=$HS/usr|" \
        -e 's|^libdir=${prefix}/lib$|libdir=${prefix}/lib/x86_64-linux-gnu|' \
        "$pc" > "$HOST_PC/$(basename "$pc")"
  done
  touch "$HOST_PC/.done"
}

# Stage 1: host build of the build-time compilers (same recipe as Mesa CI's
# debian-android HOST_BUILD_OPTIONS).
step_host() {
  [ -x "$HOST_TOOLS/bin/panfrost_compile" ] && return
  log "stage 1: host tools"
  rm -rf "$HOST_BUILD"
  "$MESON" setup "$HOST_BUILD" "$MESA_SRC" \
    --native-file "$HERE/native-host.ini" \
    --prefix "$HOST_TOOLS" --libdir lib \
    -Dbuildtype=release \
    -Dplatforms= -Dgallium-drivers= -Dvulkan-drivers= -Dvideo-codecs= \
    -Dglx=disabled -Degl=disabled -Dgbm=disabled -Dopengl=false -Dgles1=disabled -Dgles2=disabled \
    -Dllvm=enabled -Dshared-llvm=enabled \
    -Dmesa-clc=enabled -Dinstall-mesa-clc=true -Dmesa-clc-bundle-headers=enabled \
    -Dprecomp-compiler=enabled -Dinstall-precomp-compiler=true \
    -Dtools=panfrost -Dbuild-tests=false -Denable-glcpp-tests=false \
    -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dxmlconfig=disabled \
    -Dzstd=disabled -Dallow-fallback-for=
  ninja -C "$HOST_BUILD" -j"$JOBS"
  "$MESON" install -C "$HOST_BUILD" --quiet
}

# pkg-config for the Android build: libdrm = AOSP vendor libdrm.so (2.4.109,
# what /vendor/lib/libdrm.so is on the device) + AOSP headers; zlib = NDK libz.
step_androidpc() {
  log "android pkg-config + link libs"
  mkdir -p "$ANDROID_PC" "$ANDROID_LIBS"
  cp -f "$AOSP_OUT/symbols/vendor/lib/libdrm.so" "$ANDROID_LIBS/libdrm.so"
  # Public headers only (the libdrm source root has util_*.h etc. that could shadow Mesa's).
  rm -rf "$ANDROID_LIBS/include" && mkdir -p "$ANDROID_LIBS/include/libdrm"
  cp -f "$AOSP"/external/libdrm/{xf86drm.h,xf86drmMode.h,libsync.h} "$ANDROID_LIBS/include/"   # what upstream libdrm installs
  cp -f "$AOSP"/external/libdrm/include/drm/*.h "$ANDROID_LIBS/include/libdrm/"
  local drmver
  drmver=$(sed -n "s/^ *version *: *'\([0-9.]*\)'.*/\1/p" "$AOSP/external/libdrm/meson.build" | head -1)
  cat > "$ANDROID_PC/libdrm.pc" <<EOF
includedir=$ANDROID_LIBS/include
libdir=$ANDROID_LIBS
Name: libdrm
Description: AOSP vendor libdrm (link-time only; device provides /vendor/lib/libdrm.so)
Version: $drmver
Libs: -L\${libdir} -ldrm
Cflags: -I\${includedir} -I\${includedir}/libdrm
EOF
  cat > "$ANDROID_PC/zlib.pc" <<EOF
Name: zlib
Description: NDK zlib (device: libz.so, VNDK-SP)
Version: 1.2.13
Libs: -lz
Cflags:
EOF
}

# Stage 2: cross build for armeabi-v7a / API 33.
step_android() {
  log "stage 2: android armv7 build"
  export PATH="$HOST_TOOLS/bin:$PATH"     # mesa-clc=system / precomp-compiler=system
  if [ ! -f "$ANDROID_BUILD/build.ninja" ]; then
    "$MESON" setup "$ANDROID_BUILD" "$MESA_SRC" \
      --cross-file "$HERE/cross-armv7a-android33.ini" \
      --prefix /vendor --libdir lib \
      -Dbuildtype=release -Db_ndebug=true \
      -Dplatforms=android -Dplatform-sdk-version=33 \
      -Dandroid-stub=true -Dandroid-libbacktrace=disabled -Dandroid-libperfetto=disabled \
      -Dgallium-drivers=panfrost -Dvulkan-drivers= -Dvideo-codecs= \
      -Degl=enabled -Dgles1=enabled -Dgles2=enabled -Dopengl=false \
      -Dglx=disabled -Dgbm=disabled -Dglvnd=disabled \
      -Degl-lib-suffix=_mesa -Dgles-lib-suffix=_mesa \
      -Dllvm=disabled -Dmesa-clc=system -Dprecomp-compiler=system \
      -Dgallium-va=disabled -Dgallium-rusticl=false -Dteflon=false \
      -Dxmlconfig=disabled -Dexpat=disabled -Dzstd=disabled -Dzlib=enabled \
      -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled -Dperfetto=false \
      -Dtools= -Dbuild-tests=false -Dcpp_rtti=false -Dallow-fallback-for=
  fi
  ninja -C "$ANDROID_BUILD" -j"$JOBS"
}

# Device layout: /vendor/lib/libgallium_dri.so, /vendor/lib/egl/lib{EGL,GLESv1_CM,GLESv2}_mesa.so
step_stage() {
  log "stage -> $STAGE"
  rm -rf "$STAGE"
  DESTDIR="$TP/mesa-android-install" "$MESON" install -C "$ANDROID_BUILD" --quiet --strip
  mkdir -p "$STAGE/vendor/lib/egl"
  local I=$TP/mesa-android-install/vendor/lib
  cp -a "$I/libgallium_dri.so" "$STAGE/vendor/lib/"
  for l in libEGL_mesa libGLESv1_CM_mesa libGLESv2_mesa; do
    cp -aL "$I/$l.so" "$STAGE/vendor/lib/egl/$l.so"
  done
  ( cd "$STAGE" && find . -name '*.so' -exec ls -l {} \; )
}

# Every NEEDED lib must be one the device has, and every undefined symbol must
# be exported by the AOSP 13 build of that lib (LLNDK / VNDK-SP / vendor).
step_check() {
  log "check NEEDED + undefined symbols against $AOSP_OUT"
  local B=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin O=$AOSP_OUT S=$STAGE/vendor/lib bad=0
  declare -A P=(
    [libc.so]=$O/system/apex/com.android.runtime/lib/bionic/libc.so
    [libm.so]=$O/system/apex/com.android.runtime/lib/bionic/libm.so
    [libdl.so]=$O/system/apex/com.android.runtime/lib/bionic/libdl.so
    [liblog.so]=$O/system/lib/liblog.so
    [libsync.so]=$O/system/lib/libsync.so
    [libnativewindow.so]=$O/system/lib/libnativewindow.so
    [libhardware.so]=$O/system/apex/com.android.vndk.current/lib/libhardware.so
    [libz.so]=$O/system/apex/com.android.vndk.current/lib/libz.so
    [libdrm.so]=$O/vendor/lib/libdrm.so
    [libgallium_dri.so]=$S/libgallium_dri.so)
  for f in "$S"/libgallium_dri.so "$S"/egl/*.so; do
    local needed defs
    needed=$("$B/llvm-readelf" -d "$f" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
    defs=$(for n in $needed; do
             [ -n "${P[$n]:-}" ] || { echo "UNEXPECTED NEEDED $n" >&2; continue; }
             "$B/llvm-nm" -D --defined-only "${P[$n]}" | awk '{sub(/@.*/,"",$NF); print $NF}'
           done | sort -u)
    local missing
    missing=$(comm -23 <("$B/llvm-nm" -D --undefined-only "$f" | awk '$1=="U"{sub(/@.*/,"",$2); print $2}' | sort -u) \
                       <(echo "$defs"))
    printf '%-24s %9s B  NEEDED: %s\n' "$(basename "$f")" "$(stat -c %s "$f")" "$(echo $needed)"
    [ -z "$missing" ] || { echo "  unresolved: $missing"; bad=1; }
  done
  return $bad
}

steps=${*:-"ndk venv hostdeps host androidpc android stage check"}
for s in $steps; do "step_$s"; done
