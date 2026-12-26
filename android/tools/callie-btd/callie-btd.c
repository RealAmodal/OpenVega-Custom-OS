/* SPDX-License-Identifier: Apache-2.0 */
#define _GNU_SOURCE
/*
 * callie-btd: keeps the MT7663 Bluetooth controller open and relays H4 to the
 * Android BT HAL.
 *
 *   BT HAL (1.0-impl) -> libbt-vendor.so -> abstract socket "callie-bt"
 *     -> callie-btd -> /dev/stpbt (vendor btmtksdio) -> MT7663
 *
 * Why: opening /dev/stpbt powers the chip on and runs ~1.3 s of vendor setup;
 * the Bluetooth stack allows 3 s for its whole start, so the open is done once
 * at boot here. Host->controller bytes are reframed into whole H4 packets (one
 * write() per packet). With -v, packet headers are logged to stdout (kmsg).
 *
 * HCI_RESET: after every reset the driver runs vendor setup inside read();
 * two of its commands (0xfd70 set_pa, 0xfd71 set_duplex) get "unknown command"
 * from this chip and each waits 2 s, so the reset reply takes ~4.7 s (measured,
 * every reset). The stack's HCI timeout is 2 s. So callie-btd resets the
 * controller once at startup and answers the stack's HCI_RESET itself, and it
 * drops the leaked Command Status events for 0xfd70/0xfd71.
 *
 * LE scan filters: the stack's APCF (hardware advert filter, 0xfd57) setup
 * fails with this driver (it reserves APCF entries for wake-on-BLE), and
 * TvSettings then finds no remotes. callie-btd clears filtering_support and
 * max_filter in the LE_Get_Vendor_Capabilities (0xfd53) reply, so Android
 * filters adverts in software.
 *
 * Stack restarts: because HCI_RESET is answered locally, links survive a
 * stack crash/restart in the controller and a remote then never reconnects
 * (it believes it is still connected). callie-btd tracks connection handles
 * and disconnects them (reason 0x13) as soon as the HAL client goes away.
 * Static, out-of-tree build: tools/callie-btd/build.sh.
 */
#include <errno.h>
#include <stddef.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define SOCK_NAME "callie-bt"
static int verbose, nlog;

static void dump(const char *dir, const unsigned char *p, int n) {
    if (!verbose || nlog > 400) return;
    nlog++;
    char line[160]; int o = snprintf(line, sizeof line, "callie-btd %s %d:", dir, n);
    for (int i = 0; i < n && i < 24 && o < (int)sizeof line - 4; i++) o += snprintf(line + o, sizeof line - o, " %02x", p[i]);
    puts(line); fflush(stdout);
}

static const unsigned char RESET_CMD[] = {0x01, 0x03, 0x0c, 0x00};
static const unsigned char RESET_DONE[] = {0x04, 0x0e, 0x04, 0x01, 0x03, 0x0c, 0x00};

/* length of the H4 packet at p (controller->host), 0 if incomplete/unknown */
static int c2h_len(const unsigned char *p, int n) {
    if (n < 1) return 0;
    switch (p[0]) {
    case 4: return n >= 3 ? 3 + p[2] : 0;
    case 2: return n >= 5 ? 5 + (p[3] | p[4] << 8) : 0;
    case 3: return n >= 4 ? 4 + p[3] : 0;
    case 5: return n >= 5 ? 5 + ((p[3] | p[4] << 8) & 0x3fff) : 0;
    default: return 0;
    }
}
/* LE_Get_Vendor_Capabilities complete: 04 0e len n 53 fd status max_adv rpa st st irk FILT MAXF */
static void patch_vendor_caps(unsigned char *p, int l) {
    if (l >= 14 && p[0] == 4 && p[1] == 0x0e && p[4] == 0x53 && p[5] == 0xfd && p[6] == 0) {
        printf("callie-btd: vendor caps filtering_support=%d max_filter=%d -> 0\n", p[12], p[13]);
        p[12] = 0; p[13] = 0;
    }
}
/* Command Status for the driver's own vendor commands 0xfd70/0xfd71 */
static int leaked(const unsigned char *p, int l) {
    return l == 7 && p[0] == 4 && p[1] == 0x0f && p[6] == 0xfd && (p[5] == 0x70 || p[5] == 0x71);
}

/* -v: log LE adverts that carry HID (UUID 0x1812) or an Appearance field,
 * at most every 3 s per distinct (address, payload), so a host tool can react
 * when a remote enters pairing mode. */
#include <time.h>
static unsigned seen[64]; static long seen_t[64]; static int nseen;
static long now_s(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec; }
static int ad_interesting(const unsigned char *d, int n) {
    for (int i = 0; i + 1 < n && d[i]; i += d[i] + 1) {
        int l = d[i], t = d[i + 1];
        if (i + 1 + l > n) break;
        if (t == 0x19) return 1;
        if (t == 0x02 || t == 0x03)
            for (int j = i + 2; j + 1 <= i + l; j += 2) if (d[j] == 0x12 && d[j + 1] == 0x18) return 1;
    }
    return 0;
}
static void log_adv(int ext, int etype, const unsigned char *a, const unsigned char *d, int n) {
    if (!verbose || !ad_interesting(d, n)) return;
    unsigned h = 2166136261u;
    for (int i = 0; i < 6; i++) h = (h ^ a[i]) * 16777619u;
    for (int i = 0; i < n; i++) h = (h ^ d[i]) * 16777619u;
    long t = now_s(); int k = -1;
    for (int i = 0; i < nseen; i++) if (seen[i] == h) k = i;
    if (k >= 0) { if (t - seen_t[k] < 3) return; seen_t[k] = t; }
    else if (nseen < 64) { seen[nseen] = h; seen_t[nseen++] = t; }
    else return;
    char line[200]; int o = snprintf(line, sizeof line, "callie-btd adv%s %02x:%02x:%02x:%02x:%02x:%02x t=%x n=%d:",
        ext ? "x" : "", a[5], a[4], a[3], a[2], a[1], a[0], etype, n);
    for (int i = 0; i < n && o < (int)sizeof line - 4; i++) o += snprintf(line + o, sizeof line - o, " %02x", d[i]);
    puts(line); fflush(stdout);
}
static void scan_adv_report(const unsigned char *p, int l) {   /* p = H4 event */
    if (l < 6 || p[0] != 4 || p[1] != 0x3e) return;
    int sub = p[3], num = p[4], o = 5;
    for (int r = 0; r < num; r++) {
        if (sub == 0x02) {                     /* legacy: type addrtype addr6 len data rssi */
            if (o + 9 > l) return;
            int dl = p[o + 8];
            if (o + 9 + dl > l) return;
            log_adv(0, p[o], p + o + 2, p + o + 9, dl);
            o += 9 + dl + 1;
        } else if (sub == 0x0d) {              /* extended: 24-byte header then data */
            if (o + 24 > l) return;
            int dl = p[o + 23];
            if (o + 24 + dl > l) return;
            log_adv(1, p[o] | p[o + 1] << 8, p + o + 3, p + o + 24, dl);
            o += 24 + dl;
        } else return;
    }
}

/* open ACL/LE connection handles, from controller events */
static unsigned short conns[16]; static int nconns;
static void conn_add(unsigned h) { for (int i = 0; i < nconns; i++) if (conns[i] == h) return; if (nconns < 16) conns[nconns++] = h; }
static void conn_del(unsigned h) { for (int i = 0; i < nconns; i++) if (conns[i] == h) { conns[i] = conns[--nconns]; return; } }
static void track_conns(const unsigned char *p, int l) {
    if (l < 7 || p[0] != 4) return;
    if (p[1] == 0x3e && (p[3] == 0x01 || p[3] == 0x0a) && p[4] == 0) conn_add((p[5] | p[6] << 8) & 0x0fff); /* LE (enhanced) conn complete */
    else if (p[1] == 0x03 && p[3] == 0) conn_add((p[4] | p[5] << 8) & 0x0fff);                         /* conn complete */
    else if (p[1] == 0x05 && p[3] == 0) conn_del((p[4] | p[5] << 8) & 0x0fff);                         /* disconn complete */
}

static int write_all(int fd, const unsigned char *p, int n) {
    while (n > 0) {
        ssize_t w = write(fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w; n -= w;
    }
    return 0;
}

/* H4 host->controller reassembly */
static unsigned char pkt[4096 + 8];
static int plen;
static int h4_total(void) {          /* total packet length, 0 = need more */
    if (plen < 1) return 0;
    switch (pkt[0]) {
    case 1: return plen >= 4 ? 4 + pkt[3] : 0;                                  /* command */
    case 2: return plen >= 5 ? 5 + (pkt[3] | pkt[4] << 8) : 0;                  /* ACL */
    case 3: return plen >= 4 ? 4 + pkt[3] : 0;                                  /* SCO */
    case 5: return plen >= 5 ? 5 + ((pkt[3] | pkt[4] << 8) & 0x3fff) : 0;       /* ISO */
    default: return -1;
    }
}

int main(int argc, char **argv) {
    verbose = argc > 1 && !strcmp(argv[1], "-v");
    setvbuf(stdout, NULL, _IOLBF, 0);
    int bt = -1;
    for (int i = 0; bt < 0; i++) {
        bt = open("/dev/stpbt", O_RDWR | O_NOCTTY | O_CLOEXEC);
        if (bt < 0) { if (i % 50 == 0) printf("callie-btd: waiting for /dev/stpbt (%s)\n", strerror(errno)); usleep(100000); }
    }
    printf("callie-btd: /dev/stpbt open\n");
    signal(SIGPIPE, SIG_IGN);
    {   /* one real reset now; its ~4.7 s of driver setup happens at boot */
        unsigned char b[1024]; int got = 0;
        write_all(bt, RESET_CMD, sizeof RESET_CMD);
        for (int i = 0; i < 6; i++) {
            struct pollfd q = {bt, POLLIN, 0};
            if (poll(&q, 1, got ? 300 : 8000) <= 0) break;
            ssize_t n = read(bt, b, sizeof b);
            if (n <= 0) break;
            dump("boot c>h", b, n);
            if (n >= 7 && !memcmp(b, RESET_DONE, 7)) got = 1;
        }
        printf("callie-btd: startup reset %s\n", got ? "done" : "NO REPLY");
    }
    int ls = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    memcpy(a.sun_path + 1, SOCK_NAME, strlen(SOCK_NAME));
    socklen_t al = offsetof(struct sockaddr_un, sun_path) + 1 + strlen(SOCK_NAME);
    if (bind(ls, (struct sockaddr *)&a, al) || listen(ls, 2)) { printf("callie-btd: bind: %s\n", strerror(errno)); return 1; }
    printf("callie-btd: ready on @" SOCK_NAME "\n");
    int cl = -1;
    unsigned char buf[4096];
    for (;;) {
        struct pollfd p[3] = {{bt, POLLIN, 0}, {ls, POLLIN, 0}, {cl, POLLIN, 0}};
        if (poll(p, cl >= 0 ? 3 : 2, -1) < 0) { if (errno == EINTR) continue; return 1; }
        if (p[1].revents & POLLIN) {
            int n = accept4(ls, NULL, NULL, SOCK_CLOEXEC);
            if (n >= 0) { if (cl >= 0) close(cl); cl = n; plen = 0; nlog = 0; printf("callie-btd: HAL connected\n"); }
        }
        if (p[0].revents & (POLLIN | POLLERR | POLLHUP)) {
            ssize_t n = read(bt, buf, sizeof buf);
            if (n > 0) {
                int o = 0;
                while (o < n) {
                    int l = c2h_len(buf + o, n - o);
                    if (l <= 0 || o + l > n) l = n - o;          /* unknown: pass the rest */
                    patch_vendor_caps(buf + o, l);
                    track_conns(buf + o, l);
                    scan_adv_report(buf + o, l);
                    if (leaked(buf + o, l)) { dump("drop", buf + o, l); }
                    else { if (!(buf[o] == 4 && buf[o + 1] == 0x3e)) dump("c>h", buf + o, l); if (cl >= 0 && write_all(cl, buf + o, l)) { close(cl); cl = -1; } }
                    o += l;
                }
            }
            else if (n < 0 && errno != EAGAIN && errno != EINTR) { printf("callie-btd: stpbt read: %s\n", strerror(errno)); usleep(100000); }
        }
        if (cl >= 0 && (p[2].revents & (POLLIN | POLLERR | POLLHUP))) {
            ssize_t n = read(cl, pkt + plen, sizeof pkt - 8 - plen);
            if (n <= 0) {
                printf("callie-btd: HAL disconnected, dropping %d link(s)\n", nconns);
                close(cl); cl = -1;
                for (int i = 0; i < nconns; i++) {   /* HCI_Disconnect, reason 0x13 */
                    unsigned char d[] = {0x01, 0x06, 0x04, 0x03, conns[i] & 0xff, conns[i] >> 8, 0x13};
                    write_all(bt, d, sizeof d);
                }
                nconns = 0;
                continue;
            }
            plen += n;
            for (;;) {
                int t = h4_total();
                if (t < 0) { printf("callie-btd: bad H4 type %02x, dropping %d bytes\n", pkt[0], plen); plen = 0; break; }
                if (t == 0 || plen < t) break;
                if (t == 4 && !memcmp(pkt, RESET_CMD, 4)) {
                    dump("h>c reset (local reply)", pkt, t);
                    if (write_all(cl, RESET_DONE, sizeof RESET_DONE)) { close(cl); cl = -1; plen = 0; break; }
                } else {
                    dump("h>c", pkt, t);
                    if (write_all(bt, pkt, t)) printf("callie-btd: stpbt write: %s\n", strerror(errno));
                }
                memmove(pkt, pkt + t, plen - t); plen -= t;
            }
        }
    }
}
