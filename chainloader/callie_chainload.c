// SPDX-License-Identifier: GPL-2.0-only

#include <linux/fs.h>
#include <linux/highmem.h>
#include <linux/miscdevice.h>
#include <linux/mm.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/slab.h>
#include <linux/uaccess.h>

#include "callie_chainload_uapi.h"

#define CALLIE_KERNEL_DEST 0x40080000U
#define CALLIE_FDT_DEST 0x46000000U
#define CALLIE_INITRD_DEST 0x62000000U

#define CALLIE_KERNEL_LIMIT (64U * 1024U * 1024U)
#define CALLIE_FDT_LIMIT (2U * 1024U * 1024U)
#define CALLIE_INITRD_LIMIT (128U * 1024U * 1024U)

#define CALLIE_DESTINATION 0x1U
#define CALLIE_INDIRECTION 0x2U
#define CALLIE_DONE 0x4U
#define CALLIE_SOURCE 0x8U
#define CALLIE_LIST_ENTRIES (PAGE_SIZE / sizeof(u32))

extern char callie_relocate_start[];
extern char callie_relocate_end[];

struct callie_segment {
	u32 destination;
	u32 size;
	u32 written;
	u32 nr_pages;
	struct page **pages;
};

struct callie_state {
	struct callie_segment segment[CALLIE_SEGMENT_COUNT];
	struct page **rejected_pages;
	u32 nr_rejected_pages;
	u32 rejected_capacity;
	struct page **list_pages;
	u32 nr_list_pages;
	struct page *control_page;
	struct callie_chainload_setup setup;
	bool prepared;
};

struct callie_relocate_data {
	u32 page_list;
	u32 start;
	u32 machine_type;
	u32 fdt;
};

static DEFINE_MUTEX(callie_lock);
static struct callie_state callie;

static const u32 callie_destinations[CALLIE_SEGMENT_COUNT] = {
	CALLIE_KERNEL_DEST,
	CALLIE_FDT_DEST,
	CALLIE_INITRD_DEST,
};

static const u32 callie_limits[CALLIE_SEGMENT_COUNT] = {
	CALLIE_KERNEL_LIMIT,
	CALLIE_FDT_LIMIT,
	CALLIE_INITRD_LIMIT,
};

static bool callie_page_overlaps_destination(phys_addr_t physical)
{
	u32 kind;

	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		phys_addr_t start = callie_destinations[kind];
		phys_addr_t end = start + PAGE_ALIGN(callie.segment[kind].size);

		if (callie.segment[kind].size && physical >= start && physical < end)
			return true;
	}
	return false;
}

static struct page *callie_alloc_safe_page(gfp_t flags)
{
	struct page *page;

	for (;;) {
		page = alloc_page(flags | __GFP_ZERO);
		if (!page)
			return NULL;
		if (!callie_page_overlaps_destination(page_to_phys(page)))
			return page;
		if (callie.nr_rejected_pages >= callie.rejected_capacity) {
			__free_page(page);
			return NULL;
		}
		callie.rejected_pages[callie.nr_rejected_pages++] = page;
	}
}

static void callie_free_state(void)
{
	u32 kind;
	u32 index;

	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		for (index = 0; index < callie.segment[kind].nr_pages; index++)
			if (callie.segment[kind].pages && callie.segment[kind].pages[index])
				__free_page(callie.segment[kind].pages[index]);
		kfree(callie.segment[kind].pages);
	}
	for (index = 0; index < callie.nr_rejected_pages; index++)
		if (callie.rejected_pages && callie.rejected_pages[index])
			__free_page(callie.rejected_pages[index]);
	kfree(callie.rejected_pages);
	for (index = 0; index < callie.nr_list_pages; index++)
		if (callie.list_pages && callie.list_pages[index])
			__free_page(callie.list_pages[index]);
	kfree(callie.list_pages);
	if (callie.control_page)
		__free_page(callie.control_page);
	memset(&callie, 0, sizeof(callie));
}

static int callie_validate_setup(const struct callie_chainload_setup *setup)
{
	u32 functions[] = {
		setup->kernel_restart_prepare,
		setup->migrate_to_reboot_cpu,
		setup->cpu_hotplug_enable,
		setup->machine_shutdown,
		setup->soft_restart,
	};
	u32 sizes[] = {
		setup->kernel_size,
		setup->fdt_size,
		setup->initrd_size,
	};
	u32 index;

	if (setup->magic != CALLIE_CHAINLOAD_MAGIC)
		return -EINVAL;
	for (index = 0; index < CALLIE_SEGMENT_COUNT; index++)
		if (!sizes[index] || sizes[index] > callie_limits[index])
			return -E2BIG;
	if (CALLIE_KERNEL_DEST + PAGE_ALIGN(sizes[CALLIE_SEGMENT_KERNEL]) >
	    CALLIE_FDT_DEST)
		return -EOVERFLOW;
	if (functions[0] && (functions[0] < PAGE_OFFSET || (functions[0] & 3)))
		return -EINVAL;
	for (index = 1; index < ARRAY_SIZE(functions); index++)
		if (functions[index] < PAGE_OFFSET || (functions[index] & 3))
			return -EINVAL;
	return 0;
}

static int callie_allocate_segment(struct callie_segment *segment)
{
	u32 index;

	segment->nr_pages = DIV_ROUND_UP(segment->size, PAGE_SIZE);
	segment->pages = kcalloc(segment->nr_pages, sizeof(*segment->pages), GFP_KERNEL);
	if (!segment->pages)
		return -ENOMEM;
	for (index = 0; index < segment->nr_pages; index++) {
		segment->pages[index] = callie_alloc_safe_page(GFP_KERNEL);
		if (!segment->pages[index])
			return -ENOMEM;
	}
	return 0;
}

static int callie_setup(const struct callie_chainload_setup *setup)
{
	u32 sizes[CALLIE_SEGMENT_COUNT];
	u32 rejected_capacity = 0;
	u32 kind;
	int error;

	error = callie_validate_setup(setup);
	if (error)
		return error;

	callie_free_state();
	callie.setup = *setup;
	sizes[CALLIE_SEGMENT_KERNEL] = setup->kernel_size;
	sizes[CALLIE_SEGMENT_FDT] = setup->fdt_size;
	sizes[CALLIE_SEGMENT_INITRD] = setup->initrd_size;
	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		callie.segment[kind].destination = callie_destinations[kind];
		callie.segment[kind].size = sizes[kind];
		rejected_capacity += DIV_ROUND_UP(sizes[kind], PAGE_SIZE);
	}
	callie.rejected_pages = kcalloc(rejected_capacity,
					 sizeof(*callie.rejected_pages), GFP_KERNEL);
	if (!callie.rejected_pages) {
		callie_free_state();
		return -ENOMEM;
	}
	callie.rejected_capacity = rejected_capacity;
	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		error = callie_allocate_segment(&callie.segment[kind]);
		if (error) {
			callie_free_state();
			return error;
		}
	}
	callie.control_page = callie_alloc_safe_page(GFP_KERNEL);
	if (!callie.control_page) {
		callie_free_state();
		return -ENOMEM;
	}
	return 0;
}

static int callie_write_segment(const struct callie_chainload_write *request)
{
	struct callie_segment *segment;
	const char __user *source;
	u32 offset;
	u32 remaining;

	if (request->kind >= CALLIE_SEGMENT_COUNT || !request->length)
		return -EINVAL;
	segment = &callie.segment[request->kind];
	if (!segment->pages || request->offset != segment->written)
		return -EINVAL;
	if (request->length > segment->size - request->offset)
		return -EOVERFLOW;

	source = u64_to_user_ptr(request->user_pointer);
	offset = request->offset;
	remaining = request->length;
	while (remaining) {
		u32 page_index = offset >> PAGE_SHIFT;
		u32 page_offset = offset & (PAGE_SIZE - 1);
		u32 amount = min_t(u32, remaining, PAGE_SIZE - page_offset);
		void *mapping = kmap_local_page(segment->pages[page_index]);

		if (copy_from_user(mapping + page_offset, source, amount)) {
			kunmap_local(mapping);
			return -EFAULT;
		}
		kunmap_local(mapping);
		offset += amount;
		source += amount;
		remaining -= amount;
	}
	segment->written += request->length;
	callie.prepared = false;
	return 0;
}

static u32 callie_segment_hash(const struct callie_segment *segment)
{
	u32 hash = 2166136261U;
	u32 remaining = segment->size;
	u32 index;

	for (index = 0; index < segment->nr_pages && remaining; index++) {
		u32 amount = min_t(u32, remaining, PAGE_SIZE);
		u8 *mapping = kmap_local_page(segment->pages[index]);
		u32 byte;

		for (byte = 0; byte < amount; byte++) {
			hash ^= mapping[byte];
			hash *= 16777619U;
		}
		kunmap_local(mapping);
		remaining -= amount;
	}
	return hash;
}

static int callie_emit_entry(u32 entry, u32 *list_index, u32 *entry_index)
{
	u32 *mapping;

	if (*entry_index == CALLIE_LIST_ENTRIES - 1) {
		if (*list_index + 1 >= callie.nr_list_pages)
			return -EOVERFLOW;
		mapping = kmap_local_page(callie.list_pages[*list_index]);
		mapping[*entry_index] = (u32)page_to_phys(callie.list_pages[*list_index + 1]) |
			CALLIE_INDIRECTION;
		kunmap_local(mapping);
		(*list_index)++;
		*entry_index = 0;
	}
	mapping = kmap_local_page(callie.list_pages[*list_index]);
	mapping[*entry_index] = entry;
	kunmap_local(mapping);
	(*entry_index)++;
	return 0;
}

static int callie_prepare(void)
{
	u32 total_entries = 1;
	u32 list_index = 0;
	u32 entry_index = 0;
	u32 kind;
	u32 index;
	u32 code_size;
	void *control;
	struct callie_relocate_data *data;
	int error;

	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		if (callie.segment[kind].written != callie.segment[kind].size)
			return -ENODATA;
		total_entries += 1 + callie.segment[kind].nr_pages;
	}
	callie.nr_list_pages = DIV_ROUND_UP(total_entries, CALLIE_LIST_ENTRIES - 1);
	callie.list_pages = kcalloc(callie.nr_list_pages,
				    sizeof(*callie.list_pages), GFP_KERNEL);
	if (!callie.list_pages)
		return -ENOMEM;
	for (index = 0; index < callie.nr_list_pages; index++) {
		callie.list_pages[index] = callie_alloc_safe_page(GFP_KERNEL);
		if (!callie.list_pages[index])
			return -ENOMEM;
	}

	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		error = callie_emit_entry(callie.segment[kind].destination |
					  CALLIE_DESTINATION, &list_index, &entry_index);
		if (error)
			return error;
		for (index = 0; index < callie.segment[kind].nr_pages; index++) {
			error = callie_emit_entry((u32)page_to_phys(callie.segment[kind].pages[index]) |
						  CALLIE_SOURCE, &list_index, &entry_index);
			if (error)
				return error;
		}
	}
	error = callie_emit_entry(CALLIE_DONE, &list_index, &entry_index);
	if (error)
		return error;

	code_size = callie_relocate_end - callie_relocate_start;
	if (code_size + sizeof(*data) > PAGE_SIZE)
		return -E2BIG;
	control = kmap_local_page(callie.control_page);
	memcpy(control, callie_relocate_start, code_size);
	data = control + code_size;
	data->page_list = (u32)page_to_phys(callie.list_pages[0]);
	data->start = CALLIE_KERNEL_DEST;
	data->machine_type = ~0U;
	data->fdt = CALLIE_FDT_DEST;
	kunmap_local(control);
	callie.prepared = true;
	return 0;
}

static void callie_fill_status(struct callie_chainload_status *status)
{
	u32 kind;

	memset(status, 0, sizeof(*status));
	status->magic = CALLIE_CHAINLOAD_MAGIC;
	status->prepared = callie.prepared;
	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		status->sizes[kind] = callie.segment[kind].size;
		status->written[kind] = callie.segment[kind].written;
		status->pages[kind] = callie.segment[kind].nr_pages;
		if (callie.segment[kind].written == callie.segment[kind].size &&
		    callie.segment[kind].size)
			status->fnv1a[kind] = callie_segment_hash(&callie.segment[kind]);
	}
	status->relocation_pages = callie.nr_list_pages;
	if (callie.control_page)
		status->control_physical = (u32)page_to_phys(callie.control_page);
}

static __noreturn void callie_execute(void)
{
	typedef void (*callie_command_fn)(char *command);
	typedef void (*callie_void_fn)(void);
	typedef void (*callie_restart_fn)(unsigned long physical);
	unsigned long control_physical = page_to_phys(callie.control_page);

	pr_emerg("CALLIE-CHAINLOAD execute control=%pa\n", &control_physical);
	if (callie.setup.kernel_restart_prepare)
		((callie_command_fn)callie.setup.kernel_restart_prepare)("callie-chainload");
	else
		pr_emerg("CALLIE-CHAINLOAD VM-only path skips device shutdown\n");
	((callie_void_fn)callie.setup.migrate_to_reboot_cpu)();
	((callie_void_fn)callie.setup.cpu_hotplug_enable)();
	((callie_void_fn)callie.setup.machine_shutdown)();
	((callie_restart_fn)callie.setup.soft_restart)(control_physical);
	for (;;)
		cpu_relax();
}

static long callie_ioctl(struct file *file, unsigned int command, unsigned long argument)
{
	struct callie_chainload_setup setup;
	struct callie_chainload_write write;
	struct callie_chainload_status status;
	u32 arm;
	long result = 0;

	if (_IOC_TYPE(command) != CALLIE_IOC_TYPE)
		return -ENOTTY;
	mutex_lock(&callie_lock);
	switch (command) {
	case CALLIE_IOC_SETUP:
		if (copy_from_user(&setup, (void __user *)argument, sizeof(setup)))
			result = -EFAULT;
		else
			result = callie_setup(&setup);
		break;
	case CALLIE_IOC_WRITE:
		if (copy_from_user(&write, (void __user *)argument, sizeof(write)))
			result = -EFAULT;
		else
			result = callie_write_segment(&write);
		break;
	case CALLIE_IOC_PREPARE:
		if (callie.prepared)
			break;
		result = callie_prepare();
		break;
	case CALLIE_IOC_STATUS:
		callie_fill_status(&status);
		if (copy_to_user((void __user *)argument, &status, sizeof(status)))
			result = -EFAULT;
		break;
	case CALLIE_IOC_RESET:
		callie_free_state();
		break;
	case CALLIE_IOC_EXECUTE:
		if (copy_from_user(&arm, (void __user *)argument, sizeof(arm))) {
			result = -EFAULT;
			break;
		}
		if (arm != CALLIE_CHAINLOAD_MAGIC || !callie.prepared) {
			result = -EPERM;
			break;
		}
		callie_execute();
	default:
		result = -ENOTTY;
		break;
	}
	mutex_unlock(&callie_lock);
	return result;
}

static const struct file_operations callie_fops = {
	.owner = THIS_MODULE,
	.unlocked_ioctl = callie_ioctl,
#ifdef CONFIG_COMPAT
	.compat_ioctl = callie_ioctl,
#endif
};

static struct miscdevice callie_misc = {
	.minor = MISC_DYNAMIC_MINOR,
	.name = "callie-chainload",
	.fops = &callie_fops,
	.mode = 0600,
};

static int __init callie_init(void)
{
	pr_info("CALLIE-CHAINLOAD module ready; execution is explicit\n");
	return misc_register(&callie_misc);
}

static void __exit callie_exit(void)
{
	misc_deregister(&callie_misc);
	mutex_lock(&callie_lock);
	callie_free_state();
	mutex_unlock(&callie_lock);
}

module_init(callie_init);
module_exit(callie_exit);

MODULE_LICENSE("GPL");
