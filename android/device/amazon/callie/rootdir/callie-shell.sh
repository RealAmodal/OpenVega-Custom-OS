#!/system/bin/sh
# Root command line on the pre-init's USB ACM gadget (/dev/ttyGS0, raw).
# One command per line; output goes back on the same channel, interleaved
# with the kmsg mirror.
exec </dev/ttyGS0 >/dev/ttyGS0 2>&1
echo "CALLIE-SHELL ready pid $$"
while IFS= read -r line; do eval "$line"; done
