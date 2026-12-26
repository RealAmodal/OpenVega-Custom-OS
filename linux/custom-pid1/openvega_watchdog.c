/* SPDX-License-Identifier: GPL-3.0-only */
#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <linux/watchdog.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int timeout = 60;
	int feed_seconds = 90;
	int elapsed = 0;
	int fd;

	if (argc == 2) {
		char *end = NULL;
		long value = strtol(argv[1], &end, 10);

		if (!end || *end || value < 15 || value > 600) {
			fprintf(stderr, "usage: %s [feed-seconds:15..600]\n", argv[0]);
			return 2;
		}
		feed_seconds = (int)value;
	}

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
	fprintf(stderr, "OPENVEGA-WATCHDOG-READY timeout=%d feed_seconds=%d\n",
		timeout, feed_seconds);
	while (elapsed < feed_seconds) {
		if (write(fd, "\0", 1) != 1) {
			fprintf(stderr, "OPENVEGA-WATCHDOG-WRITE-FAIL errno=%d %s\n",
				errno, strerror(errno));
			return 1;
		}
		sleep(5);
		elapsed += 5;
	}
	fprintf(stderr, "OPENVEGA-WATCHDOG-FEED-STOP elapsed=%d recovery_pending=1\n",
		elapsed);
	/* Keep the watchdog open and deliberately stop feeding it. Closing the
	 * descriptor can disarm some drivers; an open, unfed one returns to Vega OS. */
	for (;;)
		sleep(3600);
}
