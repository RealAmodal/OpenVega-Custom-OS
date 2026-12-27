#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""532N kernel has no bpf() syscall: bpfloader must fail without rebooting init. Idempotent."""
import pathlib, sys

TAG = "CALLIE-NOBPF"
rc = pathlib.Path(sys.argv[1]) / "system/bpf/bpfloader/bpfloader.rc"
text = rc.read_text()
if TAG in text:
    print("bpfloader.rc: patch already applied, skipping")
else:
    old = "    reboot_on_failure reboot,bpfloader-failed\n"
    assert old in text, "bpfloader.rc: reboot_on_failure line not found"
    rc.write_text(text.replace(old, f"    # {TAG}: no bpf() syscall on the 532N kernel; failure is expected.\n", 1))
    print("bpfloader.rc: patch applied")

# netd: libnetd_updatable_init (BPF) and NFLOG failures must not exit netd;
# its onrestart kills zygote, so a netd crash loop is a zygote crash loop.
main = pathlib.Path(sys.argv[1]) / "system/netd/server/main.cpp"
if TAG in main.read_text():
    print("netd main.cpp: patch already applied, skipping")
else:
    import subprocess
    patch = pathlib.Path(__file__).with_name("system-netd-nobpf.patch")
    subprocess.run(["git", "-C", str(main.parents[1]), "apply", str(patch)], check=True)
    print("netd main.cpp: patch applied")

# gpuservice: GpuWork::initialize aborts in BpfMap() without pinned maps.
gw = pathlib.Path(sys.argv[1]) / "frameworks/native/services/gpuservice/gpuwork/GpuWork.cpp"
if TAG in gw.read_text():
    print("GpuWork.cpp: patch already applied, skipping")
else:
    import subprocess
    patch = pathlib.Path(__file__).with_name("frameworks-native-gpuwork-nobpf.patch")
    subprocess.run(["git", "-C", str(pathlib.Path(sys.argv[1]) / "frameworks/native"), "apply", str(patch)], check=True)
    print("GpuWork.cpp: patch applied")

# vold: SetDefaultAcl fails (EOPNOTSUPP) without CONFIG_EXT4_FS_POSIX_ACL, which
# aborts CE storage preparation; treat it as a no-op (CALLIE-NOACL).
ut = pathlib.Path(sys.argv[1]) / "system/vold/Utils.cpp"
if "CALLIE-NOACL" in ut.read_text():
    print("vold Utils.cpp: patch already applied, skipping")
else:
    import subprocess
    patch = pathlib.Path(__file__).with_name("system-vold-noacl.patch")
    subprocess.run(["git", "-C", str(ut.parent), "apply", str(patch)], check=True)
    print("vold Utils.cpp: patch applied")

# system_server: NetworkStatsService -> libnetworkstats BpfMap(path) aborts when
# the pinned map is missing; Wi-Fi metrics hit it as soon as a STA connects.
ns = pathlib.Path(sys.argv[1]) / "packages/modules/Connectivity/service-t/native/libs/libnetworkstats/BpfNetworkStats.cpp"
if "CALLIE-NOBPF" not in ns.read_text():
    import subprocess
    patch = pathlib.Path(__file__).with_name("connectivity-netstats-nobpf.patch")
    subprocess.run(["git", "-C", str(pathlib.Path(sys.argv[1]) / "packages/modules/Connectivity"), "apply", str(patch)], check=True)
    print("BpfNetworkStats.cpp: patch applied")

# netd: no IPv6 MARK target in the 532N kernel -> incoming packet mark rule is
# applied IPv4-first and an IPv6 failure is non-fatal, and IPv6 policy rules are
# skipped (no CONFIG_IPV6_MULTIPLE_TABLES). Else Wi-Fi gets no network.
rc = pathlib.Path(sys.argv[1]) / "system/netd/server/RouteController.cpp"
if "CALLIE-NOMARK6" not in rc.read_text():
    import subprocess
    patch = pathlib.Path(__file__).with_name("system-netd-nomark6.patch")
    subprocess.run(["git", "-C", str(pathlib.Path(sys.argv[1]) / "system/netd"), "apply", str(patch)], check=True)
    print("netd RouteController.cpp: patch applied")

# libmeminfo: GPU memory accounting builds BpfMapRO(path), which aborts when the
# pinned map is missing (reportMemUsage).
mi = pathlib.Path(sys.argv[1]) / "system/memory/libmeminfo/sysmeminfo.cpp"
if "CALLIE-NOBPF" not in mi.read_text():
    import subprocess
    patch = pathlib.Path(__file__).with_name("system-memory-meminfo-nobpf.patch")
    subprocess.run(["git", "-C", str(pathlib.Path(sys.argv[1]) / "system/memory/libmeminfo"), "apply", str(patch)], check=True)
    print("libmeminfo sysmeminfo.cpp: patch applied")
