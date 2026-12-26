/* SPDX-License-Identifier: Apache-2.0 */
/*
 * libbt-vendor.so for Callie (MT7663 over SDIO, vendor btmtksdio driver).
 * The driver exposes the controller as H4 on /dev/stpbt and downloads the
 * controller patch itself. /dev/stpbt is held open by callie-btd (opening it
 * costs ~1.3 s of the stack's 3 s start budget), so this library connects to
 * callie-btd's abstract socket and acknowledges the HAL's configuration steps.
 * Loaded by android.hardware.bluetooth@1.0-impl (hardware/interfaces/bluetooth/1.0/default).
 */
#include <fcntl.h>
#include <stddef.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>
#include "bt_vendor_lib.h"

#define SOCK_NAME "callie-bt"

static const bt_vendor_callbacks_t *cb;
static int fd = -1;

static void klog(const char *msg) {
    int k = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
    if (k >= 0) { (void)!write(k, msg, strlen(msg)); close(k); }
}

static int vnd_init(const bt_vendor_callbacks_t *p_cb, unsigned char *bdaddr) {
    (void)bdaddr;
    cb = p_cb;
    klog("callie-bt-vendor: init\n");
    return 0;
}

static int vnd_op(bt_vendor_opcode_t opcode, void *param) {
    switch (opcode) {
    case BT_VND_OP_POWER_CTRL:
        return 0;
    case BT_VND_OP_USERIAL_OPEN: {
        int *fds = (int *)param, i;
        struct sockaddr_un a;
        memset(&a, 0, sizeof a);
        a.sun_family = AF_UNIX;
        memcpy(a.sun_path + 1, SOCK_NAME, strlen(SOCK_NAME));
        socklen_t al = offsetof(struct sockaddr_un, sun_path) + 1 + strlen(SOCK_NAME);
        for (i = 0; i < 50 && fd < 0; i++) {
            fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
            if (fd >= 0 && connect(fd, (struct sockaddr *)&a, al) != 0) { close(fd); fd = -1; }
            if (fd < 0) usleep(100000);
        }
        if (fd < 0) { klog("callie-bt-vendor: connect @" SOCK_NAME " failed\n"); return -1; }
        for (i = 0; i < CH_MAX; i++) fds[i] = fd;
        klog("callie-bt-vendor: connected to callie-btd (H4)\n");
        return 1;
    }
    case BT_VND_OP_USERIAL_CLOSE:
        if (fd >= 0) close(fd);
        fd = -1;
        return 0;
    case BT_VND_OP_FW_CFG:
        if (cb) cb->fwcfg_cb(BT_VND_OP_RESULT_SUCCESS);
        return 0;
    case BT_VND_OP_SCO_CFG:
        if (cb) cb->scocfg_cb(BT_VND_OP_RESULT_SUCCESS);
        return 0;
    case BT_VND_OP_GET_LPM_IDLE_TIMEOUT:
        if (param) *(uint32_t *)param = 3000;
        return 0;
    case BT_VND_OP_LPM_SET_MODE:
        if (cb) cb->lpm_cb(BT_VND_OP_RESULT_SUCCESS);
        return 0;
    case BT_VND_OP_EPILOG:
        if (cb) cb->epilog_cb(BT_VND_OP_RESULT_SUCCESS);
        return 0;
    default:
        return 0;
    }
}

static void vnd_cleanup(void) {
    if (fd >= 0) close(fd);
    fd = -1;
    cb = NULL;
}

__attribute__((visibility("default")))
const bt_vendor_interface_t BLUETOOTH_VENDOR_LIB_INTERFACE = {
    sizeof(bt_vendor_interface_t), vnd_init, vnd_op, vnd_cleanup,
};
