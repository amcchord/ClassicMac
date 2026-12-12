/*
 * Hardware cursor color-encoding contract for qemu_vga.ndrv.
 *
 * Mac OS 9's VideoServicesLib VSLPrepareCursorForHardwareCursor() requires
 * explicit color encodings (up to 256 entries) and a ColorTable output buffer
 * rather than direct 32-bit ARGB (numColors == 0), which it rejects on every
 * cursor. Adapted from Ptolemy's Mac OS 9 NDRV findings
 * (https://github.com/dadanobel/ptolemy, guest/ndrv/display.c, GPL-2.0-or-later).
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */
#ifndef __CURSOR_CONTRACT_H__
#define __CURSOR_CONTRACT_H__

#include <stddef.h>
#include <stdint.h>

enum {
	QEMU_VGA_CURSOR_MAX_COLORS = 256,
	QEMU_VGA_CURSOR_CMAP_HEADER_BYTES = 8,
	QEMU_VGA_CURSOR_COLORSPEC_BYTES = 8,
	QEMU_VGA_CURSOR_CMAP_BYTES =
		QEMU_VGA_CURSOR_CMAP_HEADER_BYTES +
		QEMU_VGA_CURSOR_MAX_COLORS * QEMU_VGA_CURSOR_COLORSPEC_BYTES
};

#define QEMU_VGA_CURSOR_COLOR_TAG    0x80000000UL
#define QEMU_VGA_CURSOR_TRANSPARENT  0x00000000UL

static inline void QemuVgaCursorInitEncodings(uint32_t *encodings)
{
	unsigned int i;

	for (i = 0; i < QEMU_VGA_CURSOR_MAX_COLORS; i++)
		encodings[i] = (uint32_t)(QEMU_VGA_CURSOR_COLOR_TAG | i);
}

/*
 * Decode color-encoded pixels produced by VSLPrepareCursorForHardwareCursor()
 * into non-premultiplied 0xAARRGGBB words and unpack rows of width srcW into
 * the fixed dstW x dstH QEXT sprite buffer (in-place safe).
 *
 * colorMap points to a big-endian Mac OS ColorTable: 8-byte header followed
 * by 256 8-byte ColorSpec records (2-byte value, 2-byte R, 2-byte G, 2-byte B).
 */
static inline int QemuVgaCursorDecodeAndRepack(
	uint32_t *pixels,
	unsigned int srcW,
	unsigned int srcH,
	unsigned int dstW,
	unsigned int dstH,
	const unsigned char *colorMap)
{
	unsigned int x, y;

	if (!pixels || !colorMap || srcW == 0 || srcH == 0 ||
	    srcW > dstW || srcH > dstH)
		return 0;

	/* Walk bottom-right to top-left so in-place unpacking with srcW < dstW
	 * never overwrites unread source pixels. */
	for (y = srcH; y > 0; y--) {
		unsigned int row = y - 1;
		for (x = srcW; x > 0; x--) {
			unsigned int col = x - 1;
			uint32_t p = pixels[row * srcW + col];
			if (p & (uint32_t)QEMU_VGA_CURSOR_COLOR_TAG) {
				unsigned int idx = (unsigned int)(p & 0xffU);
				const unsigned char *spec =
					colorMap + QEMU_VGA_CURSOR_CMAP_HEADER_BYTES +
					idx * QEMU_VGA_CURSOR_COLORSPEC_BYTES;
				/* ColorSpec big-endian bytes: [0..1] value, [2..3] R,
				 * [4..5] G, [6..7] B; take the MSB of each 16-bit channel. */
				p = 0xff000000U |
				    ((uint32_t)spec[2] << 16) |
				    ((uint32_t)spec[4] << 8) |
				    (uint32_t)spec[6];
			}
			pixels[row * dstW + col] = p;
		}
		for (x = srcW; x < dstW; x++)
			pixels[row * dstW + x] = (uint32_t)QEMU_VGA_CURSOR_TRANSPARENT;
	}
	for (y = srcH; y < dstH; y++)
		for (x = 0; x < dstW; x++)
			pixels[y * dstW + x] = (uint32_t)QEMU_VGA_CURSOR_TRANSPARENT;

	return 1;
}

#endif
