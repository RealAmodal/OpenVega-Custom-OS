#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""drm_hwcomposer: announce the headless primary display to SurfaceFlinger.

With no connected connector (HDMI unplugged / VM), FinalizeDisplayBinding creates
a null primary display but never sends a hotplug for it, so SurfaceFlinger aborts
with "Missing HWC primary display". Schedule the hotplug like a real bind does.
"""
import sys, pathlib
root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".")
p = root / "external/drm_hwcomposer/hwc2_device/DrmHwcTwo.cpp"
s = p.read_text()
old = "    displays_[kPrimaryDisplay]->SetPipeline(nullptr);\n  }\n"
new = ("    displays_[kPrimaryDisplay]->SetPipeline(nullptr);\n"
       "    /* CALLIE-HWC-HEADLESS */ ScheduleHotplugEvent(kPrimaryDisplay, true);\n  }\n")
if "CALLIE-HWC-HEADLESS" not in s:
    assert s.count(old) == 1, "anchor not found"
    p.write_text(s.replace(old, new))

# The null display never runs ChosePreferredConfig (only SetPipeline(non-null)
# does), so it has no modes: SurfaceFlinger aborts "HWC returned no active mode".
p = root / "external/drm_hwcomposer/hwc2_device/HwcDisplay.cpp"
s = p.read_text()
old = "    SetClientTarget(nullptr, -1, 0, {});\n"
new = old + "    /* CALLIE-HWC-HEADLESS */ if (handle_ == kPrimaryDisplay) ChosePreferredConfig();\n"
if "CALLIE-HWC-HEADLESS" not in s:
    assert s.count(old) == 1, "HwcDisplay anchor not found"
    p.write_text(s.replace(old, new))

# Headless mode = the HDMI TV mode, so layouts match the device.
p = root / "external/drm_hwcomposer/hwc2_device/HwcDisplayConfigs.cpp"
s = p.read_text()
for a, b in (("kHeadlessModeDisplayWidthPx = 1024;", "kHeadlessModeDisplayWidthPx = 1920; /* CALLIE-HWC-HEADLESS */"),
             ("kHeadlessModeDisplayHeightPx = 768;", "kHeadlessModeDisplayHeightPx = 1080;")):
    if b not in s:
        assert s.count(a) == 1, a
        s = s.replace(a, b)
p.write_text(s)
# HDMI re-plug: DrmDisplayPipeline::CreatePipeline() can return null (no free
# encoder/CRTC binding at that instant) and BindDisplay(nullptr) then crashed
# the composer (SIGSEGV at DrmHwcTwo.cpp:97), which killed
# SurfaceFlinger and restarted the framework. Retry briefly, else skip: the
# connector stays unattached and the next hotplug uevent tries again.
p = root / "external/drm_hwcomposer/drm/ResourceManager.cpp"
s = p.read_text()
TAG = "CALLIE-HWC-REPLUG"
if TAG not in s:
    old = ("        auto pipeline = DrmDisplayPipeline::CreatePipeline(*conn);\n"
           "        frontend_interface_->BindDisplay(pipeline.get());\n"
           "        attached_pipelines_[conn] = std::move(pipeline);\n")
    new = ("        auto pipeline = DrmDisplayPipeline::CreatePipeline(*conn);\n"
           "        /* %s */\n"
           "        for (int retry = 0; !pipeline && retry < 5; retry++) {\n"
           "          usleep(100000);\n"
           "          pipeline = DrmDisplayPipeline::CreatePipeline(*conn);\n"
           "        }\n"
           "        if (!pipeline) {\n"
           "          ALOGE(\"%%s: no pipeline for connector %%s, waiting for the next hotplug\",\n"
           "                __func__, conn->GetName().c_str());\n"
           "          continue;\n"
           "        }\n"
           "        frontend_interface_->BindDisplay(pipeline.get());\n"
           "        attached_pipelines_[conn] = std::move(pipeline);\n") % TAG
    assert s.count(old) == 1, "ResourceManager anchor"
    s = s.replace(old, new)
    if "#include <unistd.h>" not in s:
        s = s.replace("#include <sys/stat.h>\n", "#include <sys/stat.h>\n#include <unistd.h>\n", 1)
    p.write_text(s)
print("apply_hwc_headless: ok")
