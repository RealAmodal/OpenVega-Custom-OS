#!/system/bin/sh
# Run once at sys.boot_completed=1 (init.callie.rc): keep the HDMI output
# awake. /data is RAM-backed, so this is re-applied every boot. Retries until
# the settings provider answers.
for i in 1 2 3 4 5 6 7 8 9 10; do
    settings put system screen_off_timeout 2147483647 && break
    sleep 2
done
svc power stayon true
# /data is RAM-backed and Android defaults to Wi-Fi off: switch it on.
cmd wifi set-wifi-enabled enabled
echo "callie-tune: anim=$(settings get global window_animation_scale) screen_off=$(settings get system screen_off_timeout) size=$(wm size | tail -1)" > /dev/kmsg
