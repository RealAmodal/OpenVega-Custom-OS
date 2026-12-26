# SPDX-License-Identifier: Apache-2.0
# 32-bit ARMv7, prebuilt 532N-derived kernel (not built here).
TARGET_ARCH := arm
TARGET_ARCH_VARIANT := armv8-2a
TARGET_CPU_ABI := armeabi-v7a
TARGET_CPU_ABI2 := armeabi
TARGET_CPU_VARIANT := cortex-a55
TARGET_BOARD_PLATFORM := mt8698
TARGET_BOOTLOADER_BOARD_NAME := callie

# 6.1 kernel speaks binder protocol 8 (64-bit binder_uintptr_t).
TARGET_USES_64_BIT_BINDER := true

TARGET_NO_BOOTLOADER := true
TARGET_NO_KERNEL := true
TARGET_NO_RECOVERY := true
BOARD_USES_RECOVERY_AS_BOOT := false

# Images are only used as staging; the bundle packs the unpacked trees.
TARGET_USERIMAGES_USE_EXT4 := true
BOARD_SYSTEMIMAGE_PARTITION_SIZE := 3221225472
BOARD_VENDORIMAGE_PARTITION_SIZE := 268435456
BOARD_VENDORIMAGE_FILE_SYSTEM_TYPE := ext4
TARGET_COPY_OUT_VENDOR := vendor
BOARD_FLASH_BLOCK_SIZE := 4096
BOARD_BUILD_SYSTEM_ROOT_IMAGE := false

BOARD_VNDK_VERSION := current
DEVICE_MANIFEST_FILE := device/amazon/callie/manifest.xml

# No loop devices: APEXes are installed flattened and bind-mounted.
TARGET_FLATTEN_APEX := true

# SELinux is absent from the kernel; policy is still built but never loaded.
BOARD_SEPOLICY_DIRS += device/amazon/callie/sepolicy
SELINUX_IGNORE_NEVERALLOWS := true

# Kernel is prebuilt and checked by measurement, not by VINTF.

BUILD_BROKEN_VENDOR_PROPERTY_NAMESPACE := true
BUILD_BROKEN_ELF_PREBUILT_PRODUCT_COPY_FILES := true

# Wi-Fi: MT7663 fullmac (stock 532N wlan_mt76x3_sdio.ko, cfg80211/nl80211).
# wpa_supplicant only (no vendor Wi-Fi HAL; the framework then uses
# wifi.interface=wlan0). These are make-only variables (not in soong.variables).
BOARD_WPA_SUPPLICANT_DRIVER := NL80211
WPA_SUPPLICANT_VERSION := VER_0_8_X
