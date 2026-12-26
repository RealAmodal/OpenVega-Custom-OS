/* SPDX-License-Identifier: GPL-2.0-only */
@ Decompressor tail installer (replaces __enter_kernel's "mov pc, r4" via a branch
@ at zImage 0x92c). Runs once per boot with MMU and D-cache off. It only
@ initialises the retained page; all kernel changes are in the compressed Image.
	.syntax unified
	.arm
	.text
	.global	_start
_start:
	movw	r3, #0xf000
	movt	r3, #0x594f
	mov	r5, #RUN_STAGE
	str	r5, [r3, #8]
	add	r5, r3, #0x24
	add	r6, r3, #0x300
	mov	r9, #0
1:	str	r9, [r5], #4
	cmp	r5, r6
	blo	1b
	movw	r5, #0x5033
	movt	r5, #0x434b		@ 'CKP3'
	str	r5, [r3, #0x30]
	mrrc	p15, 1, r5, r6, c14	@ CNTVCT
	str	r5, [r3, #0x34]
	mrc	p15, 0, r5, c14, c0, 0	@ CNTFRQ
	str	r5, [r3, #0x5c]
	dsb	sy
	mov	r0, #0
	mov	r1, r7
	mov	r2, r8
	mov	pc, r4
