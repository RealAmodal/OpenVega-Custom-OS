// SPDX-License-Identifier: GPL-2.0-only

#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#include "callie_chainload_uapi.h"

static void fail(const char *message)
{
	fprintf(stderr, "callie-chainload: %s: %s\n", message, strerror(errno));
	exit(1);
}

static uint32_t parse_address(const char *text)
{
	char *end;
	unsigned long value = strtoul(text, &end, 0);

	if (!text[0] || *end || value > UINT32_MAX) {
		fprintf(stderr, "callie-chainload: invalid address: %s\n", text);
		exit(2);
	}
	return (uint32_t)value;
}

static uint32_t file_size(const char *path)
{
	struct stat status;

	if (stat(path, &status))
		fail(path);
	if (status.st_size <= 0 || (uint64_t)status.st_size > UINT32_MAX) {
		fprintf(stderr, "callie-chainload: unsupported file size: %s\n", path);
		exit(2);
	}
	return (uint32_t)status.st_size;
}

static uint32_t fnv1a_file(const char *path)
{
	uint8_t buffer[65536];
	uint32_t hash = 2166136261U;
	ssize_t count;
	size_t index;
	int fd = open(path, O_RDONLY);

	if (fd < 0)
		fail(path);
	while ((count = read(fd, buffer, sizeof(buffer))) > 0)
		for (index = 0; index < (size_t)count; index++) {
			hash ^= buffer[index];
			hash *= 16777619U;
		}
	if (count < 0)
		fail("read for hash");
	close(fd);
	return hash;
}

static void stage_file(int device, uint32_t kind, const char *path)
{
	uint8_t *buffer = malloc(1024 * 1024);
	uint32_t offset = 0;
	ssize_t count;
	int input;

	if (!buffer)
		fail("allocate transfer buffer");
	input = open(path, O_RDONLY);
	if (input < 0)
		fail(path);
	while ((count = read(input, buffer, 1024 * 1024)) > 0) {
		struct callie_chainload_write request = {
			.kind = kind,
			.offset = offset,
			.length = (uint32_t)count,
			.user_pointer = (uintptr_t)buffer,
		};

		if (ioctl(device, CALLIE_IOC_WRITE, &request))
			fail("stage payload");
		offset += (uint32_t)count;
	}
	if (count < 0)
		fail("read payload");
	close(input);
	free(buffer);
}

int main(int argc, char **argv)
{
	struct callie_chainload_setup setup;
	struct callie_chainload_status status;
	const char *kernel;
	const char *fdt;
	const char *initrd;
	uint32_t expected[CALLIE_SEGMENT_COUNT];
	uint32_t arm = CALLIE_CHAINLOAD_MAGIC;
	int execute;
	int device;
	unsigned int kind;

	if (argc != 10) {
		fprintf(stderr,
			"usage: %s KERNEL FDT INITRD kernel_restart_prepare "
			"migrate_to_reboot_cpu cpu_hotplug_enable machine_shutdown soft_restart "
			"--prepare-only|--execute\n", argv[0]);
		return 2;
	}
	kernel = argv[1];
	fdt = argv[2];
	initrd = argv[3];
	execute = !strcmp(argv[9], "--execute");
	if (!execute && strcmp(argv[9], "--prepare-only")) {
		fprintf(stderr, "callie-chainload: final option must be --prepare-only or --execute\n");
		return 2;
	}
	memset(&setup, 0, sizeof(setup));
	setup.magic = CALLIE_CHAINLOAD_MAGIC;
	setup.kernel_size = file_size(kernel);
	setup.fdt_size = file_size(fdt);
	setup.initrd_size = file_size(initrd);
	setup.kernel_restart_prepare = parse_address(argv[4]);
	setup.migrate_to_reboot_cpu = parse_address(argv[5]);
	setup.cpu_hotplug_enable = parse_address(argv[6]);
	setup.machine_shutdown = parse_address(argv[7]);
	setup.soft_restart = parse_address(argv[8]);
	expected[CALLIE_SEGMENT_KERNEL] = fnv1a_file(kernel);
	expected[CALLIE_SEGMENT_FDT] = fnv1a_file(fdt);
	expected[CALLIE_SEGMENT_INITRD] = fnv1a_file(initrd);

	device = open(CALLIE_CHAINLOAD_DEVICE, O_RDWR);
	if (device < 0)
		fail(CALLIE_CHAINLOAD_DEVICE);
	if (ioctl(device, CALLIE_IOC_SETUP, &setup))
		fail("configure module");
	stage_file(device, CALLIE_SEGMENT_KERNEL, kernel);
	stage_file(device, CALLIE_SEGMENT_FDT, fdt);
	stage_file(device, CALLIE_SEGMENT_INITRD, initrd);
	if (ioctl(device, CALLIE_IOC_PREPARE))
		fail("prepare relocation list");
	if (ioctl(device, CALLIE_IOC_STATUS, &status))
		fail("read status");
	if (status.magic != CALLIE_CHAINLOAD_MAGIC || !status.prepared) {
		fprintf(stderr, "callie-chainload: module did not reach prepared state\n");
		return 1;
	}
	for (kind = 0; kind < CALLIE_SEGMENT_COUNT; kind++) {
		if (status.sizes[kind] != status.written[kind] ||
		    status.fnv1a[kind] != expected[kind]) {
			fprintf(stderr,
				"callie-chainload: segment %u mismatch size=%" PRIu32
				" written=%" PRIu32 " expected=%08" PRIx32
				" observed=%08" PRIx32 "\n",
				kind, status.sizes[kind], status.written[kind],
				expected[kind], status.fnv1a[kind]);
			return 1;
		}
	}
	printf("CALLIE-CHAINLOAD-PREPARED control=%08" PRIx32
	       " relocation_pages=%" PRIu32 " kernel=%08" PRIx32
	       " fdt=%08" PRIx32 " initrd=%08" PRIx32 "\n",
	       status.control_physical, status.relocation_pages,
	       status.fnv1a[0], status.fnv1a[1], status.fnv1a[2]);
	fflush(stdout);
	if (execute && ioctl(device, CALLIE_IOC_EXECUTE, &arm))
		fail("execute chainload");
	close(device);
	return 0;
}
