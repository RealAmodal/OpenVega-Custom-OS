#!/bin/busybox sh
# SPDX-License-Identifier: GPL-3.0-only
/bin/ckpt 34 "$$"
# /init.sh - Callie custom-kernel RAM-only userspace.  Runs as PID 1: the
# stage0 /init records checkpoints 32/33 and execs "/bin/busybox sh /init.sh".
#
# RAM-only mounts,
# safety stop when any internal eMMC block device is visible, 90 s watchdog
# feeder (then stops feeding with the fd held open -> hardware-watchdog
# recovery), OPENVEGA markers, USB ACM shell (serial OPENVEGA001) and
# HDMI paint.
#
# Checkpoints (reboot hook ids):
#   34 script start ($$)          35 statfs f_type of / (hex)
#   36 watchdog feeder pid        37 USB gadget bound 1 / failed 0
#   38 HDMI program pid (0=none)  39 verification bitmask (on change)
#   40 heartbeat, seconds since start, every 5 s
#
# Verification bits: 0 kernel banner, 1 PID 1 chain, 2 RAM root fs,
# 3 no mmcblk/sd/loop block devices, 4 eMMC host absent + DT disabled,
# 5 only kernel threads and our own processes.

BB=/bin/busybox
export PATH=/bin:/sbin:/usr/bin:/usr/sbin

ckpt()
{
	/bin/ckpt "$1" "$2" >/dev/null 2>&1
}

$BB mkdir -p /proc /sys /dev /dev/pts /run /tmp
$BB mount -t proc proc /proc
$BB mount -t sysfs sysfs /sys
$BB mount -t devtmpfs devtmpfs /dev 2>/dev/null || true
$BB mkdir -p /dev/pts /run /tmp
$BB mount -t devpts devpts /dev/pts 2>/dev/null || true
$BB mount -t tmpfs tmpfs /run 2>/dev/null || true
$BB mount -t tmpfs tmpfs /tmp 2>/dev/null || true
$BB mdev -s 2>/dev/null || true

read -r START_S _ </proc/uptime
START_S=${START_S%%.*}
case $START_S in ''|*[!0-9]*) START_S=0 ;; esac

ROOT_FTYPE=$($BB stat -f -c %t / 2>/dev/null)
case $ROOT_FTYPE in ''|*[!0-9a-fA-F]*) ROOT_FTYPE=0 ;; esac
ckpt 35 "0x$ROOT_FTYPE"

# Stop if the stick's own storage is visible.
if test -e /sys/class/block/mmcblk0 || test -e /dev/mmcblk0; then
	marker='OPENVEGA-SAFETY-STOP internal-emmc-visible'
	echo "$marker"
	echo "$marker" >/dev/kmsg 2>/dev/null || true
	echo "$marker" >/dev/ttyS1 2>/dev/null || true
	while true; do
		$BB sleep 3600
	done
fi

/openvega-watchdog >>/dev/kmsg 2>&1 &
ckpt 36 "$!"

marker='OPENVEGA-CUSTOM-OS source=261026-532N kernel=OPENVEGA+ userspace=custom-initramfs'
echo "$marker"
echo "$marker" >/dev/kmsg 2>/dev/null || true
echo "$marker" >/dev/ttyS0 2>/dev/null || true
echo "$marker" >/dev/ttyS1 2>/dev/null || true
uname -a

kmsg()
{
	echo "$*" >/dev/kmsg 2>/dev/null || true
}

usb_state()
{
	echo "$1" >/run/usb.state.tmp 2>/dev/null &&
		$BB mv -f /run/usb.state.tmp /run/usb.state 2>/dev/null
}

usb_fail()
{
	usb_state "failed:$1"
	ckpt 37 0
	kmsg "CALLIE-USB-FAILED reason=$1"
	return 1
}

setup_usb_shell()
{
	usb_state configuring
	$BB mount -t configfs configfs /sys/kernel/config 2>/dev/null || true
	G=/sys/kernel/config/usb_gadget/openvega
	$BB mkdir -p "$G/strings/0x409" "$G/configs/c.1/strings/0x409" \
		"$G/functions/acm.usb0" || { usb_fail configfs; return 1; }
	echo 0x1d6b >"$G/idVendor"
	echo 0x0104 >"$G/idProduct"
	echo OPENVEGA001 >"$G/strings/0x409/serialnumber"
	echo OpenVega >"$G/strings/0x409/manufacturer"
	echo 'OpenVega Custom OS' >"$G/strings/0x409/product"
	echo 'USB serial' >"$G/configs/c.1/strings/0x409/configuration"
	$BB ln -s "$G/functions/acm.usb0" "$G/configs/c.1/acm.usb0" 2>/dev/null || true
	UDC=$($BB ls /sys/class/udc 2>/dev/null | $BB head -n 1)
	test -n "$UDC" || { usb_fail no-udc; return 1; }
	echo "$UDC" >"$G/UDC"
	BOUND=$($BB cat "$G/UDC" 2>/dev/null)
	test "$BOUND" = "$UDC" || { usb_fail "bind:$UDC"; return 1; }
	for attempt in 1 2 3 4 5 6 7 8 9 10; do
		test -c /dev/ttyGS0 && break
		$BB sleep 1
	done
	test -c /dev/ttyGS0 || { usb_fail "no-ttyGS0:$UDC"; return 1; }
	usb_state "bound:$UDC"
	ckpt 37 1
	echo 'OPENVEGA-USB-SHELL-READY' >/dev/kmsg 2>/dev/null || true
	# Mirror the whole kernel log (from boot) to the USB serial port so an
	# oops is visible on the host even if the reset loses pstore.
	( exec $BB cat /dev/kmsg >/dev/ttyGS0 2>/dev/null ) &
	while true; do
		$BB setsid $BB sh -c \
			'exec /bin/busybox sh -i </dev/ttyGS0 >/dev/ttyGS0 2>&1'
		$BB sleep 1
	done
}

setup_usb_shell &

# Push the latest verification report to the USB ACM tty every 5 s.  A tty
# write can block while no host reads the port, so every push is bounded.
usb_tty_pusher()
{
	while true; do
		st=
		read -r st 2>/dev/null </run/usb.state
		case $st in
		bound:*)
			if test -c /dev/ttyGS0 && test -s /run/verify.txt; then
				$BB timeout 3 $BB sh -c \
					'cat /run/verify.txt >/dev/ttyGS0' >/dev/null 2>&1
			fi
			;;
		failed:*)
			return 0
			;;
		esac
		$BB sleep 5
	done
}

usb_tty_pusher &

# --------------------------------------------------------------------------
# Verification.  run_verify always runs in a subshell so that a parse error
# can never terminate PID 1.  Outputs: /run/verify.txt, /run/hdmi.txt,
# /run/verify.mask, /run/verify.summary (all replaced atomically).
# --------------------------------------------------------------------------
HDMI_PROG=none
HDMI_PID=0

run_verify()
{
	O=/run/verify.txt.tmp
	: >"$O" || return 1
	v() { echo "$*" >>"$O"; }

	read -r UPF _ </proc/uptime
	UP=${UPF%%.*}
	case $UP in ''|*[!0-9]*) UP=0 ;; esac
	v "CALLIE-VERIFY-BEGIN uptime=$UPF since_start=$((UP - START_S))"

	# (a) kernel banner
	KVER=$($BB cat /proc/version 2>/dev/null)
	EXPECT=$($BB cat /etc/expected-kernel-banner 2>/dev/null)
	B0=0
	if test -n "$EXPECT" && test "$KVER" = "$EXPECT"; then B0=1; fi
	v "a.proc_version=$KVER"
	v "a.expected_banner=$EXPECT"
	v "a.banner_match=$B0"
	# Informational: the boot-log banner is linux_banner itself, which can
	# differ from /proc/version (utsname) on a binary-patched kernel image.
	if ! test -s /run/boot-banner; then
		$BB dmesg 2>/dev/null | $BB grep -m1 'Linux version ' |
			$BB sed 's/^.*Linux version /Linux version /' >/run/boot-banner 2>/dev/null
	fi
	BOOTB=$($BB cat /run/boot-banner 2>/dev/null)
	BB0=0
	if test -n "$EXPECT" && test "$BOOTB" = "$EXPECT"; then BB0=1; fi
	v "a.boot_log_banner=${BOOTB:-unavailable}"
	v "a.boot_log_banner_match=$BB0 (informational, not in mask)"

	# (b) PID 1.  stage0 (/init) execs busybox, so after the exec the kernel
	# reports /proc/1/exe=/bin/busybox and cmdline "sh /init.sh".  /init is
	# accepted if it is still PID 1's image, or if PID 1 is exactly the
	# stage0 exec target and /init is byte-identical to the built stage0.
	P1EXE=$($BB readlink /proc/1/exe 2>/dev/null)
	P1CMD=$($BB tr '\000' ' ' </proc/1/cmdline 2>/dev/null)
	P1CMD=${P1CMD% }
	INIT_SHA=$($BB sha256sum /init 2>/dev/null)
	INIT_SHA=${INIT_SHA%% *}
	STAGE0_SHA=$($BB cat /etc/callie-stage0.sha256 2>/dev/null)
	B1=0
	if test "$$" = 1 && test -n "$STAGE0_SHA" &&
		test "$INIT_SHA" = "$STAGE0_SHA"; then
		if test "$P1EXE" = /init; then
			B1=1
		elif test "$P1EXE" = /bin/busybox && test "$P1CMD" = 'sh /init.sh'; then
			B1=1
		fi
	fi
	v "b.pid1_exe=$P1EXE"
	v "b.pid1_cmdline=$P1CMD"
	v "b.init_sha256=$INIT_SHA stage0_sha256=$STAGE0_SHA"
	v "b.shell_pid=$$ env_HOME=$HOME env_TERM=$TERM"
	v "b.pid1_ok=$B1"

	# (c) root filesystem
	RMT=$($BB awk '$2 == "/" { t = $3 } END { print t }' /proc/mounts 2>/dev/null)
	RST=$($BB stat -f -c %t / 2>/dev/null)
	RSN=$($BB stat -f -c %T / 2>/dev/null)
	B2=0
	case $RMT in
	rootfs|ramfs|tmpfs)
		case $RST in 1021994|858458f6) B2=1 ;; esac
		;;
	esac
	ROOT_DESC="$RMT/$RSN(0x$RST)"
	while IFS= read -r line; do
		v "c.mount=$line"
	done </proc/mounts
	v "c.root_mounts_type=$RMT statfs_type=0x$RST statfs_name=$RSN"
	v "c.root_ram_ok=$B2"

	# (d) block devices
	BAD=
	OTHER=
	for d in /sys/block/*; do
		test -e "$d" || continue
		n=${d##*/}
		case $n in
		mmcblk*|sd*|loop*) BAD="$BAD $n" ;;
		*) OTHER="$OTHER $n" ;;
		esac
	done
	PARTS=$($BB awk 'NF == 4 && $1 ~ /^[0-9]+$/ { print $4 }' /proc/partitions 2>/dev/null)
	for n in $PARTS; do
		case $n in
		mmcblk*|sd*|loop*)
			case " $BAD " in *" $n "*) ;; *) BAD="$BAD $n" ;; esac
			;;
		esac
	done
	BAD=${BAD# }
	OTHER=${OTHER# }
	B3=0
	if test -z "$BAD"; then
		B3=1
		BLOCKDEVS=none
		test -n "$OTHER" && BLOCKDEVS="none (non-storage: $OTHER)"
	else
		BLOCKDEVS=$BAD
	fi
	v "d.sys_block=$($BB ls /sys/block 2>/dev/null | $BB tr '\n' ' ')"
	v "d.proc_partitions=$(echo $PARTS)"
	v "d.forbidden=${BAD:-none}"
	v "d.other=${OTHER:-none}"
	v "d.no_storage_ok=$B3"

	# (e) eMMC host
	MMCH=$($BB ls /sys/class/mmc_host 2>/dev/null | $BB tr '\n' ' ')
	MMCH=${MMCH% }
	DTS=/proc/device-tree/soc/mmc@11230000/status
	test -e "$DTS" || DTS=/sys/firmware/devicetree/base/soc/mmc@11230000/status
	if test -e "$DTS"; then
		MMCS=$($BB tr -d '\000' <"$DTS" 2>/dev/null)
	else
		MMCS=absent
	fi
	# Any host is listed with its controller; only the eMMC controller
	# (11230000) is forbidden. The SDIO Wi-Fi bus (11250000) is not storage;
	# block devices are checked separately in (d).
	EMMC_HOST=0
	MMCD=
	for h in $MMCH; do
		dev=$($BB readlink -f "/sys/class/mmc_host/$h/device" 2>/dev/null)
		dev=${dev##*/}
		MMCD="$MMCD $h=${dev:-unknown}"
		case $dev in *11230000*|unknown|'') EMMC_HOST=1 ;; esac
	done
	B4=0
	if test "$EMMC_HOST" = 0 && test "$MMCS" = disabled; then B4=1; fi
	v "e.mmc_host=${MMCH:-none}"
	v "e.mmc_host_devices=${MMCD# }"
	v "e.dt_mmc@11230000_status=$MMCS"
	v "e.emmc_disabled_ok=$B4"

	# (f) processes: kernel threads (PF_KTHREAD) and our own executables only
	B5=1
	NK=0
	NU=0
	KL=
	UL=
	for p in /proc/[0-9]*; do
		pid=${p##*/}
		st=
		read -r st 2>/dev/null <"$p/stat" || continue
		comm=
		read -r comm 2>/dev/null <"$p/comm"
		rest=${st##*) }
		set -f
		set -- $rest
		set +f
		state=$1
		ppid=$2
		flags=$7
		case $ppid in ''|*[!0-9]*) ppid=? ;; esac
		case $flags in ''|*[!0-9]*) flags=0 ;; esac
		if test $((flags & 2097152)) -ne 0; then
			NK=$((NK + 1))
			KL="$KL $pid:$comm"
			if test ${#KL} -gt 180; then
				v "f.kthreads=${KL# }"
				KL=
			fi
			continue
		fi
		NU=$((NU + 1))
		exe=$($BB readlink "$p/exe" 2>/dev/null)
		case $exe in
		/init|/bin/busybox|/openvega-watchdog|/openvega-kms|/bin/callie-hdmi-card)
			verdict=own ;;
		*)
			if test "$state" = Z; then
				verdict=zombie
			elif test -d "$p"; then
				verdict=FOREIGN
				B5=0
			else
				verdict=exited
			fi
			;;
		esac
		UL="$UL
f.user pid=$pid ppid=$ppid state=$state comm=$comm exe=$exe verdict=$verdict"
	done
	test -n "$KL" && v "f.kthreads=${KL# }"
	echo "${UL#?}" >>"$O"
	v "f.counts kernel_threads=$NK user=$NU"
	v "f.only_kthreads_and_own_ok=$B5"

	# (g) kernel command line, (h) uptime
	v "g.cmdline=$($BB cat /proc/cmdline 2>/dev/null)"
	read -r UPF2 _ </proc/uptime
	v "h.uptime=$UPF2"
	# (i) CPUs online under this kernel (all 4 => no CPU left in the old kernel)
	CPUON=$($BB cat /sys/devices/system/cpu/online 2>/dev/null)
	v "i.cpus_online=${CPUON:-unknown}"

	MASK=$((B0 | (B1 << 1) | (B2 << 2) | (B3 << 3) | (B4 << 4) | (B5 << 5)))
	HEX=$($BB printf '0x%02x' "$MASK")
	USB=$($BB cat /run/usb.state 2>/dev/null)
	v "usb=${USB:-pending} hdmi=$HDMI_PROG:$HDMI_PID"
	v "CALLIE-VERIFY-END mask=$HEX banner=$B0 pid1=$B1 rootram=$B2 nostorage=$B3 emmcoff=$B4 procs=$B5"
	$BB mv -f "$O" /run/verify.txt

	if test "$B1" = 1; then P1S='PID1=/init OK'; else P1S='PID1=/init FAIL'; fi
	{
		echo 'CALLIE CUSTOM KERNEL'
		echo "$KVER"
		echo "$P1S"
		echo "ROOT=$ROOT_DESC"
		echo "BLOCKDEVS=$BLOCKDEVS"
		echo "USB=${USB:-pending}"
		echo "UPTIME=$UP"
		echo "CPUS_ONLINE=${CPUON:-unknown}"
	} >/run/hdmi.txt.tmp && $BB mv -f /run/hdmi.txt.tmp /run/hdmi.txt

	echo "$MASK" >/run/verify.mask.tmp && $BB mv -f /run/verify.mask.tmp /run/verify.mask
	SB=$(echo ${BAD:-none} | $BB tr ' ' ',')
	SO=$(echo ${OTHER:-none} | $BB tr ' ' ',')
	echo "mask=$HEX root=$ROOT_DESC blockdevs=$SB other_blockdevs=$SO usb=${USB:-pending} hdmi=$HDMI_PROG:$HDMI_PID" \
		>/run/verify.summary.tmp &&
		$BB mv -f /run/verify.summary.tmp /run/verify.summary
}

verify_to_kmsg()
{
	# One open per line: /dev/kmsg rate-limits per open file.
	while IFS= read -r line; do
		echo "CALLIE-VERIFY $line" >/dev/kmsg 2>/dev/null
	done </run/verify.txt
	while IFS= read -r line; do
		echo "CALLIE-VERIFY hdmi.txt: $line" >/dev/kmsg 2>/dev/null
	done </run/hdmi.txt
}

VMASK=
verify_pass()
{
	( run_verify ) 2>/dev/null
	m=
	read -r m 2>/dev/null </run/verify.mask
	case $m in ''|*[!0-9]*) m=0 ;; esac
	if test "$m" != "$VMASK"; then
		VMASK=$m
		ckpt 39 "$VMASK"
	fi
	c=$( (IFS=,; m=0; for r in $($BB cat /sys/devices/system/cpu/online 2>/dev/null); do
		a=${r%-*}; b=${r#*-}; i=$a
		while test "$i" -le "$b" 2>/dev/null; do m=$((m | (1 << i))); i=$((i + 1)); done
	done; echo $m) )
	if test "$c" != "${CMASK:-}"; then
		CMASK=$c
		ckpt 41 "$CMASK"
	fi
}

HB_COUNT=0
NEXT_HB=$((START_S + 5))
heartbeat()
{
	read -r NOW _ </proc/uptime
	NOW=${NOW%%.*}
	case $NOW in ''|*[!0-9]*) NOW=$NEXT_HB ;; esac
	ckpt 40 "$((NOW - START_S))"
	HB_COUNT=$((HB_COUNT + 1))
	verify_pass
	SUM=
	read -r SUM 2>/dev/null </run/verify.summary
	kmsg "CALLIE-VERIFY hb=$HB_COUNT t=$((NOW - START_S)) $SUM"
	# Full report to kmsg every 30 s so a ramoops/serial tail holds one.
	if test $((HB_COUNT % 6)) -eq 0; then
		verify_to_kmsg
	fi
	NEXT_HB=$((NEXT_HB + 5))
	if test "$NEXT_HB" -le "$NOW"; then
		NEXT_HB=$((NOW + 5))
	fi
}

heartbeat_if_due()
{
	read -r NOW _ </proc/uptime
	NOW=${NOW%%.*}
	case $NOW in ''|*[!0-9]*) return 0 ;; esac
	if test "$NOW" -ge "$NEXT_HB"; then
		heartbeat
	fi
}

# Initial report so the HDMI renderer has real content from its first frame.
( run_verify ) 2>/dev/null

# Bounded run: PID 1 warm-reboots to stock after AUTOREBOOT s (sysrq b keeps
# retained RAM). The watchdog alone is not enough on this kernel: a vendor
# path keeps kicking it after the feeder stops.
AUTOREBOOT=$($BB cat /etc/autoreboot 2>/dev/null)
case $AUTOREBOOT in ''|*[!0-9]*) AUTOREBOOT=150 ;; esac
(
	$BB sleep "$AUTOREBOOT"
	echo "CALLIE-AUTOREBOOT after ${AUTOREBOOT}s (sysrq b)" >/dev/kmsg 2>/dev/null
	/bin/ckpt 45 "$AUTOREBOOT" >/dev/null 2>&1
	echo 1 >/proc/sys/kernel/sysrq 2>/dev/null
	echo b >/proc/sysrq-trigger
	$BB reboot -f
) &
kmsg "CALLIE-AUTOREBOOT armed ${AUTOREBOOT}s"

# Publish the PID-1 proof (kmsg, USB report, retained ckpt 39/41) and wait
# HDMI_DELAY s before touching DRM, so a display-driver fault cannot hide it.
verify_pass
verify_to_kmsg
HDMI_DELAY=$($BB cat /etc/hdmi-delay 2>/dev/null)
case $HDMI_DELAY in ''|*[!0-9]*) HDMI_DELAY=15 ;; esac
kmsg "CALLIE-HDMI delaying ${HDMI_DELAY}s before DRM"
for attempt in $($BB seq 1 "$HDMI_DELAY"); do
	$BB sleep 1
	heartbeat_if_due
done

# --------------------------------------------------------------------------
# HDMI
# --------------------------------------------------------------------------
for attempt in $($BB seq 1 45); do
	test -c /dev/dri/card0 && break
	$BB mdev -s 2>/dev/null || true
	$BB sleep 1
	heartbeat_if_due
done

start_hdmi()
{
	if test "$1" = callie-hdmi-card; then
		/bin/callie-hdmi-card /run/hdmi.txt >>/dev/kmsg 2>&1 &
	else
		/openvega-kms >>/dev/kmsg 2>&1 &
	fi
	HDMI_PID=$!
	HDMI_PROG=$1
	ckpt 38 "$HDMI_PID"
}

if test -c /dev/dri/card0; then
	if test -x /bin/callie-hdmi-card; then
		start_hdmi callie-hdmi-card
	else
		start_hdmi openvega-kms
	fi
	$BB sleep 3
	if $BB kill -0 "$HDMI_PID" 2>/dev/null; then
		echo 'OPENVEGA-CUSTOM-HDMI-LAUNCHED' >/dev/kmsg 2>/dev/null || true
		kmsg "CALLIE-HDMI-LAUNCHED prog=$HDMI_PROG pid=$HDMI_PID"
	elif test "$HDMI_PROG" = callie-hdmi-card; then
		kmsg 'CALLIE-HDMI-CARD-FAILED fallback=openvega-kms'
		start_hdmi openvega-kms
		$BB sleep 3
		if $BB kill -0 "$HDMI_PID" 2>/dev/null; then
			echo 'OPENVEGA-CUSTOM-HDMI-LAUNCHED' >/dev/kmsg 2>/dev/null || true
		else
			echo 'OPENVEGA-CUSTOM-HDMI-FAILED' >/dev/kmsg 2>/dev/null || true
		fi
	else
		echo 'OPENVEGA-CUSTOM-HDMI-FAILED' >/dev/kmsg 2>/dev/null || true
	fi
else
	echo 'OPENVEGA-CUSTOM-HDMI-NO-CARD0' >/dev/kmsg 2>/dev/null || true
	ckpt 38 0
fi

# Display unblack: stock shutdown (disp_pmx_suspend) leaves
# the mixer black pattern on, and only the TEE can clear it. cmu.ko calls the
# vendor HAL (disp_mix_hal_set_black_pattern(0) -> mix_sec_set_fix_value) once
# the HDMI program has modeset. Needs our kernel + optee-enabled DTB; on a
# kernel without OP-TEE the call just fails.
if test -f /lib/callie/cmu.ko; then
	$BB sleep 2
	$BB insmod /lib/callie/cmu.ko >/dev/null 2>&1
	kmsg "CALLIE-HDMI-UNBLACK mixer black pattern off requested"
	ckpt 46 1
fi

# --------------------------------------------------------------------------
# Verification checkpoint and heartbeat
# --------------------------------------------------------------------------
verify_pass
verify_to_kmsg

while true; do
	read -r NOW _ </proc/uptime
	NOW=${NOW%%.*}
	case $NOW in ''|*[!0-9]*) NOW=$NEXT_HB ;; esac
	if test "$NEXT_HB" -gt "$NOW"; then
		$BB sleep $((NEXT_HB - NOW))
	fi
	heartbeat
done
