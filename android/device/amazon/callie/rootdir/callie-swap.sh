#!/system/bin/sh
# zram0 swap (1 GiB). preinit normally enables it before unpacking the root;
# only set it up here when it is not active (mkswap on an active swap device
# would destroy the pages already swapped out).
grep -q zram0 /proc/swaps && { echo "callie-swap: zram0 already active" > /dev/kmsg; exit 0; }
echo 1073741824 > /sys/block/zram0/disksize
mkswap /dev/block/zram0 && swapon /dev/block/zram0 && echo "callie-swap: zram0 swap on" > /dev/kmsg
