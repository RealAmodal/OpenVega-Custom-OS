/* SPDX-License-Identifier: GPL-3.0-only */
/*
 * stage0.S - Callie custom PID 1 (installed as /init) and checkpoint CLI
 * (installed as /bin/ckpt -> /init).
 *
 * ARM (A32) mode, Linux EABI syscalls, no libc, no relocations.
 *
 * Checkpoint ABI (instrumented 6.1.25 kernel, sys_reboot hook):
 *     reboot(0xfee1dead, 0x43414c4c 'CALL', id, value), 32 <= id <= 55
 * records {CNTVCT_lo, value} in a retained RAM page, then falls through to the
 * normal sys_reboot, which returns -EINVAL (magic2 is invalid).  Any kernel
 * without the hook simply returns -EINVAL.
 *
 * PID 1 path:
 *   1. getpid() is the very first instruction sequence (no memory access).
 *   2. checkpoint 32, value = pid (still no memory access: movw/movt only).
 *   3. console marker on fd 1 (harmless if no console is open).
 *   4. checkpoint 33, value = 0, immediately before
 *      execve("/bin/busybox", {"sh", "/init.sh", NULL}, envp).
 *   5. execve failure: checkpoint 54, value = execve return (-errno), print a
 *      marker, arm hardware-watchdog recovery (mount devtmpfs on /dev, open
 *      /dev/watchdog and never feed it, like the OpenVega feeder after its
 *      90 s), then sleep forever with nanosleep (PID 1 must never exit).
 *
 * CLI path (pid != 1):  ckpt <id> <value>
 *   id and value: decimal, negative decimal, or 0x/0X hex (32-bit).
 *   Exit 0 when reboot() returns 0 or -EINVAL (the expected result), 1 on any
 *   other error (printed to stderr), 2 on usage error.
 */

	.syntax unified
	.arm
	.arch	armv7-a

#define NR_exit_group	248
#define NR_write	4
#define NR_open		5
#define NR_mount	21
#define NR_execve	11
#define NR_getpid	20
#define NR_pause	29
#define NR_reboot	88
#define NR_nanosleep	162

#define EINVAL		22
#define ENOSYS		38

#define CKPT_ID_MIN	32
#define CKPT_ID_MAX	55

/* r0 = 0xfee1dead, r1 = 'CALL' without any data access. */
.macro	load_magic
	movw	r0, #0xdead
	movt	r0, #0xfee1
	movw	r1, #0x4c4c
	movt	r1, #0x4341
.endm

	.text
	.global	_start
	.type	_start, %function
_start:
	/* 1. getpid() before touching anything else. */
	mov	r7, #NR_getpid
	svc	#0
	cmp	r0, #1
	bne	cli

	/* 2. PID 1: checkpoint 32, value = pid. */
	mov	r3, r0
	mov	r2, #32
	load_magic
	mov	r7, #NR_reboot
	svc	#0

	/* 3. Console marker (fd 1 = /dev/console when the kernel opened it). */
	mov	r0, #1
	ldr	r1, =msg_stage0
	mov	r2, #(msg_stage0_end - msg_stage0)
	mov	r7, #NR_write
	svc	#0

	/* envp = sp + 4 * (argc + 2) */
	ldr	r4, [sp]
	add	r4, r4, #2
	add	r4, sp, r4, lsl #2

	/* 4. Checkpoint 33, value = 0, right before execve. */
	mov	r3, #0
	mov	r2, #33
	load_magic
	mov	r7, #NR_reboot
	svc	#0

	ldr	r0, =path_busybox
	ldr	r1, =exec_argv
	mov	r2, r4
	mov	r7, #NR_execve
	svc	#0

	/* 5. execve returned: r0 = -errno.  Checkpoint 54, value = -errno. */
	mov	r8, r0
	mov	r3, r8
	mov	r2, #54
	load_magic
	mov	r7, #NR_reboot
	svc	#0

	mov	r0, #1
	ldr	r1, =msg_execfail
	mov	r2, #(msg_execfail_end - msg_execfail)
	mov	r7, #NR_write
	svc	#0
	rsb	r0, r8, #0		/* errno (positive) */
	mov	r1, #1
	bl	print_u32_nl

	/* Arm the hardware watchdog and never feed it: automatic recovery. */
	ldr	r0, =str_devtmpfs
	ldr	r1, =str_dev
	ldr	r2, =str_devtmpfs
	mov	r3, #0
	mov	r4, #0
	mov	r7, #NR_mount
	svc	#0
	ldr	r0, =str_watchdog
	mov	r1, #1			/* O_WRONLY */
	mov	r2, #0
	mov	r7, #NR_open
	svc	#0
	mov	r8, r0
	cmp	r8, #0
	blt	1f
	mov	r0, #1
	ldr	r1, =msg_wdt_armed
	mov	r2, #(msg_wdt_armed_end - msg_wdt_armed)
	mov	r7, #NR_write
	svc	#0
	mov	r0, r8
	b	2f
1:
	mov	r0, #1
	ldr	r1, =msg_wdt_fail
	mov	r2, #(msg_wdt_fail_end - msg_wdt_fail)
	mov	r7, #NR_write
	svc	#0
	rsb	r0, r8, #0
2:
	mov	r1, #1
	bl	print_u32_nl

hang:
	ldr	r0, =ts_sleep
	mov	r1, #0
	mov	r7, #NR_nanosleep
	svc	#0
	cmn	r0, #ENOSYS
	bne	hang
	mov	r7, #NR_pause		/* no nanosleep: block in pause() */
	svc	#0
	b	hang

/* ---------------------------------------------------------------- CLI --- */
cli:
	mov	r10, sp
	ldr	r0, [r10]		/* argc */
	cmp	r0, #3
	bne	usage

	ldr	r0, [r10, #8]		/* argv[1] = id */
	bl	parse_num
	cmp	r1, #0
	beq	usage
	cmp	r0, #CKPT_ID_MIN
	blo	usage
	cmp	r0, #CKPT_ID_MAX
	bhi	usage
	mov	r8, r0

	ldr	r0, [r10, #12]		/* argv[2] = value */
	bl	parse_num
	cmp	r1, #0
	beq	usage
	mov	r9, r0

	mov	r3, r9
	mov	r2, r8
	load_magic
	mov	r7, #NR_reboot
	svc	#0

	cmp	r0, #0
	beq	exit0
	cmn	r0, #EINVAL
	beq	exit0

	/* Unexpected result: "ckpt: reboot() failed errno=<n>\n", exit 1. */
	mov	r8, r0
	mov	r0, #2
	ldr	r1, =msg_rebootfail
	mov	r2, #(msg_rebootfail_end - msg_rebootfail)
	mov	r7, #NR_write
	svc	#0
	rsb	r0, r8, #0
	mov	r1, #2
	bl	print_u32_nl
	mov	r0, #1
	b	do_exit

usage:
	mov	r0, #2
	ldr	r1, =msg_usage
	mov	r2, #(msg_usage_end - msg_usage)
	mov	r7, #NR_write
	svc	#0
	mov	r0, #2
	b	do_exit

exit0:
	mov	r0, #0
do_exit:
	mov	r7, #NR_exit_group
	svc	#0
	b	do_exit

/*
 * parse_num: r0 = NUL-terminated string.
 * Returns r0 = 32-bit value, r1 = 1 on success / 0 on error.
 * Accepts: [0-9]+ (<= 4294967295), -[0-9]+ (>= -2147483648),
 *          0x[0-9a-fA-F]{1,8} or 0X...
 * Clobbers r2-r6, r12.  Leaf function.
 */
parse_num:
	cmp	r0, #0
	beq	.Lbad
	mov	r12, #0			/* negative flag */
	ldrb	r2, [r0]
	cmp	r2, #'-'
	moveq	r12, #1
	addeq	r0, r0, #1
	ldrb	r2, [r0]
	cmp	r2, #'0'
	bne	.Ldec
	ldrb	r3, [r0, #1]
	orr	r3, r3, #0x20
	cmp	r3, #'x'
	bne	.Ldec
	cmp	r12, #0			/* "-0x..." is rejected */
	bne	.Lbad
	add	r0, r0, #2
	mov	r1, #0			/* accumulator */
	mov	r3, #0			/* digit count */
.Lhex_loop:
	ldrb	r2, [r0], #1
	cmp	r2, #0
	beq	.Lhex_end
	cmp	r2, #'0'
	blo	.Lbad
	cmp	r2, #'9'
	subls	r2, r2, #'0'
	bls	.Lhex_add
	orr	r2, r2, #0x20
	cmp	r2, #'a'
	blo	.Lbad
	cmp	r2, #'f'
	bhi	.Lbad
	sub	r2, r2, #('a' - 10)
.Lhex_add:
	add	r3, r3, #1
	cmp	r3, #8
	bhi	.Lbad
	orr	r1, r2, r1, lsl #4
	b	.Lhex_loop
.Lhex_end:
	cmp	r3, #0
	beq	.Lbad
	mov	r0, r1
	mov	r1, #1
	bx	lr

.Ldec:
	mov	r1, #0			/* accumulator */
	mov	r3, #0			/* digit count */
	mov	r5, #10
.Ldec_loop:
	ldrb	r2, [r0], #1
	cmp	r2, #0
	beq	.Ldec_end
	sub	r2, r2, #'0'
	cmp	r2, #9
	bhi	.Lbad			/* unsigned: also rejects < '0' */
	add	r3, r3, #1
	umull	r4, r6, r1, r5		/* r6:r4 = acc * 10 */
	cmp	r6, #0
	bne	.Lbad
	adds	r1, r4, r2
	bcs	.Lbad
	b	.Ldec_loop
.Ldec_end:
	cmp	r3, #0
	beq	.Lbad
	cmp	r12, #0
	beq	.Lok
	cmp	r1, #0x80000000
	bhi	.Lbad
	rsb	r1, r1, #0
.Lok:
	mov	r0, r1
	mov	r1, #1
	bx	lr
.Lbad:
	mov	r0, #0
	mov	r1, #0
	bx	lr

/*
 * print_u32_nl: write r0 as unsigned decimal plus '\n' to fd r1.
 * Uses a 16-byte stack buffer.  Clobbers r0-r7, r12.
 */
print_u32_nl:
	sub	sp, sp, #16
	mov	r6, r1			/* fd */
	add	r2, sp, #16		/* end of buffer */
	mov	r3, #'\n'
	strb	r3, [r2, #-1]!
	movw	r4, #0xcccd
	movt	r4, #0xcccc		/* 0xcccccccd: divide by 10 */
1:
	umull	r12, r3, r0, r4
	lsr	r3, r3, #3		/* q = r0 / 10 */
	add	r12, r3, r3, lsl #2	/* q * 5 */
	sub	r12, r0, r12, lsl #1	/* r0 - q * 10 */
	add	r12, r12, #'0'
	strb	r12, [r2, #-1]!
	movs	r0, r3
	bne	1b
	mov	r1, r2
	add	r2, sp, #16
	sub	r2, r2, r1
	mov	r0, r6
	mov	r7, #NR_write
	svc	#0
	add	sp, sp, #16
	bx	lr

	.ltorg

	.section .rodata
	.balign	4
exec_argv:
	.word	arg_sh, arg_init_sh, 0
ts_sleep:
	.word	3600, 0			/* struct old_timespec32 */
path_busybox:
	.asciz	"/bin/busybox"
arg_sh:
	.asciz	"sh"
arg_init_sh:
	.asciz	"/init.sh"
msg_stage0:
	.ascii	"CALLIE-STAGE0 pid=1 ckpt32=pid ckpt33=0 exec /bin/busybox sh /init.sh\n"
msg_stage0_end:
msg_execfail:
	.ascii	"CALLIE-STAGE0 execve(/bin/busybox sh /init.sh) FAILED ckpt54 errno="
msg_execfail_end:
str_devtmpfs:
	.asciz	"devtmpfs"
str_dev:
	.asciz	"/dev"
str_watchdog:
	.asciz	"/dev/watchdog"
msg_wdt_armed:
	.ascii	"CALLIE-STAGE0 watchdog armed, not fed (hardware reset expected) fd="
msg_wdt_armed_end:
msg_wdt_fail:
	.ascii	"CALLIE-STAGE0 watchdog open failed errno="
msg_wdt_fail_end:
msg_rebootfail:
	.ascii	"ckpt: reboot() checkpoint failed errno="
msg_rebootfail_end:
msg_usage:
	.ascii	"usage: ckpt <id 32..55> <value>   (decimal, -decimal or 0x hex)\n"
msg_usage_end:

	.section .note.GNU-stack, "", %progbits
