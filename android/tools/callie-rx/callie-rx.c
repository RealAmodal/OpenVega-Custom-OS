/* SPDX-License-Identifier: Apache-2.0 */
// callie-rx <tty> <size>: receive the Android root over USB CDC-ACM.
// Waits for the 16-byte magic "CALLIEPAYLOAD01\n" (bytes before it are counted
// and dropped: host-side probes), then copies exactly <size> bytes to stdout.
// A read() of 0 or an error reopens the tty and continues. Progress and errors
// go to /dev/kmsg so the USB log shows where a transfer stops.
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

static int kfd = -1;
static void klog(const char *fmt, ...)
{
	char b[256]; va_list ap; int n;
	va_start(ap, fmt); n = vsnprintf(b, sizeof b, fmt, ap); va_end(ap);
	if (kfd < 0) kfd = open("/dev/kmsg", O_WRONLY);
	if (kfd >= 0 && n > 0) write(kfd, b, n);
}
static int open_tty(const char *p)
{
	struct termios t; int fd;
	for (;;) {
		fd = open(p, O_RDONLY | O_NOCTTY);
		if (fd >= 0) break;
		klog("CALLIE-RX open %s: %s, retry\n", p, strerror(errno));
		sleep(1);
	}
	if (tcgetattr(fd, &t) == 0) {
		cfmakeraw(&t); t.c_cc[VMIN] = 1; t.c_cc[VTIME] = 0;
		t.c_lflag &= ~(ECHO | ECHOE | ECHOK | ECHONL);
		tcsetattr(fd, TCSANOW, &t);
	}
	return fd;
}
int main(int argc, char **argv)
{
	static const char magic[] = "CALLIEPAYLOAD01\n";
	static char buf[65536];
	unsigned long long want, got = 0, junk = 0, next = 16ULL << 20;
	size_t m = 0; int fd, reopen = 0;
	if (argc != 3) return 2;
	want = strtoull(argv[2], NULL, 10);
	fd = open_tty(argv[1]);
	klog("CALLIE-RX waiting for magic, size=%llu\n", want);
	while (m < 16) {			/* sync */
		char c; ssize_t r = read(fd, &c, 1);
		if (r <= 0) { klog("CALLIE-RX sync read=%zd errno=%d, reopen\n", r, errno); close(fd); fd = open_tty(argv[1]); reopen++; continue; }
		if (c == magic[m]) m++;
		else { junk += m + 1; m = (c == magic[0]); }
	}
	klog("CALLIE-RX synced, dropped %llu junk bytes\n", junk);
	while (got < want) {
		size_t n = want - got > sizeof buf ? sizeof buf : want - got;
		ssize_t r = read(fd, buf, n);
		if (r <= 0) { klog("CALLIE-RX read=%zd errno=%d at %llu, reopen\n", r, errno, got); close(fd); fd = open_tty(argv[1]); if (++reopen > 50) return 1; continue; }
		for (ssize_t o = 0; o < r; ) { ssize_t w = write(1, buf + o, r - o); if (w <= 0) { klog("CALLIE-RX stdout write failed at %llu\n", got); return 1; } o += w; }
		got += r;
		if (got >= next) { klog("CALLIE-RX %llu/%llu\n", got, want); next += 16ULL << 20; }
	}
	klog("CALLIE-RX done %llu bytes, reopens=%d\n", got, reopen);
	return 0;
}
