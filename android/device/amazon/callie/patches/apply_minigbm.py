#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Register the 532N DRM driver ("mediatek", no MTK GEM ioctls) as a minigbm dumb backend.

Dumb create/map/destroy and PRIME are DRM_RENDER_ALLOW in 6.1, so gralloc can
allocate on /dev/dri/card0 while the composer is DRM master. Idempotent.
"""
import pathlib, sys

TAG = "CALLIE-MINIGBM"
root = pathlib.Path(sys.argv[1]) / "external/minigbm"

dumb = root / "dumb_driver.c"
t = dumb.read_text()
if TAG not in t:
    t = t.replace("INIT_DUMB_DRIVER(vkms)\n",
                  "INIT_DUMB_DRIVER(vkms)\n#ifndef DRV_MEDIATEK\n/* %s */ INIT_DUMB_DRIVER(mediatek)\n#endif\n" % TAG, 1)
    assert TAG in t, "dumb_driver.c anchor"
    dumb.write_text(t)

drv = root / "drv.c"
t = drv.read_text()
if TAG not in t:
    t = t.replace("extern const struct backend backend_vkms;\n",
                  "extern const struct backend backend_vkms;\n#ifndef DRV_MEDIATEK\n"
                  "extern const struct backend backend_mediatek;\n#endif\n", 1)
    t = t.replace("&backend_udl,\t   &backend_virtgpu, &backend_vkms\n",
                  "&backend_udl,\t   &backend_virtgpu, &backend_vkms,\n#ifndef DRV_MEDIATEK\n"
                  "\t\t/* %s */ &backend_mediatek,\n#endif\n" % TAG, 1)
    assert TAG in t, "drv.c anchor"
    drv.write_text(t)

# A primary node opener becomes DRM master when none exists. The allocator
# starts before the composer, so it must give master up or drm_hwcomposer
# fails with "DRM/KMS master access required".
gd = root / "cros_gralloc/cros_gralloc_driver.cc"
t = gd.read_text()
if TAG not in t:
    old = "\tif (fd < 0)\n\t\treturn NULL;\n\n\tdrv = drv_create(fd);\n"
    assert old in t, "cros_gralloc_driver.cc anchor"
    t = t.replace(old, "\tif (fd < 0)\n\t\treturn NULL;\n\n"
                  "\t/* %s */ if (drmIsMaster(fd))\n\t\tdrmDropMaster(fd);\n\n"
                  "\tdrv = drv_create(fd);\n" % TAG, 1)
    gd.write_text(t)
# Mesa panfrost on Valhall (Mali-G310) refuses imported linear buffers whose
# row pitch is not a multiple of 64 bytes ("WSI pitch not properly aligned",
# src/panfrost/lib/pan_mod.c). The 532N dumb ioctl returns pitch = width*bpp,
# so pad the width to 64 px for the mediatek backend (any bpp -> 64-byte rows).
TAG2 = "CALLIE-MINIGBM-PITCH"
t = dumb.read_text()
if TAG2 not in t:
    old = "#ifndef DRV_MEDIATEK\n/* %s */ INIT_DUMB_DRIVER(mediatek)\n#endif\n" % TAG
    assert old in t, "dumb_driver.c mediatek anchor"
    new = ("#ifndef DRV_MEDIATEK\n"
           "/* %s: pad width to 64 px so every row pitch is a multiple of 64 bytes (panfrost import) */\n"
           "static int mediatek_dumb_bo_create(struct bo *bo, uint32_t width, uint32_t height,\n"
           "\t\t\t\t   uint32_t format, uint64_t use_flags)\n"
           "{\n\treturn drv_dumb_bo_create(bo, ALIGN(width, 64), height, format, use_flags);\n}\n\n"
           "static int mediatek_dumb_bo_create_with_modifiers(struct bo *bo, uint32_t width, uint32_t height,\n"
           "\t\t\t\t\t\t  uint32_t format, const uint64_t *modifiers, uint32_t count)\n"
           "{\n\tfor (uint32_t i = 0; i < count; i++)\n"
           "\t\tif (modifiers[i] == DRM_FORMAT_MOD_LINEAR)\n"
           "\t\t\treturn mediatek_dumb_bo_create(bo, width, height, format, 0);\n"
           "\treturn -EINVAL;\n}\n\n"
           "const struct backend backend_mediatek = {\n"
           "\t.name = \"mediatek\",\n"
           "\t.init = dumb_driver_init,\n"
           "\t.bo_create = mediatek_dumb_bo_create,\n"
           "\t.bo_create_with_modifiers = mediatek_dumb_bo_create_with_modifiers,\n"
           "\t.bo_destroy = drv_dumb_bo_destroy,\n"
           "\t.bo_import = drv_prime_bo_import,\n"
           "\t.bo_map = drv_dumb_bo_map,\n"
           "\t.bo_unmap = drv_bo_munmap,\n"
           "\t.resolve_format_and_use_flags = drv_resolve_format_and_use_flags_helper,\n"
           "};\n#endif\n") % TAG2
    t = t.replace(old, new, 1)
    dumb.write_text(t)
print("minigbm: patch applied")
