#!/system/bin/sh
# /data = ext4 in a hot-added zram device. tmpfs on the 6.1 kernel has no
# user.* xattrs, and PackageManager destroys /data/user{,_de}/0 when it cannot
# get/set the "user.serial" xattr. Falls back to tmpfs if anything fails.
log() { echo "CALLIE-DATA $1" > /dev/kmsg; }
n=$(cat /sys/class/zram-control/hot_add 2>/dev/null)
if [ -n "$n" ] && echo 805306368 > /sys/block/zram$n/disksize; then
    i=0; while [ ! -b /dev/block/zram$n ] && [ $i -lt 25 ]; do sleep 0.2; i=$((i+1)); done
    if /system/bin/mke2fs -q -t ext4 -b 4096 -O ^has_journal /dev/block/zram$n &&
       mount -t ext4 -o noatime,nosuid,nodev,discard /dev/block/zram$n /data; then
        log "ext4 on zram$n mounted at /data (768 MiB virtual)"
        exit 0
    fi
fi
log "ext4-on-zram failed (n=$n), falling back to tmpfs"
mount -t tmpfs -o nosuid,nodev,noatime,mode=0771,uid=1000,gid=1000 tmpfs /data
