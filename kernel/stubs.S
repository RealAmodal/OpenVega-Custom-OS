/* SPDX-License-Identifier: GPL-2.0-only */
@ v3 retained checkpoints. Linked at kwdt_thread (0xc08eec58, 0xba4 bytes):
@ the vendor kicker thread is parked (never kicks) and its body holds these stubs.
@ Retained page phys 0x594ff000 (minirdump no-map; survives warm/watchdog reset):
@ +0x24 initcall entries  +0x28 initcall returns  +0x2c fn being entered
@ +0x30 'CKP3' +0x34 installer CNTVCT lo +0x38 last id +0x3c/+0x40 id masks
@ +0x44 last returned fn +0x48 its ret +0x4c entry ts +0x50 return ts
@ +0x100 + 8*id : {CNTVCT lo, value}  ids 0..63 (32..63 = userspace via reboot hook)
	.syntax unified
	.arm
	.text
	.global	kwdt_entry
kwdt_entry:				@ replaces kwdt_thread: park forever, never kick
	push	{r4, lr}
	mov	r0, #24
	mov	r1, #0
	bl	ckpt_rec
1:	mvn	r0, #0x80000000		@ MAX_SCHEDULE_TIMEOUT
	bl	schedule_timeout_interruptible
	b	1b

	.align	2
ckpt_va:
	.word	0

@ ckpt_rec(r0=id, r1=value): leaf, no sleeping, clobbers r0-r3 ip
	.global	ckpt_rec
ckpt_rec:
	ldr	r2, ckpt_va
	cmp	r2, #0
	bxeq	lr
	cmp	r0, #64
	bxhs	lr
	str	r0, [r2, #0x38]
	add	r2, r2, r0, lsl #3
	str	r1, [r2, #0x104]
	mrrc	p15, 1, r1, r3, c14
	str	r1, [r2, #0x100]
	sub	r2, r2, r0, lsl #3
	and	r3, r0, #31
	mov	r1, #1
	lsl	r1, r1, r3
	cmp	r0, #32
	ldrlo	r3, [r2, #0x3c]
	orrlo	r3, r3, r1
	strlo	r3, [r2, #0x3c]
	ldrhs	r3, [r2, #0x40]
	orrhs	r3, r3, r1
	strhs	r3, [r2, #0x40]
	dsb	sy
	bx	lr

@ ckpt_map: process context only. returns r0 = va or 0. clobbers r0-r3 ip
	.global	ckpt_map
ckpt_map:
	ldr	r0, ckpt_va
	cmp	r0, #0
	bxne	lr
	push	{r4, lr}
	movw	r0, #0xf000
	movt	r0, #0x594f
	mov	r1, #0x1000
	bl	ioremap
	subs	r4, r0, #0
	beq	2f
	adr	r1, ckpt_va
	str	r4, [r1]
	dsb	sy
	mov	r1, r4
	mov	r0, #0
	bl	ckpt_rec
	mov	r0, r4
2:	pop	{r4, pc}

@ ckpt_rec_s(r0=id, r1=value): may sleep (maps on first use)
ckpt_rec_s:
	push	{r4, r5, r6, lr}
	mov	r4, r0
	mov	r5, r1
	bl	ckpt_map
	mov	r0, r4
	mov	r1, r5
	pop	{r4, r5, r6, lr}
	b	ckpt_rec

@ replaces "blx r6" in do_one_initcall (r6 = initcall fn)
	.global	stub_initcall
stub_initcall:
	push	{r4, r5, r6, lr}
	bl	ckpt_map
	cmp	r0, #0
	beq	1f
	ldr	r1, [r0, #0x24]
	add	r1, r1, #1
	str	r1, [r0, #0x24]
	str	r6, [r0, #0x2c]
	mrrc	p15, 1, r2, r3, c14
	str	r2, [r0, #0x4c]
	dsb	sy
1:	blx	r6
	mov	r5, r0
	ldr	r0, ckpt_va
	cmp	r0, #0
	beq	2f
	ldr	r1, [r0, #0x28]
	add	r1, r1, #1
	str	r1, [r0, #0x28]
	str	r6, [r0, #0x44]
	str	r5, [r0, #0x48]
	mrrc	p15, 1, r2, r3, c14
	str	r2, [r0, #0x50]
	dsb	sy
2:	mov	r0, r5
	pop	{r4, r5, r6, pc}

	.macro PRE id, target
	.global	pre_\id
pre_\id:
	push	{r0, r1, r2, r3, ip, lr}
	mov	r1, r0
	mov	r0, #\id
	bl	ckpt_rec_s
	pop	{r0, r1, r2, r3, ip, lr}
	b	\target
	.endm

	.macro CALLREC id, target
	.global	call_\id
call_\id:
	push	{r4, lr}
	push	{r0, r1, r2, r3}
	mov	r1, r0
	mov	r0, #\id
	bl	ckpt_rec_s
	pop	{r0, r1, r2, r3}
	bl	\target
	mov	r4, r0
	mov	r1, r0
	mov	r0, #(\id + 1)
	bl	ckpt_rec_s
	mov	r0, r4
	pop	{r4, pc}
	.endm

	PRE	1, kfree
	PRE	2, wait_for_initramfs
	PRE	3, console_on_rootfs
	CALLREC	4, init_eaccess
	PRE	6, prepare_namespace
	PRE	7, integrity_load_keys
	PRE	8, wait_for_completion
	PRE	9, kernel_init_freeable
	PRE	10, async_synchronize_full
	PRE	11, free_initmem
	PRE	12, rcu_barrier
	PRE	13, mark_rodata_ro
	PRE	14, rcu_end_inkernel_boot
	PRE	15, do_sysctl_args
	CALLREC	16, run_init_process
	CALLREC	18, run_init_process

@ panic entry (first insn "push {r0-r3}" displaced): ids 20 fmt, 21 caller, 25 arg1
	.global	stub_panic
stub_panic:
	push	{r0, r1, r2, r3, ip, lr}
	mov	r0, #25
	bl	ckpt_rec
	ldr	r1, [sp]
	mov	r0, #20
	bl	ckpt_rec
	ldr	r1, [sp, #20]
	mov	r0, #21
	bl	ckpt_rec
	pop	{r0, r1, r2, r3, ip, lr}
	push	{r0, r1, r2, r3}
	b	panic_cont

@ sys_reboot (was "b __do_sys_reboot"). magic2 'CALL' records user id r2 (32..63) value r3
	.global	stub_reboot
stub_reboot:
	push	{r0, r1, r2, r3, ip, lr}
	movw	ip, #0x4c4c
	movt	ip, #0x4341
	cmp	r1, ip
	bne	1f
	cmp	r2, #32
	blo	2f
	cmp	r2, #63
	bhi	2f
	mov	r0, r2
	mov	r1, r3
	bl	ckpt_rec
	b	2f
1:	mov	r1, r2
	mov	r0, #22
	bl	ckpt_rec
2:	pop	{r0, r1, r2, r3, ip, lr}
	b	__do_sys_reboot

@ watchdog_worker_should_ping: unchanged while userspace holds /dev/watchdog or
@ for the first DEADLINE_J jiffies; afterwards the kernel boot pinger stops, so
@ a stalled boot is reset by the hardware watchdog ~31 s later.
	.global	stub_should_ping
stub_should_ping:
	ldr	r2, [r0, #0x21c]
	cmp	r2, #0
	beq	3f
	ldr	r3, [r2, #0x60]
	tst	r3, #1
	movne	r0, #1
	bxne	lr
	movw	r3, #0x3d40
	movt	r3, #0xc110		@ jiffies_64 lo
	ldr	r3, [r3]
	movw	ip, #0x8ad0
	movt	ip, #0xffff		@ INITIAL_JIFFIES (HZ=100)
	sub	r3, r3, ip
	movw	ip, #DEADLINE_J
	cmp	r3, ip
	blo	should_ping_cont
	@ Deadline passed and userspace never took /dev/watchdog: some vendor path
	@ may still kick the hardware, so reset actively instead of waiting.
	push	{r4, lr}
	mov	r1, r3
	mov	r0, #23
	bl	ckpt_rec
	bl	emergency_restart
	pop	{r4, lr}
3:	mov	r0, #0
	bx	lr

@ Function wrappers (first insn must be "push {..., lr}", displaced into a
@ trampoline): id = entry (value = caller), id+1 = return (value = r0).
	.macro WRAP id, func, displaced
	.global	wrap_\id
wrap_\id:
	push	{r4, lr}
	push	{r0, r1, r2, r3}
	mov	r1, lr
	mov	r0, #\id
	bl	ckpt_rec
	pop	{r0, r1, r2, r3}
	bl	tramp_\id
	push	{r0, r1}
	mov	r1, r0
	mov	r0, #(\id + 1)
	bl	ckpt_rec
	pop	{r0, r1}
	pop	{r4, pc}
tramp_\id:
	.word	\displaced
	b	\func + 4
	.endm

	WRAP	26, msdc_reset_hw_sdio, 0xe92d4010
	WRAP	28, msdc_drv_probe_sdio, 0xe92d47f0
	WRAP	30, msdc_reset_hw_msdc, 0xe92d4010


@ Crash-path entry hooks (record, re-execute displaced push, continue).
@ die(str, regs, err): 56 regs->pc, 57 regs->lr, 58 err, 62 str
	.global	hook_die
hook_die:
	push	{r0, r1, r2, r3, ip, lr}
	ldr	r1, [r1, #0x3c]
	mov	r0, #56
	bl	ckpt_rec
	ldr	r1, [sp, #4]
	ldr	r1, [r1, #0x38]
	mov	r0, #57
	bl	ckpt_rec
	ldr	r1, [sp, #8]
	mov	r0, #58
	bl	ckpt_rec
	ldr	r1, [sp]
	mov	r0, #62
	bl	ckpt_rec
	pop	{r0, r1, r2, r3, ip, lr}
	.word	0xe92d4ff0
	b	die + 4

@ mrdump_common_die: 59 = r0, 63 = caller
	.global	hook_mrdump
hook_mrdump:
	push	{r0, r1, r2, r3, ip, lr}
	mov	r1, r0
	mov	r0, #59
	bl	ckpt_rec
	ldr	r1, [sp, #20]
	mov	r0, #63
	bl	ckpt_rec
	pop	{r0, r1, r2, r3, ip, lr}
	.word	0xe92d4ff0
	b	mrdump_common_die + 4

@ emergency_restart: 60 = caller ; machine_restart: 61 = caller
	.global	hook_emerg
hook_emerg:
	push	{r0, r1, r2, r3, ip, lr}
	mov	r1, lr
	mov	r0, #60
	bl	ckpt_rec
	pop	{r0, r1, r2, r3, ip, lr}
	.word	0xe92d4010
	b	emergency_restart + 4

	.global	hook_mrestart
hook_mrestart:
	push	{r0, r1, r2, r3, ip, lr}
	mov	r1, lr
	mov	r0, #61
	bl	ckpt_rec
	pop	{r0, r1, r2, r3, ip, lr}
	.word	0xe92d41f0
	b	machine_restart + 4

	.global	stub_end
stub_end:
