#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""No-SELinux compatibility layer for AOSP 13 on the 532N kernel (SMACK, no selinuxfs).

Idempotently inserts guards into the AOSP tree given as argv[1]:
  * libselinux: kernel-facing primitives become no-ops / fixed contexts when
    is_selinux_enabled() == 0 (no selinuxfs). Nothing writes /proc/*/attr, so
    SMACK labels stay unchanged.
  * init: selinux_setup skips policy load/enforce when the kernel has no selinuxfs.
"""
import pathlib
import re
import sys

TAG = "CALLIE-NOSEL"
ROOT = pathlib.Path(sys.argv[1])
SRC = ROOT / "external/selinux/libselinux/src"

# Contexts handed out when SELinux is absent. The compute result must differ from
# getcon(), or init's ComputeContextFromExecutable() rejects every service.
SELF = '"u:r:kernel:s0"'
FILE = '"u:object_r:system_file:s0"'
NEW = '"u:r:callie_unconfined:s0"'

GET = "if (is_selinux_enabled() == 0) { *%s = strdup(%s); return *%s ? (int)strlen(*%s) + 1 : -1; }"
OK = "if (is_selinux_enabled() == 0) return 0;"
GET0 = "if (is_selinux_enabled() == 0) { *%s = strdup(%s); return *%s ? 0 : -1; }"

LIBSELINUX = [
    ("procattr.c", r"static int getprocattrcon_raw\(", GET0 % ("context", SELF, "context")),
    ("procattr.c", r"static int setprocattrcon_raw\(", OK),
    ("getfilecon.c", r"int getfilecon_raw\(", GET % ("context", FILE, "context", "context")),
    ("lgetfilecon.c", r"int lgetfilecon_raw\(", GET % ("context", FILE, "context", "context")),
    ("fgetfilecon.c", r"int fgetfilecon_raw\(", GET % ("context", FILE, "context", "context")),
    ("setfilecon.c", r"int setfilecon_raw\(", OK),
    ("lsetfilecon.c", r"int lsetfilecon_raw\(", OK),
    ("fsetfilecon.c", r"int fsetfilecon_raw\(", OK),
    ("getpeercon.c", r"int getpeercon_raw\(", GET0 % ("context", SELF, "context")),
    ("compute_create.c", r"int security_compute_create_name_raw\(",
     "if (is_selinux_enabled() == 0) { *newcon = strdup(%s); return *newcon ? 0 : -1; }" % NEW),
    ("compute_av.c", r"int security_compute_av_flags_raw\(",
     "if (is_selinux_enabled() == 0) { avd->allowed = ~0U; avd->decided = ~0U; avd->auditallow = 0; "
     "avd->auditdeny = 0; avd->seqno = 0; avd->flags = SELINUX_AVD_FLAGS_PERMISSIVE; return 0; }"),
    ("checkAccess.c", r"int selinux_check_access\(", OK),
    ("sestatus.c", r"int selinux_status_open\(", OK),
    ("sestatus.c", r"int selinux_status_updated\(", OK),
    ("sestatus.c", r"int selinux_status_getenforce\(", OK),
    ("getenforce.c", r"int security_getenforce\(", OK),
]

INIT_SELINUX = ROOT / "system/core/init/selinux.cpp"
INIT_GUARD = r"""
    // %s: the 532N kernel has no SELinux (SMACK is its LSM). Skip policy
    // load/enforcement; libselinux answers with fixed contexts.
    if (access("/sys/fs/selinux", F_OK) != 0 ||
        (android::base::ReadFileToString("/proc/filesystems", &policy) &&
         policy.find("selinuxfs") == std::string::npos)) {
        LOG(INFO) << "%s: kernel has no SELinux, continuing without a policy";
        setenv(kEnvSelinuxStartedAt, std::to_string(start_time.time_since_epoch().count()).c_str(), 1);
        const char* nosel_path = "/system/bin/init";
        const char* nosel_args[] = {nosel_path, "second_stage", nullptr};
        execv(nosel_path, const_cast<char**>(nosel_args));
        PLOG(FATAL) << "execv(\"" << nosel_path << "\") failed";
    }
""" % (TAG, TAG)


def insert_after_open_brace(path, signature, code):
    text = path.read_text()
    m = re.search(signature, text)
    if not m:
        raise SystemExit(f"{path}: signature not found: {signature}")
    brace = text.index("{", m.end())
    if text[brace + 1 :].lstrip().startswith(f"/* {TAG} */"):
        return "patch already applied, skipping"
    text = text[: brace + 1] + f"\n\t/* {TAG} */ {code}" + text[brace + 1 :]
    path.write_text(text)
    return "patch applied"


def ensure_includes(path, headers):
    text = path.read_text()
    missing = [h for h in headers if f"#include <{h}>" not in text]
    if missing:
        text = "".join(f"#include <{h}>\n" for h in missing) + text
        path.write_text(text)


def patch_init():
    text = INIT_SELINUX.read_text()
    if TAG in text:
        return "patch already applied, skipping"
    anchor = "    MountMissingSystemPartitions();\n\n    SelinuxSetupKernelLogging();\n"
    if anchor not in text:
        raise SystemExit("init/selinux.cpp: anchor not found")
    head, tail = text.split(anchor, 1)
    # `policy` is declared later in SetupSelinux; declare it before the guard.
    tail = tail.replace("    // Read the policy before potentially killing snapuserd.\n    std::string policy;\n",
                        "    // Read the policy before potentially killing snapuserd.\n", 1)
    text = head + anchor + "\n    std::string policy;" + INIT_GUARD + tail
    INIT_SELINUX.write_text(text)
    return "patch applied"


FIRST_STAGE = ROOT / "system/core/init/first_stage_init.cpp"


def patch_first_stage():
    text = FIRST_STAGE.read_text()
    if TAG in text:
        return "patch already applied, skipping"
    old = '    CHECKCALL(mount("selinuxfs", "/sys/fs/selinux", "selinuxfs", 0, NULL));\n'
    new = ('    // %s: no selinuxfs on the 532N kernel; the mount is optional.\n'
           '    mount("selinuxfs", "/sys/fs/selinux", "selinuxfs", 0, NULL);\n' % TAG)
    if old not in text:
        raise SystemExit("first_stage_init.cpp: selinuxfs CHECKCALL not found")
    FIRST_STAGE.write_text(text.replace(old, new, 1))
    return "patch applied"


def main():
    for name, sig, code in LIBSELINUX:
        path = SRC / name
        ensure_includes(path, ["string.h", "stdlib.h", "selinux/selinux.h"])
        print(f"{name}: {insert_after_open_brace(path, sig, code)}")
    print(f"init/selinux.cpp: {patch_init()}")
    print(f"init/first_stage_init.cpp: {patch_first_stage()}")


if __name__ == "__main__":
    main()
