/* SPDX-License-Identifier: GPL-2.0-only */

#include <linux/linkage.h>

	.syntax unified
	.arm
	.text
	.align 3

	.global callie_relocate_start
	.global callie_relocate_end

callie_relocate_start:
	adr	r7, callie_relocate_end
	ldr	r0, [r7, #0]		/* first relocation-list page */
	ldr	r1, [r7, #4]		/* zImage entry */

0:	ldr	r3, [r0], #4
	tst	r3, #1			/* destination */
	beq	1f
	bic	r4, r3, #1
	b	0b

1:	tst	r3, #2			/* indirection page */
	beq	2f
	bic	r0, r3, #2
	b	0b

2:	tst	r3, #4			/* complete */
	bne	4f
	tst	r3, #8			/* source page */
	beq	0b
	bic	r3, r3, #8
	mov	r6, #1024

3:	ldr	r5, [r3], #4
	str	r5, [r4], #4
	subs	r6, r6, #1
	bne	3b
	b	0b

4:	mov	lr, r1
	mov	r0, #0
	ldr	r1, [r7, #8]		/* DT-only machine type */
	ldr	r2, [r7, #12]		/* FDT physical address */
	bx	lr

	.align 3
callie_relocate_end:
