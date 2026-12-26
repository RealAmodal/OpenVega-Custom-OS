/* SPDX-License-Identifier: Apache-2.0 */
/*
 * callie-klog: copy stdin lines to /dev/kmsg, one write() per line, each cut
 * to 900 bytes (/dev/kmsg rejects writes over its ~1 KB record limit with
 * EINVAL).
 *   logcat ... | callie-klog
 */
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#define MAXLINE 900

int main(void) {
    int k = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (k < 0) return 1;
    static char in[65536], line[MAXLINE + 2];
    size_t len = 0;
    int drop = 0;
    for (;;) {
        ssize_t n = read(0, in, sizeof in);
        if (n <= 0) break;
        for (ssize_t i = 0; i < n; i++) {
            char c = in[i];
            if (c == '\n') {
                if (len) { line[len++] = '\n'; (void)!write(k, line, len); }
                len = 0; drop = 0;
            } else if (!drop) {
                if (len < MAXLINE) line[len++] = c;
                else drop = 1;                       /* rest of an over-long line */
            }
        }
    }
    if (len) { line[len++] = '\n'; (void)!write(k, line, len); }
    return 0;
}
