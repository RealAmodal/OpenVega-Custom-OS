// SPDX-License-Identifier: GPL-2.0
/*
 * Turn the display mixer "black pattern" off via the vendor HAL:
 * disp_mix_hal_set_black_pattern(0) -> mix_sec_set_fix_value(0, 0) -> TEE.
 * Stock shutdown (disp_pmx_suspend) leaves it on. Fixed addresses.
 * on=1 turns it back on. Init returns -ENODEV so nothing stays loaded.
 */
#include <linux/module.h>

static int on;
module_param(on, int, 0);

#define SET_BLACK_PATTERN ((int (*)(int))0xc090d118UL)
#define MIX_SEC_STATUS    ((void (*)(void))0xc09132d0UL)
#define MIX_SEC_SET_FIX   ((int (*)(unsigned int, unsigned int))0xc0913330UL)

static int __init cmu_init(void)
{
	int r;

	MIX_SEC_STATUS();
	r = MIX_SEC_SET_FIX(on ? 15 : 0, on ? 0xff048080 : 0);
	pr_info("CALLIE-MU mix_sec_set_fix_value(%s) = %d\n", on ? "on" : "off", r);
	r = SET_BLACK_PATTERN(on);
	pr_info("CALLIE-MU set_black_pattern(%d) = %d\n", on, r);
	return -ENODEV;
}
module_init(cmu_init);
MODULE_LICENSE("GPL");
