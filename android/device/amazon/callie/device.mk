# SPDX-License-Identifier: Apache-2.0
LOCAL_PATH := device/amazon/callie

PRODUCT_SHIPPING_API_LEVEL := 33
PRODUCT_USE_DYNAMIC_PARTITIONS := false
OVERRIDE_TARGET_FLATTEN_APEX := true
PRODUCT_CHARACTERISTICS := tv
PRODUCT_AAPT_CONFIG := normal large xlarge tvdpi hdpi xhdpi
PRODUCT_AAPT_PREF_CONFIG := xhdpi

# --- TV UI: launcher first, nothing else ---------------------------------
PRODUCT_PACKAGES += \
    vndservicemanager \
    TvSampleLeanbackLauncher \
    TvProvision \
    TvProvider \
    librs_jni \
    FusedLocation \
    fonts.xml \
    TvSettings

# --- Graphics: KMS composer, minigbm and Mesa GLES --------------
PRODUCT_PACKAGES += \
    hwcomposer.drm \
    android.hardware.graphics.composer@2.4-service \
    android.hardware.graphics.allocator@4.0-service.minigbm \
    android.hardware.graphics.mapper@4.0-impl.minigbm \
    libEGL_angle libGLESv1_CM_angle libGLESv2_angle \
    vulkan.pastel

PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.hwcomposer=drm \
    ro.hardware.gralloc=minigbm \
    ro.hardware.egl=mesa \
    ro.hardware.vulkan=pastel \
    ro.opengles.version=196609 \
    ro.sf.lcd_density=320 \
    debug.renderengine.backend=skiaglthreaded \
    ro.surface_flinger.max_frame_buffer_acquired_buffers=3 \
    vendor.hwc.drm.device=/dev/dri/card0

# GPU: Mali-G310 via stock Panthor (kernel) + Mesa 26.2.8 panfrost (EGL/GLES,
# android/tools/mesa-android, added after the build as /vendor/lib/egl/*_mesa.so
# and /vendor/lib/libgallium_dri.so). ANGLE/SwiftShader stay installed: set
# ro.hardware.egl=angle to fall back. gralloc.minigbm gives Mesa exact buffer
# layouts (CrOS gralloc path) instead of its fallback guesser.
PRODUCT_PACKAGES += gralloc.minigbm

# --- Kernel compatibility --------------------
PRODUCT_VENDOR_PROPERTIES += \
    sys.use_memfd=true \
    ro.crypto.state=unencrypted \
    ro.setupwizard.mode=DISABLED \
    config.disable_bluetooth=true \
    config.disable_cameraservice=true

# --- Platform files -------------------------------------------------------
PRODUCT_COPY_FILES += \
    $(LOCAL_PATH)/rootdir/init.callie.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/hw/init.callie.rc \
    $(LOCAL_PATH)/rootdir/callie-data.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-data.sh \
    $(LOCAL_PATH)/rootdir/callie-tune.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-tune.sh \
    $(LOCAL_PATH)/rootdir/callie-apps.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-apps.sh \
    $(LOCAL_PATH)/rootdir/callie-swap.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-swap.sh \
    $(LOCAL_PATH)/rootdir/callie-shell.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-shell.sh \
    $(LOCAL_PATH)/rootdir/callie-logcat.sh:$(TARGET_COPY_OUT_VENDOR)/bin/callie-logcat.sh \
    frameworks/native/data/etc/android.hardware.bluetooth.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth.xml \
    frameworks/native/data/etc/android.hardware.bluetooth_le.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth_le.xml \
    $(LOCAL_PATH)/rootdir/ueventd.callie.rc:$(TARGET_COPY_OUT_VENDOR)/etc/ueventd.rc \
    $(LOCAL_PATH)/rootdir/fstab.callie:$(TARGET_COPY_OUT_VENDOR)/etc/fstab.callie \
    $(LOCAL_PATH)/rootdir/fstab.callie:$(TARGET_COPY_OUT_RAMDISK)/fstab.callie \
    device/google/atv/permissions/tv_core_hardware.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/tv_core_hardware.xml \
    device/google/atv/Generic.kl:$(TARGET_COPY_OUT_SYSTEM)/usr/keylayout/Generic.kl
PRODUCT_OTA_ENFORCE_VINTF_KERNEL_REQUIREMENTS := false

# --- Stub HALs: satisfy the framework VINTF matrix (audio, gatekeeper,
# health, power, thermal) and keep system_server from waiting on them.
PRODUCT_PACKAGES += \
    android.hardware.audio.service \
    android.hardware.audio@7.0-impl \
    android.hardware.audio.effect@7.0-impl \
    audio.primary.default \
    audio.r_submix.default \
    android.hardware.gatekeeper@1.0-service.software \
    android.hardware.security.keymint-service \
    android.hardware.health-service.example \
    android.hardware.power-service.example \
    android.hardware.thermal@2.0-service.mock

AUDIO_POLICY_CONFIG := frameworks/av/services/audiopolicy/config
PRODUCT_COPY_FILES += \
    $(AUDIO_POLICY_CONFIG)/audio_policy_configuration_generic_tv.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_configuration.xml \
    $(LOCAL_PATH)/rootdir/primary_audio_policy_configuration_tv.xml:$(TARGET_COPY_OUT_VENDOR)/etc/primary_audio_policy_configuration_tv.xml \
    $(AUDIO_POLICY_CONFIG)/usb_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/usb_audio_policy_configuration.xml \
    $(AUDIO_POLICY_CONFIG)/r_submix_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/r_submix_audio_policy_configuration.xml \
    $(AUDIO_POLICY_CONFIG)/audio_policy_volumes.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_volumes.xml \
    $(AUDIO_POLICY_CONFIG)/default_volume_tables.xml:$(TARGET_COPY_OUT_VENDOR)/etc/default_volume_tables.xml \
    $(AUDIO_POLICY_CONFIG)/surround_sound_configuration_5_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/surround_sound_configuration_5_0.xml \
    frameworks/av/media/libeffects/data/audio_effects.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_effects.xml

# Bluetooth: MT7663 via vendor btmtksdio (/dev/stpbt). Stock HIDL 1.0 HAL loads
# libbt-vendor.so (android/tools/libbt-vendor-stpbt); module, controller firmware
# and the lib are added after the build.
PRODUCT_PACKAGES += \
    android.hardware.bluetooth@1.0-service \
    android.hardware.bluetooth@1.0-impl

# Android 13 enables Bluetooth profiles from these properties (default off).
# HID Host = BLE HID-over-GATT remotes (Fire TV remote): without it a remote
# bonds but no input device is created and TvSettings drops the bond.
PRODUCT_VENDOR_PROPERTIES += \
    bluetooth.profile.hid.host.enabled=true

# Wi-Fi (MT7663 via stock wlan_mt76x3_sdio.ko, loaded by init.callie.rc):
# wpa_supplicant (installs its own rc + AIDL VINTF fragment), no vendor HAL,
# no Wi-Fi Direct feature (the driver's p2p0 is not set up).
PRODUCT_PACKAGES += wpa_supplicant
PRODUCT_COPY_FILES += \
    external/wpa_supplicant_8/wpa_supplicant/wpa_supplicant_template.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/wpa_supplicant.conf \
    $(LOCAL_PATH)/rootdir/wpa_supplicant_overlay.conf:$(TARGET_COPY_OUT_VENDOR)/etc/wifi/wpa_supplicant_overlay.conf \
    frameworks/native/data/etc/android.hardware.wifi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.xml
PRODUCT_VENDOR_PROPERTIES += wifi.interface=wlan0

# Basic TV usability (CDD 3.4.1 WebView, 3.8.14 PiP via SystemUI, preloaded IME):
# SystemUI picks its TV variant from res/values-television on a TV device;
# LeanbackIME is the D-pad on-screen keyboard. WebView is no longer trimmed
# (android/tools/trim-m4.txt).
PRODUCT_PACKAGES += \
    SystemUI \
    LeanbackIME

# ATV runtime resource overlays (existing modules, same as atv_base): TV UI
# mode defaults, settings-provider and Wi-Fi defaults for TV.
PRODUCT_PACKAGES += \
    TvFrameworkOverlay \
    TvSettingsProviderOverlay \
    TvWifiOverlay

PRODUCT_VENDOR_PROPERTIES += ro.adb.secure=1

# HDMI audio: built-in MT8698 AFE (device tree audio-controller@11228000 and
# sound) -> ALSA card 0 "mt-snd-card", device 0 HDMI_Playback.
# Primary HAL = Linaro's tinyalsa HAL (card 0 / device 0, 48 kHz, 1024x4 periods),
# policy = one PCM output to HDMI (rootdir/primary_audio_policy_configuration_tv.xml).
PRODUCT_PACKAGES += \
    audio.primary.poplar \
    tinyplay \
    tinymix \
    tinypcminfo
PRODUCT_VENDOR_PROPERTIES += \
    ro.hardware.audio.primary=poplar \
    ro.config.media_vol_default=15
