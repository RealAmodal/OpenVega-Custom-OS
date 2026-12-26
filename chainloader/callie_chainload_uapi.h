/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef CALLIE_CHAINLOAD_UAPI_H
#define CALLIE_CHAINLOAD_UAPI_H

#include <linux/ioctl.h>
#include <linux/types.h>

#define CALLIE_CHAINLOAD_DEVICE "/dev/callie-chainload"
#define CALLIE_CHAINLOAD_MAGIC 0x43484c44U

enum callie_segment_kind {
	CALLIE_SEGMENT_KERNEL = 0,
	CALLIE_SEGMENT_FDT = 1,
	CALLIE_SEGMENT_INITRD = 2,
	CALLIE_SEGMENT_COUNT = 3,
};

struct callie_chainload_setup {
	__u32 magic;
	__u32 kernel_size;
	__u32 fdt_size;
	__u32 initrd_size;
	__u32 kernel_restart_prepare;
	__u32 migrate_to_reboot_cpu;
	__u32 cpu_hotplug_enable;
	__u32 machine_shutdown;
	__u32 soft_restart;
};

struct callie_chainload_write {
	__u32 kind;
	__u32 offset;
	__u32 length;
	__u32 reserved;
	__u64 user_pointer;
};

struct callie_chainload_status {
	__u32 magic;
	__u32 prepared;
	__u32 sizes[CALLIE_SEGMENT_COUNT];
	__u32 written[CALLIE_SEGMENT_COUNT];
	__u32 fnv1a[CALLIE_SEGMENT_COUNT];
	__u32 pages[CALLIE_SEGMENT_COUNT];
	__u32 relocation_pages;
	__u32 control_physical;
};

#define CALLIE_IOC_TYPE 0xc7
#define CALLIE_IOC_SETUP _IOW(CALLIE_IOC_TYPE, 0x01, struct callie_chainload_setup)
#define CALLIE_IOC_WRITE _IOW(CALLIE_IOC_TYPE, 0x02, struct callie_chainload_write)
#define CALLIE_IOC_PREPARE _IO(CALLIE_IOC_TYPE, 0x03)
#define CALLIE_IOC_STATUS _IOR(CALLIE_IOC_TYPE, 0x04, struct callie_chainload_status)
#define CALLIE_IOC_EXECUTE _IOW(CALLIE_IOC_TYPE, 0x05, __u32)
#define CALLIE_IOC_RESET _IO(CALLIE_IOC_TYPE, 0x06)

#endif
