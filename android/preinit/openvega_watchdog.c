/* SPDX-License-Identifier: Apache-2.0 */
#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <linux/watchdog.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(void)
{
	int timeout = 60;
	int fd;

	for (;;) {
		fd = open("/dev/watchdog", O_WRONLY | O_CLOEXEC);
		if (fd >= 0)
			break;
		fprintf(stderr, "OPENVEGA-WATCHDOG-WAIT errno=%d %s\n",
			errno, strerror(errno));
		sleep(1);
	}
	if (ioctl(fd, WDIOC_SETTIMEOUT, &timeout) < 0)
		fprintf(stderr, "OPENVEGA-WATCHDOG-TIMEOUT-UNCHANGED errno=%d %s\n",
			errno, strerror(errno));
	fprintf(stderr, "OPENVEGA-WATCHDOG-READY timeout=%d\n", timeout);
	for (;;) {
		if (write(fd, "\0", 1) != 1) {
			fprintf(stderr, "OPENVEGA-WATCHDOG-WRITE-FAIL errno=%d %s\n",
				errno, strerror(errno));
			return 1;
		}
		sleep(5);
	}
}
