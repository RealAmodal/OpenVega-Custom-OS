/* SPDX-License-Identifier: Apache-2.0 */
/*
 * callie-remote: turns remote-control key names into key presses.
 *
 * The Fire TV remote is Bluetooth, so a fresh start has no way to press
 * anything until it is paired. This creates a uinput key device "Callie
 * Remote" and reads key names, one per line, from a FIFO. Android maps the
 * Linux keycodes through Generic.kl.
 *
 *   callie-remote [fifo]          (default /dev/callie-remote)
 *   echo down > /dev/callie-remote
 *
 * Key names: up down left right ok back home menu play pause playpause
 * volup voldown mute power, or a raw Linux keycode number.
 */
#include <errno.h>
#include <fcntl.h>
#include <linux/uinput.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

static const struct { const char *name; int code; } keys[] = {
    {"up", KEY_UP}, {"down", KEY_DOWN}, {"left", KEY_LEFT}, {"right", KEY_RIGHT},
    {"ok", KEY_ENTER}, {"enter", KEY_ENTER}, {"select", KEY_ENTER},
    {"back", KEY_BACK}, {"home", KEY_HOMEPAGE}, {"menu", KEY_MENU},
    {"play", KEY_PLAY}, {"pause", KEY_PAUSE}, {"playpause", KEY_PLAYPAUSE},
    {"volup", KEY_VOLUMEUP}, {"voldown", KEY_VOLUMEDOWN}, {"mute", KEY_MUTE},
    {"power", KEY_POWER}, {"search", KEY_SEARCH},
};

static void emit(int fd, int type, int code, int value) {
    struct input_event ev;
    memset(&ev, 0, sizeof(ev));
    ev.type = type;
    ev.code = code;
    ev.value = value;
    if (write(fd, &ev, sizeof(ev)) != sizeof(ev)) perror("callie-remote: write");
}

static int lookup(const char *s) {
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++)
        if (!strcmp(s, keys[i].name)) return keys[i].code;
    char *end;
    long v = strtol(s, &end, 10);
    return (*s && !*end && v > 0 && v < KEY_MAX) ? (int)v : -1;
}

int main(int argc, char **argv) {
    const char *fifo = argc > 1 ? argv[1] : "/dev/callie-remote";
    int ufd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (ufd < 0) { perror("callie-remote: /dev/uinput"); return 1; }

    ioctl(ufd, UI_SET_EVBIT, EV_KEY);
    ioctl(ufd, UI_SET_EVBIT, EV_SYN);
    for (int k = 1; k < 256; k++) ioctl(ufd, UI_SET_KEYBIT, k);
    for (size_t i = 0; i < sizeof(keys) / sizeof(keys[0]); i++)
        ioctl(ufd, UI_SET_KEYBIT, keys[i].code);

    struct uinput_setup us;
    memset(&us, 0, sizeof(us));
    us.id.bustype = BUS_VIRTUAL;
    us.id.vendor = 0x1d6b;   /* Linux Foundation, same as the USB gadget */
    us.id.product = 0x0105;
    snprintf(us.name, UINPUT_MAX_NAME_SIZE, "Callie Remote");
    if (ioctl(ufd, UI_DEV_SETUP, &us) < 0 || ioctl(ufd, UI_DEV_CREATE) < 0) {
        perror("callie-remote: UI_DEV_CREATE");
        return 1;
    }

    unlink(fifo);
    if (mkfifo(fifo, 0620) < 0) { perror("callie-remote: mkfifo"); return 1; }
    /* O_RDWR keeps a writer open, so read() never sees EOF between commands. */
    FILE *in = fdopen(open(fifo, O_RDWR), "r");
    if (!in) { perror("callie-remote: open fifo"); return 1; }
    fprintf(stderr, "callie-remote: ready on %s\n", fifo);

    char line[64];
    while (fgets(line, sizeof(line), in)) {
        line[strcspn(line, " \r\n")] = 0;
        int code = lookup(line);
        if (code < 0) { fprintf(stderr, "callie-remote: unknown key '%s'\n", line); continue; }
        emit(ufd, EV_KEY, code, 1);
        emit(ufd, EV_SYN, SYN_REPORT, 0);
        usleep(40000);
        emit(ufd, EV_KEY, code, 0);
        emit(ufd, EV_SYN, SYN_REPORT, 0);
    }
    return 0;
}
