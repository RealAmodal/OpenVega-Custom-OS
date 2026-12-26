# SPDX-License-Identifier: Apache-2.0
# Callie MT8698 minimal AOSP TV product (Android 13, 32-bit ARMv7).
# Composed from the layers under atv_generic_system.mk, minus updatable APEX
# (no loop devices), large font sets (ramfs/zram budget).

$(call inherit-product, $(SRC_TARGET_DIR)/product/media_system.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/media_system_ext.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/media_product.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/media_vendor.mk)
$(call inherit-product-if-exists, external/roboto-fonts/fonts.mk)
$(call inherit-product-if-exists, frameworks/base/data/keyboards/keyboards.mk)
$(call inherit-product, device/google/atv/products/atv_lowram_defaults.mk)
$(call inherit-product, device/amazon/callie/device.mk)

PRODUCT_IS_ATV := true
PRODUCT_NAME := callie_tv
PRODUCT_DEVICE := callie
PRODUCT_BRAND := Android
PRODUCT_MANUFACTURER := AOSP
PRODUCT_MODEL := Callie MT8698 AOSP TV
