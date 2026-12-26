/* SPDX-License-Identifier: GPL-3.0-only */
#define _GNU_SOURCE

#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define CONNECTED 1

static void die(const char *message)
{
	perror(message);
	exit(1);
}

static const uint8_t *glyph(char value)
{
	static const uint8_t blank[7] = {0, 0, 0, 0, 0, 0, 0};
	static const uint8_t box[7] = {31, 17, 17, 17, 17, 17, 31};
	static const uint8_t a[7] = {14, 17, 17, 31, 17, 17, 17};
	static const uint8_t c[7] = {14, 17, 16, 16, 16, 17, 14};
	static const uint8_t d[7] = {30, 17, 17, 17, 17, 17, 30};
	static const uint8_t e[7] = {31, 16, 16, 30, 16, 16, 31};
	static const uint8_t g[7] = {14, 17, 16, 23, 17, 17, 15};
	static const uint8_t i[7] = {31, 4, 4, 4, 4, 4, 31};
	static const uint8_t l[7] = {16, 16, 16, 16, 16, 16, 31};
	static const uint8_t m[7] = {17, 27, 21, 21, 17, 17, 17};
	static const uint8_t n[7] = {17, 25, 21, 19, 17, 17, 17};
	static const uint8_t o[7] = {14, 17, 17, 17, 17, 17, 14};
	static const uint8_t p[7] = {30, 17, 17, 30, 16, 16, 16};
	static const uint8_t r[7] = {30, 17, 17, 30, 20, 18, 17};
	static const uint8_t s[7] = {15, 16, 16, 14, 1, 1, 30};
	static const uint8_t t[7] = {31, 4, 4, 4, 4, 4, 4};
	static const uint8_t u[7] = {17, 17, 17, 17, 17, 17, 14};
	static const uint8_t v[7] = {17, 17, 17, 17, 17, 10, 4};

	switch (value) {
	case ' ': return blank;
	case 'A': return a;
	case 'C': return c;
	case 'D': return d;
	case 'E': return e;
	case 'G': return g;
	case 'I': return i;
	case 'L': return l;
	case 'M': return m;
	case 'N': return n;
	case 'O': return o;
	case 'P': return p;
	case 'R': return r;
	case 'S': return s;
	case 'T': return t;
	case 'U': return u;
	case 'V': return v;
	default: return box;
	}
}

static void rectangle(uint8_t *map, uint32_t pitch, uint32_t width,
		      uint32_t height, int x, int y, int w, int h,
		      uint32_t color)
{
	int row;
	int column;

	if (x < 0) {
		w += x;
		x = 0;
	}
	if (y < 0) {
		h += y;
		y = 0;
	}
	if (x + w > (int)width)
		w = (int)width - x;
	if (y + h > (int)height)
		h = (int)height - y;
	if (w <= 0 || h <= 0)
		return;
	for (row = 0; row < h; row++) {
		uint32_t *pixels = (uint32_t *)(map + (y + row) * pitch);
		for (column = 0; column < w; column++)
			pixels[x + column] = color;
	}
}

static void draw_text(uint8_t *map, uint32_t pitch, uint32_t width,
		      uint32_t height, int y, int scale, const char *text,
		      uint32_t color)
{
	int x = ((int)width - (int)strlen(text) * 6 * scale) / 2;
	const char *cursor;

	for (cursor = text; *cursor; cursor++, x += 6 * scale) {
		const uint8_t *rows = glyph(*cursor);
		int row;
		int column;

		for (row = 0; row < 7; row++)
			for (column = 0; column < 5; column++)
				if (rows[row] & (1U << (4 - column)))
					rectangle(map, pitch, width, height,
						x + column * scale,
						y + row * scale,
						scale, scale, color);
	}
}

static void paint(uint8_t *map, uint32_t pitch, uint32_t width,
		  uint32_t height)
{
	uint32_t y;

	for (y = 0; y < height; y++) {
		uint32_t x;
		uint32_t blue = 40 + (120 * y / (height ? height : 1));
		uint32_t *pixels = (uint32_t *)(map + y * pitch);

		for (x = 0; x < width; x++) {
			uint32_t red = 10 + (30 * x / (width ? width : 1));
			uint32_t green = 15 + (45 * y / (height ? height : 1));
			pixels[x] = (red << 16) | (green << 8) | blue;
		}
	}
	rectangle(map, pitch, width, height, 0, 0, width, height / 18,
		  0x0000e5ff);
	rectangle(map, pitch, width, height, 0, height - height / 18,
		  width, height / 18, 0x0000e5ff);
	draw_text(map, pitch, width, height, height / 4, height / 70,
		  "OPENVEGA", 0x00ffffff);
	draw_text(map, pitch, width, height, height / 2, height / 95,
		  "CUSTOM OS", 0x0000e5ff);
	draw_text(map, pitch, width, height, height * 3 / 4, height / 130,
		  "NO VEGA USERSPACE", 0x00ffffff);
}

int main(int argc, char **argv)
{
	struct drm_mode_card_res resources = {0};
	struct drm_mode_get_encoder selected_encoder = {0};
	struct drm_mode_modeinfo selected_mode = {0};
	uint32_t *connectors;
	uint32_t *crtcs;
	uint32_t connector_id = 0;
	uint32_t crtc_id = 0;
	int fd;
	uint32_t index;

	fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
	if (fd < 0)
		die("open /dev/dri/card0");
	if (ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &resources) < 0)
		die("DRM_IOCTL_MODE_GETRESOURCES counts");
	connectors = calloc(resources.count_connectors, sizeof(*connectors));
	crtcs = calloc(resources.count_crtcs, sizeof(*crtcs));
	if (!connectors || !crtcs)
		die("allocate DRM IDs");
	resources.connector_id_ptr = (uintptr_t)connectors;
	resources.crtc_id_ptr = (uintptr_t)crtcs;
	resources.count_fbs = 0;
	resources.count_encoders = 0;
	if (ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &resources) < 0)
		die("DRM_IOCTL_MODE_GETRESOURCES values");

	for (index = 0; index < resources.count_connectors; index++) {
		struct drm_mode_get_connector connector = {
			.connector_id = connectors[index],
		};
		struct drm_mode_modeinfo *modes;
		uint32_t *encoders;
		uint32_t mode_index;
		int chosen = -1;

		if (ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &connector) < 0)
			continue;
		if (connector.connector_type != DRM_MODE_CONNECTOR_HDMIA ||
		    connector.connection != CONNECTED || !connector.count_modes)
			continue;
		modes = calloc(connector.count_modes, sizeof(*modes));
		encoders = calloc(connector.count_encoders, sizeof(*encoders));
		if (!modes || (!encoders && connector.count_encoders))
			die("allocate connector data");
		connector.modes_ptr = (uintptr_t)modes;
		connector.encoders_ptr = (uintptr_t)encoders;
		connector.count_props = 0;
		if (ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &connector) < 0)
			die("DRM_IOCTL_MODE_GETCONNECTOR values");
		for (mode_index = 0; mode_index < connector.count_modes;
		     mode_index++)
			if (modes[mode_index].hdisplay == 1920 &&
			    modes[mode_index].vdisplay == 1080) {
				chosen = (int)mode_index;
				break;
			}
		if (chosen < 0)
			for (mode_index = 0; mode_index < connector.count_modes;
			     mode_index++)
				if (modes[mode_index].type & DRM_MODE_TYPE_PREFERRED) {
					chosen = (int)mode_index;
					break;
				}
		if (chosen < 0)
			chosen = 0;
		selected_mode = modes[chosen];
		connector_id = connector.connector_id;
		free(modes);

		if (connector.encoder_id) {
			selected_encoder.encoder_id = connector.encoder_id;
			if (ioctl(fd, DRM_IOCTL_MODE_GETENCODER,
				  &selected_encoder) < 0)
				die("DRM_IOCTL_MODE_GETENCODER current");
		} else {
			uint32_t encoder_index;
			for (encoder_index = 0;
			     encoder_index < connector.count_encoders;
			     encoder_index++) {
				selected_encoder.encoder_id = encoders[encoder_index];
				if (ioctl(fd, DRM_IOCTL_MODE_GETENCODER,
					  &selected_encoder) == 0)
					break;
			}
		}
		free(encoders);
		break;
	}
	if (!connector_id)
		die("connected HDMI connector");
	crtc_id = selected_encoder.crtc_id;
	if (!crtc_id) {
		for (index = 0; index < resources.count_crtcs; index++)
			if (selected_encoder.possible_crtcs & (1U << index)) {
				crtc_id = crtcs[index];
				break;
			}
	}
	if (!crtc_id)
		die("compatible CRTC");
	if (argc == 2 && !strcmp(argv[1], "--probe-only")) {
		printf("OPENVEGA-HDMI-PROBE-PASS connector=%u crtc=%u mode=%ux%u\n",
		       connector_id, crtc_id, selected_mode.hdisplay,
		       selected_mode.vdisplay);
		return 0;
	}

	{
		struct drm_mode_create_dumb create = {
			.width = selected_mode.hdisplay,
			.height = selected_mode.vdisplay,
			.bpp = 32,
		};
		struct drm_mode_fb_cmd framebuffer = {0};
		struct drm_mode_map_dumb mapping = {0};
		struct drm_mode_crtc crtc = {0};
		uint8_t *map;

		if (ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &create) < 0)
			die("DRM_IOCTL_MODE_CREATE_DUMB");
		framebuffer.width = create.width;
		framebuffer.height = create.height;
		framebuffer.pitch = create.pitch;
		framebuffer.bpp = 32;
		framebuffer.depth = 24;
		framebuffer.handle = create.handle;
		if (ioctl(fd, DRM_IOCTL_MODE_ADDFB, &framebuffer) < 0)
			die("DRM_IOCTL_MODE_ADDFB");
		mapping.handle = create.handle;
		if (ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &mapping) < 0)
			die("DRM_IOCTL_MODE_MAP_DUMB");
		map = mmap(NULL, create.size, PROT_READ | PROT_WRITE, MAP_SHARED,
			   fd, mapping.offset);
		if (map == MAP_FAILED)
			die("mmap dumb buffer");
		paint(map, create.pitch, create.width, create.height);
		if (msync(map, create.size, MS_SYNC) < 0 && errno != EINVAL)
			die("msync dumb buffer");
		crtc.set_connectors_ptr = (uintptr_t)&connector_id;
		crtc.count_connectors = 1;
		crtc.crtc_id = crtc_id;
		crtc.fb_id = framebuffer.fb_id;
		crtc.mode_valid = 1;
		crtc.mode = selected_mode;
		if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &crtc) < 0)
			die("DRM_IOCTL_MODE_SETCRTC");
		printf("OPENVEGA-HDMI-PASS connector=%u crtc=%u mode=%ux%u\n",
		       connector_id, crtc_id, create.width, create.height);
		fflush(stdout);
		for (;;)
			pause();
	}
}
