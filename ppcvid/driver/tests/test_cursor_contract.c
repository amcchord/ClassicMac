#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "CursorContract.h"

static void set_colorspec(unsigned char *cmap, unsigned int idx,
			  uint16_t r, uint16_t g, uint16_t b)
{
	unsigned char *spec = cmap + QEMU_VGA_CURSOR_CMAP_HEADER_BYTES +
			      idx * QEMU_VGA_CURSOR_COLORSPEC_BYTES;
	spec[0] = (unsigned char)((idx >> 8) & 0xff);
	spec[1] = (unsigned char)(idx & 0xff);
	spec[2] = (unsigned char)((r >> 8) & 0xff);
	spec[3] = (unsigned char)(r & 0xff);
	spec[4] = (unsigned char)((g >> 8) & 0xff);
	spec[5] = (unsigned char)(g & 0xff);
	spec[6] = (unsigned char)((b >> 8) & 0xff);
	spec[7] = (unsigned char)(b & 0xff);
}

static void test_encodings(void)
{
	uint32_t enc[QEMU_VGA_CURSOR_MAX_COLORS];
	unsigned int i;

	QemuVgaCursorInitEncodings(enc);
	for (i = 0; i < QEMU_VGA_CURSOR_MAX_COLORS; i++)
		assert(enc[i] == (0x80000000U | i));
}

static void test_decode_full_16x16(void)
{
	unsigned char cmap[QEMU_VGA_CURSOR_CMAP_BYTES];
	uint32_t px[16 * 16];
	unsigned int i;

	memset(cmap, 0, sizeof(cmap));
	set_colorspec(cmap, 0, 0x0000, 0x0000, 0x0000); /* black */
	set_colorspec(cmap, 1, 0xffff, 0xffff, 0xffff); /* white */
	set_colorspec(cmap, 42, 0x1234, 0x5678, 0x9abc);

	for (i = 0; i < 16 * 16; i++)
		px[i] = QEMU_VGA_CURSOR_TRANSPARENT;
	px[0] = 0x80000000U | 0;
	px[1] = 0x80000000U | 1;
	px[17] = 0x80000000U | 42;

	assert(QemuVgaCursorDecodeAndRepack(px, 16, 16, 16, 16, cmap) == 1);
	assert(px[0] == 0xff000000U);
	assert(px[1] == 0xffffffffU);
	assert(px[2] == 0x00000000U);
	assert(px[17] == 0xff12569aU);
}

static void test_repack_narrow_cursor_in_place(void)
{
	unsigned char cmap[QEMU_VGA_CURSOR_CMAP_BYTES];
	uint32_t px[16 * 16];

	memset(cmap, 0, sizeof(cmap));
	set_colorspec(cmap, 3, 0xaa00, 0xbb00, 0xcc00);
	set_colorspec(cmap, 4, 0x1100, 0x2200, 0x3300);

	/* Fill buffer with sentinel to ensure padding gets zeroed */
	memset(px, 0x5a, sizeof(px));
	/* Packed 2x2 cursor at top of buffer */
	px[0] = 0x80000000U | 3;
	px[1] = 0x00000000U;
	px[2] = 0x00000000U;
	px[3] = 0x80000000U | 4;

	assert(QemuVgaCursorDecodeAndRepack(px, 2, 2, 16, 16, cmap) == 1);
	assert(px[0 * 16 + 0] == 0xffaabbccU);
	assert(px[0 * 16 + 1] == 0x00000000U);
	assert(px[0 * 16 + 2] == 0x00000000U);
	assert(px[1 * 16 + 0] == 0x00000000U);
	assert(px[1 * 16 + 1] == 0xff112233U);
	assert(px[1 * 16 + 2] == 0x00000000U);
	assert(px[2 * 16 + 0] == 0x00000000U);
	assert(px[15 * 16 + 15] == 0x00000000U);
}

static void test_rejects_invalid_bounds(void)
{
	unsigned char cmap[QEMU_VGA_CURSOR_CMAP_BYTES];
	uint32_t px[16 * 16];

	assert(QemuVgaCursorDecodeAndRepack(px, 0, 16, 16, 16, cmap) == 0);
	assert(QemuVgaCursorDecodeAndRepack(px, 17, 16, 16, 16, cmap) == 0);
	assert(QemuVgaCursorDecodeAndRepack(px, 16, 17, 16, 16, cmap) == 0);
	assert(QemuVgaCursorDecodeAndRepack(NULL, 16, 16, 16, 16, cmap) == 0);
	assert(QemuVgaCursorDecodeAndRepack(px, 16, 16, 16, 16, NULL) == 0);
}

int main(void)
{
	test_encodings();
	test_decode_full_16x16();
	test_repack_narrow_cursor_in_place();
	test_rejects_invalid_bounds();
	puts("ppcvid cursor contract: PASS");
	return 0;
}
