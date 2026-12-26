#!/system/bin/sh
# Run at sys.boot_completed=1 (init.callie.rc). /data is RAM-backed, so the
# bundled user apps (app stores) are installed again on every boot from
# /vendor/etc/callie/apps.
for apk in /vendor/etc/callie/apps/*.apk; do
    [ -f "$apk" ] || continue
    out=$(pm install -r "$apk" 2>&1)
    echo "callie-apps: $(basename "$apk"): $out" > /dev/kmsg
done
