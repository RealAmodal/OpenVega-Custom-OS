#!/bin/busybox sh
# SPDX-License-Identifier: Apache-2.0
# Callie pre-init: feed the watchdog, open a USB serial log, unpack the Android
# root (xz cpio) into tmpfs, then hand PID 1 to Android's first-stage init.
#
# Watchdog: the hardware resets the stick about 30 s after the handoff unless
# something feeds it, so /openvega-watchdog starts first. It keeps its open fd across
# switch_root and keeps feeding for the whole run, so Android's watchdogd is
# not started (the device allows only one opener).
#
# Log: kmsg is mirrored to a USB CDC-ACM
# gadget (host sees a new /dev/ttyACM*). Its fds also survive switch_root.
BB=/bin/busybox
$BB mount -t devtmpfs devtmpfs /dev
$BB mount -t proc proc /proc
$BB mount -t sysfs sysfs /sys
log() { echo "$1" > /dev/kmsg; }
ck() { /bin/ckpt "$1" "$2" >/dev/null 2>&1; }  # retained RAM: 42 start, 43 unpacked, 44 switch_root
ck 42 $$

/openvega-watchdog >/dev/kmsg 2>&1 &
log "CALLIE-PREINIT watchdog feeder started"

if [ -x /openvega-kms ]; then
    (
        for i in $($BB seq 1 30); do test -c /dev/dri/card0 && break; $BB sleep 1; done
        echo "CALLIE-PREINIT card0 after ${i}s" > /dev/kmsg
        exec /openvega-kms > /dev/kmsg 2>&1
    ) &
fi

usb_log() {
    $BB mount -t configfs configfs /sys/kernel/config || return 1
    G=/sys/kernel/config/usb_gadget/callie
    $BB mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" "$G/functions/acm.usb0" || return 1
    echo 0x1d6b > "$G/idVendor"
    echo 0x0104 > "$G/idProduct"
    echo CALLIEAOSP01 > "$G/strings/0x409/serialnumber"
    echo Callie > "$G/strings/0x409/manufacturer"
    echo 'Callie AOSP serial log' > "$G/strings/0x409/product"
    echo 'kmsg' > "$G/configs/c.1/strings/0x409/configuration"
    $BB ln -s "$G/functions/acm.usb0" "$G/configs/c.1/acm.usb0"
    UDC=$($BB ls /sys/class/udc 2>/dev/null | $BB head -n 1)
    test -n "$UDC" || return 1
    echo "$UDC" > "$G/UDC" || return 1
    for i in 1 2 3 4 5; do test -c /dev/ttyGS0 && break; $BB sleep 1; done
    test -c /dev/ttyGS0 || return 1
    $BB stty -F /dev/ttyGS0 raw -echo 2>/dev/null
    $BB cat /dev/kmsg > /dev/ttyGS0 &
    log "CALLIE-PREINIT usb serial log on $UDC"
}
usb_log || log "CALLIE-PREINIT usb serial log unavailable"

# Display unblack: stock shutdown leaves the display mixer
# black pattern on and only the TEE can clear it (needs our kernel and an
# optee-enabled DTB). The HDMI black bit is cleared by the driver itself after
# Android's modeset.
# Backgrounded: this is an OP-TEE call; when stock had left the
# TEE busy it blocked forever here and the root was never streamed.
if [ -f /callie-cmu.ko ]; then
    ( $BB insmod /callie-cmu.ko >/dev/null 2>&1 && ck 46 1 ) &
    log "CALLIE-PREINIT mixer black pattern off requested (background)"
fi

# Optional: go back to Vega OS after AUTOREBOOT s. 0 or no file means never.
# Survives switch_root like the feeder.
AUTOREBOOT=$($BB cat /autoreboot 2>/dev/null || echo 0)
[ "$AUTOREBOOT" -gt 0 ] && (
    exec 9>/dev/kmsg 8>/proc/sysrq-trigger
    $BB sleep $AUTOREBOOT
    echo "CALLIE-PREINIT auto warm reboot after ${AUTOREBOOT}s (sysrq b)" >&9
    echo b >&8
    $BB reboot -f
) &
log "CALLIE-PREINIT automatic return to Vega OS: ${AUTOREBOOT}s (0 = never)"

# Payload source: /payload.cpio.xz inside the initramfs, or (stream mode, when
# the root is over the loader's 128 MiB initramfs cap) /payload.size bytes of
# xz read from the USB ACM channel: the host waits for "payload-ready" and
# writes the file. xz crc32 rejects corrupt data.
if [ -e /payload.size ] && [ -c /dev/ttyGS0 ]; then
    SRC=usb
elif [ -e /payload.cpio.xz ]; then
    SRC=file
else
    log "CALLIE-PREINIT no payload, idling"
    while true; do $BB sleep 3600; done
fi
# Swap before unpacking: the Android root (~680 MB) lives in tmpfs, and on this
# 963 MB device unpacking it with no swap ran out of memory. Cold tmpfs pages go to compressed zram0; Android
# keeps using it (rootdir/callie-swap.sh skips its own setup when active).
if [ -b /dev/zram0 ] && ! $BB grep -q zram0 /proc/swaps; then
    echo 1073741824 > /sys/block/zram0/disksize && $BB mkswap /dev/zram0 >/dev/null 2>&1 && \
        $BB swapon /dev/zram0 && log "CALLIE-PREINIT zram0 swap on (1 GiB)"
fi
log "CALLIE-PREINIT unpacking android root (source=$SRC)"
$BB mount -t tmpfs -o mode=0755,size=800m tmpfs /newroot || log "CALLIE-PREINIT-FAILED tmpfs"
cd /newroot
if [ "$SRC" = usb ]; then
    SZ=$($BB cat /payload.size)
    $BB stty -F /dev/ttyGS0 raw -echo 2>/dev/null
    log "CALLIE-PREINIT payload-ready size=$SZ"
    # callie-rx: magic sync, exact length, reopen on EOF, progress to kmsg.
    ( /bin/callie-rx /dev/ttyGS0 "$SZ" | $BB unxz -c || echo fail > /xzfail ) | $BB cpio -idm 2>/dev/null
    if [ -e /xzfail ]; then log "CALLIE-PREINIT-FAILED usb payload (xz check)"; fi
elif ! $BB unxz -c /payload.cpio.xz | $BB cpio -idm 2>/dev/null; then
    log "CALLIE-PREINIT-FAILED unpack"
fi
cd /
# Overrides in the small startup filesystem, so a change needs no new download:
# files under /overlay replace their counterparts in the Android root.
if [ -d /overlay ]; then
    $BB cp -a /overlay/. /newroot/ && log "CALLIE-PREINIT overlay applied"
fi
$BB rm -f /payload.cpio.xz
test -x /newroot/init || log "CALLIE-PREINIT-FAILED no /init in payload"
ck 43 "$($BB du -sm /newroot 2>/dev/null | $BB cut -f1)"
log "CALLIE-PREINIT unpacked, switching root"
$BB umount -l /sys/kernel/config 2>/dev/null
$BB umount -l /sys
$BB umount -l /proc
$BB umount -l /dev
ck 44 0
exec $BB switch_root /newroot /init
