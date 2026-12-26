#!/system/bin/sh
# Mirror logcat (info+) to kmsg. callie-klog writes one line per write() and
# cuts each to 900 bytes: /dev/kmsg rejects writes over its ~1 KB record limit
# (EINVAL), which made plain logcat (stdio_to_kmsg) exit every few seconds.
exec /system/bin/logcat -b main,system,crash -v brief '*:I' | /vendor/bin/callie-klog
