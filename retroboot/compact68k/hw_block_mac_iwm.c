/*
 * Apple Macintosh IWM / SWIM floppy disk controller emulation
 *
 * Implements the Integrated Woz Machine (IWM) for 400K/800K GCR floppies
 * (raw .img/.dsk and Disk Copy 4.2 .image) and the SWIM ISM mode for
 * 1.44MB MFM SuperDrive floppies (Macintosh SE FDHD / Classic).
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "qemu/timer.h"
#include "hw/core/irq.h"
#include "hw/core/qdev-properties.h"
#include "hw/core/qdev-properties-system.h"
#include "hw/block/block.h"
#include "hw/block/mac_iwm.h"
#include "migration/vmstate.h"

/* IWM latch bits */
#define IWMLB_CA0       0
#define IWMLB_CA1       1
#define IWMLB_CA2       2
#define IWMLB_LSTRB     3
#define IWMLB_ENABLE    4
#define IWMLB_SELECT    5
#define IWMLB_Q6        6
#define IWMLB_Q7        7

/* IWM registers */
#define IWM_READALLONES     0
#define IWM_READDATA        1
#define IWM_READSTATUS0     2
#define IWM_READSTATUS1     3
#define IWM_READWHANDSHAKE0 4
#define IWM_READWHANDSHAKE1 5
#define IWM_WRITESETMODE    6
#define IWM_WRITEDATA       7

/* SWIM ISM registers */
#define SWIM_WRITE_DATA      0
#define SWIM_WRITE_MARK      1
#define SWIM_WRITE_CRC       2
#define SWIM_WRITE_PARAMETER 3
#define SWIM_WRITE_PHASE     4
#define SWIM_WRITE_SETUP     5
#define SWIM_WRITE_MODE0     6
#define SWIM_WRITE_MODE1     7

#define SWIM_READ_DATA       8
#define SWIM_READ_MARK       9
#define SWIM_READ_ERROR      10
#define SWIM_READ_PARAMETER  11
#define SWIM_READ_PHASE      12
#define SWIM_READ_SETUP      13
#define SWIM_READ_STATUS     14
#define SWIM_READ_HANDSHAKE  15

#define REG_SHIFT            9

/* SWIM status / mode bits */
#define SWIM_CLFIFO          0x01
#define SWIM_ENBL1           0x02
#define SWIM_ENBL2           0x04
#define SWIM_ACTION          0x08
#define SWIM_WRITE_MODE      0x10
#define SWIM_HEDSEL          0x20
#define SWIM_ISM_MODE        0x40
#define SWIM_MOTON           0x80

/* SWIM handshake bits */
#define SWIM_HS_MARK_BYTE    0x01
#define SWIM_HS_CRC_ZERO     0x02
#define SWIM_HS_RDDATA       0x04
#define SWIM_HS_SENSE        0x08
#define SWIM_HS_MOTEN        0x10
#define SWIM_HS_ERROR        0x20
#define SWIM_HS_DAT2BYTE     0x40
#define SWIM_HS_DAT1BYTE     0x80

/* SWIM setup bits */
#define SWIM_S_GCR           0x04
#define SWIM_S_IBM_DRIVE     0x20

/* Sony 3.5" {SEL, CA2, CA1, CA0} mux indices */
#define SONY_STEP_STATUS     0x0
#define SONY_STEP_DO         0x1
#define SONY_MOTOR_ON_CMD    0x2
#define SONY_CLEAR_INDEX     0x3
#define SONY_DIR_REG         0x4
#define SONY_TWOMEG_DRIVE    0x5
#define SONY_SIDES_OR_MOTOFF 0x6
#define SONY_DRIVE_OR_EJECT  0x7
#define SONY_DISK_IN         0x8
#define SONY_WRITE_PROT_MFM  0x9
#define SONY_TRACK_ZERO      0xA
#define SONY_TACHO           0xB
#define SONY_RDDATA_1        0xC
#define SONY_MFM_MODE_GCR    0xD
#define SONY_SEEK_COMPLETE   0xE
#define SONY_ONEMEG_MEDIA    0xF

#define DC42_HEADER_SIZE     84
#define SIZE_400K            409600
#define SIZE_800K            819200
#define SIZE_1440K           1474560

static const uint8_t gcr_encode[64] = {
    0x96, 0x97, 0x9A, 0x9B, 0x9D, 0x9E, 0x9F, 0xA6,
    0xA7, 0xAB, 0xAC, 0xAD, 0xAE, 0xAF, 0xB2, 0xB3,
    0xB4, 0xB5, 0xB6, 0xB7, 0xB9, 0xBA, 0xBB, 0xBC,
    0xBD, 0xBE, 0xBF, 0xCB, 0xCD, 0xCE, 0xCF, 0xD3,
    0xD6, 0xD7, 0xD9, 0xDA, 0xDB, 0xDC, 0xDD, 0xDE,
    0xDF, 0xE5, 0xE6, 0xE7, 0xE9, 0xEA, 0xEB, 0xEC,
    0xED, 0xEE, 0xEF, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6,
    0xF7, 0xF9, 0xFA, 0xFB, 0xFC, 0xFD, 0xFE, 0xFF
};

static uint8_t gcr_decode[256];
static bool gcr_decode_init_done;
static int8_t pwm_lfsr_step[64];
static bool pwm_lfsr_init_done;

static void mac_iwm_init_gcr_decode(void)
{
    int i;

    if (gcr_decode_init_done) {
        return;
    }
    memset(gcr_decode, 0xFF, sizeof(gcr_decode));
    for (i = 0; i < 64; i++) {
        gcr_decode[gcr_encode[i]] = (uint8_t)i;
    }
    gcr_decode_init_done = true;
}

static void mac_iwm_init_pwm_lfsr(void)
{
    uint8_t x = 11;
    int k;

    if (pwm_lfsr_init_done) {
        return;
    }
    memset(pwm_lfsr_step, -1, sizeof(pwm_lfsr_step));
    for (k = 0; k < 63; k++) {
        uint8_t c;

        pwm_lfsr_step[x] = (int8_t)k;
        c = (uint8_t)((x ^ (x >> 1)) & 1);
        x = (uint8_t)((x >> 1) | (c ? 0x20 : 0));
    }
    pwm_lfsr_init_done = true;
}

static int64_t mac_iwm_decode_pwm_buf(const uint8_t *buf)
{
    int64_t step_sum = 0;
    int valid = 0;
    int64_t avg_step_x100;
    int64_t pwm_x10;
    int i;

    for (i = 0; i < 370; i++) {
        int8_t step = pwm_lfsr_step[buf[1 + i * 2] & 0x3F];
        if (step >= 0 && step <= 40) {
            step_sum += step;
            valid++;
        }
    }
    if (valid < 185) {
        return -1;
    }
    avg_step_x100 = (step_sum * 100) / valid;
    pwm_x10 = CLAMP(3990 - avg_step_x100, 0, 3990);
    return 3000 + (pwm_x10 * 4000) / 3990;
}

static int64_t mac_iwm_pwm_rpm_x10(const MacIWMState *s)
{
    int64_t rpm_x10 = -1;

    if (!s->ram_ptr || !pwm_lfsr_init_done) {
        return -1;
    }
    if (!s->snd_pg2 && s->ram_size >= 0x5F00) {
        rpm_x10 = mac_iwm_decode_pwm_buf(s->ram_ptr + s->ram_size - 0x5F00);
    }
    if (rpm_x10 < 0 && s->ram_size >= 0x300) {
        rpm_x10 = mac_iwm_decode_pwm_buf(s->ram_ptr + s->ram_size - 0x300);
    }
    return rpm_x10;
}

static int gcr_sectors_per_track(int track)
{
    if (track < 16) {
        return 12;
    } else if (track < 32) {
        return 11;
    } else if (track < 48) {
        return 10;
    } else if (track < 64) {
        return 9;
    }
    return 8;
}

static int gcr_track_start_sector(int track)
{
    int s = 0;
    int t;

    for (t = 0; t < track; t++) {
        s += gcr_sectors_per_track(t);
    }
    return s;
}

static int gcr_sector_lba(const MacIWMDrive *d, int track, int head, int sector)
{
    int sides = d->double_sided ? 2 : 1;
    return gcr_track_start_sector(track) * sides +
           head * gcr_sectors_per_track(track) + sector;
}

static uint16_t mfm_crc16(uint16_t crc, uint8_t byte)
{
    int i;

    crc ^= (uint16_t)byte << 8;
    for (i = 0; i < 8; i++) {
        if (crc & 0x8000) {
            crc = (uint16_t)((crc << 1) ^ 0x1021);
        } else {
            crc = (uint16_t)(crc << 1);
        }
    }
    return crc;
}

static void mac_iwm_detect_media(MacIWMDrive *d)
{
    int64_t len;
    uint8_t hdr[DC42_HEADER_SIZE];

    d->inserted = false;
    d->is_mfm_media = false;
    d->double_sided = false;
    d->data_offset = 0;
    d->tag_offset = 0;
    d->gcr_valid = false;
    d->mfm_valid = false;

    if (!d->blk || !blk_is_inserted(d->blk)) {
        d->ejected = false;
        return;
    }
    if (d->ejected) {
        return;
    }

    len = blk_getlength(d->blk);
    if (len <= 0) {
        return;
    }

    d->write_protected = !blk_is_writable(d->blk);

    if (len == SIZE_400K) {
        d->inserted = true;
        d->double_sided = false;
        d->is_mfm_media = false;
        return;
    }
    if (len == SIZE_800K) {
        d->inserted = true;
        d->double_sided = true;
        d->is_mfm_media = false;
        return;
    }
    if (len == SIZE_1440K) {
        d->inserted = true;
        d->double_sided = true;
        d->is_mfm_media = true;
        return;
    }

    /* Check Disk Copy 4.2 header */
    if (len >= DC42_HEADER_SIZE + SIZE_400K &&
        blk_pread(d->blk, 0, DC42_HEADER_SIZE, hdr, 0) == 0 &&
        hdr[82] == 0x01 && hdr[83] == 0x00) {
        uint32_t data_size = ldl_be_p(hdr + 64);
        uint32_t tag_size = ldl_be_p(hdr + 68);

        if (data_size == SIZE_400K && len >= DC42_HEADER_SIZE + SIZE_400K) {
            d->inserted = true;
            d->double_sided = false;
            d->is_mfm_media = false;
            d->data_offset = DC42_HEADER_SIZE;
            if (tag_size == 12 * 800 &&
                len >= DC42_HEADER_SIZE + SIZE_400K + tag_size) {
                d->tag_offset = DC42_HEADER_SIZE + SIZE_400K;
            }
            return;
        }
        if (data_size == SIZE_800K && len >= DC42_HEADER_SIZE + SIZE_800K) {
            d->inserted = true;
            d->double_sided = true;
            d->is_mfm_media = false;
            d->data_offset = DC42_HEADER_SIZE;
            if (tag_size == 12 * 1600 &&
                len >= DC42_HEADER_SIZE + SIZE_800K + tag_size) {
                d->tag_offset = DC42_HEADER_SIZE + SIZE_800K;
            }
            return;
        }
        if (data_size == SIZE_1440K && len >= DC42_HEADER_SIZE + SIZE_1440K) {
            d->inserted = true;
            d->double_sided = true;
            d->is_mfm_media = true;
            d->data_offset = DC42_HEADER_SIZE;
            return;
        }
    }
}

static void mac_iwm_build_gcr_track(MacIWMDrive *d, uint8_t head)
{
    int spt, sec, pos = 0;
    uint8_t format_byte;

    if (!d->inserted || d->is_mfm_media) {
        d->gcr_valid = false;
        d->gcr_len = 0;
        return;
    }
    if (!d->double_sided && head != 0) {
        d->gcr_valid = false;
        d->gcr_len = 0;
        return;
    }

    spt = gcr_sectors_per_track(d->track);
    format_byte = d->double_sided ? 0x22 : 0x02;

    for (sec = 0; sec < spt; sec++) {
        uint8_t sec_buf[524];
        int lba = gcr_sector_lba(d, d->track, head, sec);
        uint8_t t_lo = d->track & 0x3F;
        uint8_t s_num = (uint8_t)sec;
        uint8_t side_hi = ((head & 1) << 5) | ((d->track >> 6) & 0x01);
        uint8_t addr_ck = t_lo ^ s_num ^ side_hi ^ format_byte;
        uint8_t c1 = 0, c2 = 0, c3 = 0;
        int i, j;

        memset(sec_buf, 0, 12);
        if (d->tag_offset) {
            if (blk_pread(d->blk, d->tag_offset + (int64_t)lba * 12, 12,
                          sec_buf, 0) < 0) {
                memset(sec_buf, 0, 12);
            }
        }
        if (blk_pread(d->blk, d->data_offset + (int64_t)lba * 512, 512,
                      sec_buf + 12, 0) < 0) {
            memset(sec_buf + 12, 0, 512);
        }

        /* Address field */
        for (i = 0; i < 6; i++) {
            d->gcr_buf[pos++] = 0xFF;
        }
        d->gcr_buf[pos++] = 0xD5;
        d->gcr_buf[pos++] = 0xAA;
        d->gcr_buf[pos++] = 0x96;
        d->gcr_buf[pos++] = gcr_encode[t_lo];
        d->gcr_buf[pos++] = gcr_encode[s_num];
        d->gcr_buf[pos++] = gcr_encode[side_hi];
        d->gcr_buf[pos++] = gcr_encode[format_byte];
        d->gcr_buf[pos++] = gcr_encode[addr_ck];
        d->gcr_buf[pos++] = 0xDE;
        d->gcr_buf[pos++] = 0xAA;
        d->gcr_buf[pos++] = 0xFF;

        /* Data field */
        for (i = 0; i < 4; i++) {
            d->gcr_buf[pos++] = 0xFF;
        }
        d->gcr_buf[pos++] = 0xD5;
        d->gcr_buf[pos++] = 0xAA;
        d->gcr_buf[pos++] = 0xAD;
        d->gcr_buf[pos++] = gcr_encode[s_num];

        for (j = 0; j < 524; j += 3) {
            uint16_t sum;
            uint8_t b0, b1, b2 = 0;
            uint8_t e0, e1, e2 = 0;
            uint8_t carry;

            carry = (c1 & 0x80) ? 1 : 0;
            c1 = (uint8_t)((c1 << 1) | carry);

            b0 = sec_buf[j];
            sum = (uint16_t)c3 + b0 + carry;
            c3 = (uint8_t)sum;
            carry = (sum >> 8) & 1;
            e0 = b0 ^ c1;

            b1 = sec_buf[j + 1];
            sum = (uint16_t)c2 + b1 + carry;
            c2 = (uint8_t)sum;
            carry = (sum >> 8) & 1;
            e1 = b1 ^ c3;

            if (j + 2 < 524) {
                b2 = sec_buf[j + 2];
                sum = (uint16_t)c1 + b2 + carry;
                c1 = (uint8_t)sum;
                e2 = b2 ^ c2;
            }

            d->gcr_buf[pos++] = gcr_encode[((e0 & 0xC0) >> 2) |
                                           ((e1 & 0xC0) >> 4) |
                                           ((e2 & 0xC0) >> 6)];
            d->gcr_buf[pos++] = gcr_encode[e0 & 0x3F];
            d->gcr_buf[pos++] = gcr_encode[e1 & 0x3F];
            if (j + 2 < 524) {
                d->gcr_buf[pos++] = gcr_encode[e2 & 0x3F];
            }
        }

        /* 4-nibble checksum (c3, c2, c1) */
        d->gcr_buf[pos++] = gcr_encode[((c3 & 0xC0) >> 2) |
                                       ((c2 & 0xC0) >> 4) |
                                       ((c1 & 0xC0) >> 6)];
        d->gcr_buf[pos++] = gcr_encode[c3 & 0x3F];
        d->gcr_buf[pos++] = gcr_encode[c2 & 0x3F];
        d->gcr_buf[pos++] = gcr_encode[c1 & 0x3F];

        d->gcr_buf[pos++] = 0xDE;
        d->gcr_buf[pos++] = 0xAA;
        d->gcr_buf[pos++] = 0xFF;
    }

    {
        int old_pos = d->gcr_pos;
        int old_len = d->gcr_len;
        d->gcr_len = pos;
        d->gcr_pos = (old_len > 0 && pos > 0) ?
                     ((old_pos * pos) / old_len) % pos : 0;
    }
    d->gcr_head = head;
    d->gcr_track_num = d->track;
    d->gcr_valid = true;
}

static void mac_iwm_decode_gcr_write(MacIWMDrive *d, uint8_t head)
{
    int i, sec = -1;
    uint8_t sec_buf[524];
    int data_start = -1;

    if (!d->inserted || d->is_mfm_media || d->write_protected) {
        return;
    }

    for (i = 0; i + 4 < d->gcr_wlen; i++) {
        if (d->gcr_wbuf[i] == 0xD5 && d->gcr_wbuf[i + 1] == 0xAA &&
            d->gcr_wbuf[i + 2] == 0xAD) {
            uint8_t s = gcr_decode[d->gcr_wbuf[i + 3]];
            if (s < gcr_sectors_per_track(d->track)) {
                sec = s;
                data_start = i + 4;
                break;
            }
        }
    }

    if (sec < 0 || data_start < 0 || data_start + 703 > d->gcr_wlen) {
        return;
    }

    {
        uint8_t c1 = 0, c2 = 0, c3 = 0;
        int p = data_start;
        int j;

        for (j = 0; j < 524; j += 3) {
            uint8_t top = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t n0 = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t n1 = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t n2 = (j + 2 < 524) ? gcr_decode[d->gcr_wbuf[p++]] : 0;
            uint8_t e0, e1, e2;
            uint8_t b0, b1, b2;
            uint8_t carry;
            uint16_t sum;

            if (top == 0xFF || n0 == 0xFF || n1 == 0xFF || n2 == 0xFF) {
                return;
            }

            e0 = ((top & 0x30) << 2) | n0;
            e1 = ((top & 0x0C) << 4) | n1;
            e2 = ((top & 0x03) << 6) | n2;

            carry = (c1 & 0x80) ? 1 : 0;
            c1 = (uint8_t)((c1 << 1) | carry);

            b0 = e0 ^ c1;
            sum = (uint16_t)c3 + b0 + carry;
            c3 = (uint8_t)sum;
            carry = (sum >> 8) & 1;
            sec_buf[j] = b0;

            b1 = e1 ^ c3;
            sum = (uint16_t)c2 + b1 + carry;
            c2 = (uint8_t)sum;
            carry = (sum >> 8) & 1;
            sec_buf[j + 1] = b1;

            if (j + 2 < 524) {
                b2 = e2 ^ c2;
                sum = (uint16_t)c1 + b2 + carry;
                c1 = (uint8_t)sum;
                sec_buf[j + 2] = b2;
            }
        }

        {
            uint8_t ctop = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t cn3 = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t cn2 = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t cn1 = gcr_decode[d->gcr_wbuf[p++]];
            uint8_t rc3 = ((ctop & 0x30) << 2) | cn3;
            uint8_t rc2 = ((ctop & 0x0C) << 4) | cn2;
            uint8_t rc1 = ((ctop & 0x03) << 6) | cn1;

            if (rc3 != c3 || rc2 != c2 || rc1 != c1) {
                return;
            }
        }
    }

    {
        int lba = gcr_sector_lba(d, d->track, head, sec);
        if (d->tag_offset) {
            if (blk_pwrite(d->blk, d->tag_offset + (int64_t)lba * 12, 12,
                           sec_buf, 0) < 0) {
                return;
            }
        }
        if (blk_pwrite(d->blk, d->data_offset + (int64_t)lba * 512, 512,
                       sec_buf + 12, 0) < 0) {
            return;
        }
        d->gcr_valid = false;
    }
}

static void mac_iwm_build_mfm_track(MacIWMDrive *d, uint8_t head)
{
    int pos = 0;
    int i, sec;

    if (!d->inserted || !d->is_mfm_media) {
        d->mfm_valid = false;
        d->mfm_len = 0;
        return;
    }

    memset(d->mfm_mark, 0, sizeof(d->mfm_mark));

    /* Gap 4a + Index mark + Gap 1 */
    for (i = 0; i < 80; i++) {
        d->mfm_buf[pos++] = 0x4E;
    }
    for (i = 0; i < 12; i++) {
        d->mfm_buf[pos++] = 0x00;
    }
    for (i = 0; i < 3; i++) {
        d->mfm_mark[pos] = 1;
        d->mfm_buf[pos++] = 0xC2;
    }
    d->mfm_buf[pos++] = 0xFC;
    for (i = 0; i < 50; i++) {
        d->mfm_buf[pos++] = 0x4E;
    }

    for (sec = 1; sec <= 18; sec++) {
        uint8_t sec_data[512];
        int lba = (d->track * 2 + head) * 18 + (sec - 1);
        uint16_t crc;

        if (blk_pread(d->blk, d->data_offset + (int64_t)lba * 512, 512,
                      sec_data, 0) < 0) {
            memset(sec_data, 0, sizeof(sec_data));
        }

        /* ID field */
        for (i = 0; i < 12; i++) {
            d->mfm_buf[pos++] = 0x00;
        }
        crc = 0xFFFF;
        for (i = 0; i < 3; i++) {
            d->mfm_mark[pos] = 1;
            d->mfm_buf[pos++] = 0xA1;
            crc = mfm_crc16(crc, 0xA1);
        }
        d->mfm_buf[pos++] = 0xFE;
        crc = mfm_crc16(crc, 0xFE);
        d->mfm_buf[pos++] = d->track;
        crc = mfm_crc16(crc, d->track);
        d->mfm_buf[pos++] = head;
        crc = mfm_crc16(crc, head);
        d->mfm_mark[pos] |= 0x04;
        d->mfm_buf[pos++] = (uint8_t)sec;
        crc = mfm_crc16(crc, (uint8_t)sec);
        d->mfm_buf[pos++] = 0x02;
        crc = mfm_crc16(crc, 0x02);
        d->mfm_buf[pos++] = (uint8_t)(crc >> 8);
        d->mfm_buf[pos++] = (uint8_t)(crc & 0xFF);
        /* Mark CRC completion on the 2nd CRC byte */
        d->mfm_mark[pos - 1] |= 0x02;

        /* Gap 2 */
        for (i = 0; i < 22; i++) {
            d->mfm_buf[pos++] = 0x4E;
        }

        /* Data field */
        for (i = 0; i < 12; i++) {
            d->mfm_buf[pos++] = 0x00;
        }
        crc = 0xFFFF;
        for (i = 0; i < 3; i++) {
            d->mfm_mark[pos] = 1;
            d->mfm_buf[pos++] = 0xA1;
            crc = mfm_crc16(crc, 0xA1);
        }
        d->mfm_buf[pos++] = 0xFB;
        crc = mfm_crc16(crc, 0xFB);
        for (i = 0; i < 512; i++) {
            d->mfm_buf[pos++] = sec_data[i];
            crc = mfm_crc16(crc, sec_data[i]);
        }
        d->mfm_buf[pos++] = (uint8_t)(crc >> 8);
        d->mfm_buf[pos++] = (uint8_t)(crc & 0xFF);
        d->mfm_mark[pos - 1] |= 0x02;

        /* Gap 3 */
        for (i = 0; i < 84; i++) {
            d->mfm_buf[pos++] = 0x4E;
        }
    }

    while (pos < 12500) {
        d->mfm_buf[pos++] = 0x4E;
    }

    d->mfm_len = pos;
    d->mfm_pos = 0;
    d->mfm_head = head;
    d->mfm_track_num = d->track;
    d->mfm_valid = true;
}

static uint8_t mac_iwm_active_head(const MacIWMState *s)
{
    if (s->ism_mode) {
        return (s->swim_mode & SWIM_HEDSEL) ? 1 : (s->head_sel & 1);
    }
    return s->head_sel & 1;
}

static MacIWMDrive *mac_iwm_selected_drive(MacIWMState *s, int *out_idx)
{
    int idx;

    if (s->ism_mode) {
        if (s->swim_mode & SWIM_ENBL2) {
            idx = 1;
        } else {
            idx = s->drive_sel ? 1 : 0;
        }
    } else {
        idx = ((s->iwm_latches & (1 << IWMLB_SELECT)) || s->drive_sel) ? 1 : 0;
    }
    if (out_idx) {
        *out_idx = idx;
    }
    return &s->drives[idx];
}

static bool mac_iwm_drive_present(const MacIWMState *s, int idx)
{
    if (idx == 0) {
        return true;
    }
    return s->drives[1].blk != NULL && blk_is_inserted(s->drives[1].blk);
}

static uint8_t mac_iwm_sony_sense(MacIWMState *s, uint8_t ca_sel)
{
    int idx = 0;
    MacIWMDrive *d = mac_iwm_selected_drive(s, &idx);
    bool present = mac_iwm_drive_present(s, idx);

    if (!present) {
        /* No external drive: DRIVE_PRESENT is 1 (active low) */
        return 1;
    }

    switch (ca_sel & 0x0F) {
    case SONY_STEP_STATUS:
        /* 1 = not stepping / ready */
        return 1;
    case SONY_CLEAR_INDEX:
        /* SuperDrive /SWITCHED sense (0 = no disk switch/eject pending) */
        return 0;
    case SONY_MOTOR_ON_CMD:
        /* 0 = motor on, 1 = motor off */
        return d->motor_on ? 0 : 1;
    case SONY_SIDES_OR_MOTOFF:
        /* SEL=0, CA=6: 0 = single-sided 400K drive, 1 = double-sided drive */
        return s->double_sided_drive ? 1 : 0;
    case SONY_DRIVE_OR_EJECT:
        /* 0 = drive installed, 1 = not installed */
        return 0;
    case SONY_TWOMEG_DRIVE:
        /* 1 = 2MB SuperDrive, 0 = 400K/800K drive */
        return s->is_swim ? 1 : 0;
    case SONY_DIR_REG:
        return d->step_dir ? 1 : 0;
    case SONY_DISK_IN:
        /* Refresh insertion state dynamically unless software-ejected */
        if (!d->ejected && !d->inserted && d->blk && blk_is_inserted(d->blk)) {
            mac_iwm_detect_media(d);
        }
        /* 0 = disk inserted, 1 = no disk */
        return d->inserted ? 0 : 1;
    case SONY_WRITE_PROT_MFM:
        /* 0 = write protected, 1 = writable */
        return d->write_protected ? 0 : 1;
    case SONY_TRACK_ZERO:
        /* 0 = track 0, 1 = not track 0 */
        return (d->track == 0) ? 0 : 1;
    case SONY_TACHO:
        /*
         * Tachometer signal while motor is running:
         * - 400K single-sided drives (128K/512K) follow the 64K ROM PWM buffer
         *   (odd bytes of the 370-word sound/PWM buffer at top of RAM - 0x2FF).
         * - 800K/1.44MB drives (Plus/SE/Classic) use zone-dependent CLV RPM.
         */
        if (!d->motor_on) {
            return 0;
        }
        {
            static const int zone_rpm[5] = { 394, 429, 472, 525, 590 };
            int zone = MIN(d->track / 16, 4);
            int64_t rpm_x10 = -1;
            int64_t half_ns;

            if (!s->double_sided_drive) {
                rpm_x10 = mac_iwm_pwm_rpm_x10(s);
            }
            if (rpm_x10 <= 0) {
                rpm_x10 = (int64_t)zone_rpm[zone] * 10;
            }
            half_ns = 5000000000LL / rpm_x10;
            return (qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) / half_ns) & 1;
        }
    case SONY_RDDATA_1:
        return 0;
    case SONY_MFM_MODE_GCR:
        return d->mfm_mode ? 1 : 0;
    case SONY_SEEK_COMPLETE:
        /* 0 = ready / seek complete */
        return 0;
    case SONY_ONEMEG_MEDIA:
        /* 0 = 1.44MB (2MB HD), 1 = 400K/800K (1MB) */
        return d->is_mfm_media ? 0 : 1;
    default:
        return 1;
    }
}

static void mac_iwm_sony_command(MacIWMState *s, uint8_t ca_sel)
{
    int idx = 0;
    MacIWMDrive *d = mac_iwm_selected_drive(s, &idx);
    bool sel = (ca_sel & 0x08) != 0;

    if (!mac_iwm_drive_present(s, idx)) {
        return;
    }

    switch (ca_sel & 0x07) {
    case 0: /* DIRTN = 0 (SEL=0: inward toward track 79) */
        if (!sel) {
            d->step_dir = false;
        }
        break;
    case 4: /* DIRTN = 1 (SEL=0: outward toward track 0) */
        if (!sel) {
            d->step_dir = true;
        }
        break;
    case 1: /* STEP (SEL=0) / SETMFM (SEL=1) */
        if (sel) {
            if (s->is_swim) {
                d->mfm_mode = true;
            }
        } else {
            if (d->step_dir) {
                if (d->track > 0) {
                    d->track--;
                }
            } else {
                if (d->track < 79) {
                    d->track++;
                }
            }
            d->gcr_valid = false;
            d->mfm_valid = false;
        }
        break;
    case 2: /* MOTORON (SEL=0) */
        if (!sel) {
            d->motor_on = true;
        }
        break;
    case 5: /* SETGCR (SEL=1) */
        if (sel) {
            d->mfm_mode = false;
        }
        break;
    case 6: /* MOTOROFF (SEL=0) */
        if (!sel) {
            d->motor_on = false;
        }
        break;
    case 7: /* EJECT (SEL=0) */
        if (!sel) {
            d->inserted = false;
            d->ejected = true;
            d->gcr_valid = false;
            d->mfm_valid = false;
        }
        break;
    default:
        break;
    }
}

static uint8_t mac_iwm_next_gcr_nibble(MacIWMState *s)
{
    MacIWMDrive *d = mac_iwm_selected_drive(s, NULL);
    uint8_t head = mac_iwm_active_head(s);
    uint8_t val;

    if (!d->ejected && !d->inserted && d->blk && blk_is_inserted(d->blk)) {
        mac_iwm_detect_media(d);
    }
    if (!d->inserted || d->is_mfm_media) {
        return 0xFF;
    }
    if (!d->gcr_valid || d->gcr_track_num != d->track || d->gcr_head != head) {
        mac_iwm_build_gcr_track(d, head);
    }
    if (!d->gcr_valid || d->gcr_len == 0) {
        return 0xFF;
    }
    val = d->gcr_buf[d->gcr_pos++];
    if (d->gcr_pos >= d->gcr_len) {
        d->gcr_pos = 0;
    }
    return val;
}

static void mac_iwm_fifo_fill(MacIWMState *s)
{
    MacIWMDrive *d = mac_iwm_selected_drive(s, NULL);
    uint8_t head = mac_iwm_active_head(s);

    if ((s->swim_mode & SWIM_CLFIFO) || !(s->swim_mode & SWIM_ACTION) ||
        (s->swim_mode & SWIM_WRITE_MODE)) {
        return;
    }

    if (!d->ejected && !d->inserted && d->blk && blk_is_inserted(d->blk)) {
        mac_iwm_detect_media(d);
    }
    if (!d->inserted) {
        return;
    }

    if (d->is_mfm_media && !(s->swim_setup & SWIM_S_GCR)) {
        if (!d->mfm_valid || d->mfm_track_num != d->track ||
            d->mfm_head != head) {
            mac_iwm_build_mfm_track(d, head);
        }
        if (s->ism_seeking_mark && d->mfm_valid && d->mfm_len > 0) {
            int scanned = 0;
            while (scanned < d->mfm_len && !(d->mfm_mark[d->mfm_pos] & 1)) {
                d->mfm_pos++;
                if (d->mfm_pos >= d->mfm_len) {
                    d->mfm_pos = 0;
                }
                scanned++;
            }
            if (!(d->mfm_mark[d->mfm_pos] & 1)) {
                return;
            }
            s->ism_seeking_mark = false;
        }
        while (s->fifo_count < 2 && d->mfm_valid && d->mfm_len > 0) {
            uint8_t byte = d->mfm_buf[d->mfm_pos];
            uint8_t mark = d->mfm_mark[d->mfm_pos];

            if (mark & 0x04) {
                s->ism_last_sec = byte;
            }
            d->mfm_pos++;
            if (d->mfm_pos >= d->mfm_len) {
                d->mfm_pos = 0;
            }
            s->fifo_data[s->fifo_count] = byte;
            s->fifo_mark[s->fifo_count] = mark & 1;
            s->fifo_crc[s->fifo_count] = (mark & 2) ? 1 : 0;
            s->fifo_count++;
        }
    } else if (!d->is_mfm_media) {
        if (!d->gcr_valid || d->gcr_track_num != d->track ||
            d->gcr_head != head) {
            mac_iwm_build_gcr_track(d, head);
        }
        while (s->fifo_count < 2 && d->gcr_valid && d->gcr_len > 0) {
            uint8_t byte = d->gcr_buf[d->gcr_pos++];

            if (d->gcr_pos >= d->gcr_len) {
                d->gcr_pos = 0;
            }
            s->fifo_data[s->fifo_count] = byte;
            s->fifo_mark[s->fifo_count] = 0;
            s->fifo_crc[s->fifo_count] = 0;
            s->fifo_count++;
        }
    }
}

static uint8_t mac_iwm_fifo_pop(MacIWMState *s)
{
    uint8_t val = 0;

    mac_iwm_fifo_fill(s);
    if (s->fifo_count > 0) {
        val = s->fifo_data[0];
        s->crc_zero = s->fifo_crc[0] != 0;
        if (s->fifo_count == 2) {
            s->fifo_data[0] = s->fifo_data[1];
            s->fifo_mark[0] = s->fifo_mark[1];
            s->fifo_crc[0] = s->fifo_crc[1];
        }
        s->fifo_count--;
    }
    mac_iwm_fifo_fill(s);
    return val;
}

static void mac_iwm_ism_flush_write(MacIWMState *s)
{
    MacIWMDrive *d = mac_iwm_selected_drive(s, NULL);
    uint8_t head = mac_iwm_active_head(s);
    int i, sec = -1, dam = -1;

    if (!d->inserted || !d->is_mfm_media || d->write_protected ||
        s->ism_wlen < 520) {
        s->ism_wlen = 0;
        s->ism_last_sec = -1;
        return;
    }

    for (i = 0; i + 8 < s->ism_wlen; i++) {
        if (s->ism_wmark[i] && s->ism_wbuf[i] == 0xA1 &&
            s->ism_wbuf[i + 1] == 0xA1 && s->ism_wbuf[i + 2] == 0xA1) {
            if (s->ism_wbuf[i + 3] == 0xFE && i + 7 < s->ism_wlen) {
                sec = s->ism_wbuf[i + 6];
            } else if (s->ism_wbuf[i + 3] == 0xFB &&
                       i + 4 + 512 <= s->ism_wlen) {
                dam = i + 4;
                break;
            }
        }
    }

    if (sec < 0) {
        sec = s->ism_last_sec;
    }
    if (sec >= 1 && sec <= 18 && dam >= 0) {
        int lba = (d->track * 2 + head) * 18 + (sec - 1);
        if (blk_pwrite(d->blk, d->data_offset + (int64_t)lba * 512, 512,
                       s->ism_wbuf + dam, 0) == 0) {
            d->mfm_valid = false;
        }
    }
    s->ism_wlen = 0;
    s->ism_last_sec = -1;
}

static uint64_t mac_iwm_read_iwm(MacIWMState *s, hwaddr addr)
{
    uint8_t latch, bit, reg, ca_sel;
    uint8_t prev = s->iwm_latches;
    MacIWMDrive *d;

    addr >>= REG_SHIFT;
    latch = (addr >> 1) & 7;
    bit = addr & 1;

    if (bit) {
        s->iwm_latches |= (1 << latch);
    } else {
        s->iwm_latches &= ~(1 << latch);
    }

    if (latch == IWMLB_LSTRB && bit && !(prev & (1 << IWMLB_LSTRB))) {
        ca_sel = (s->iwm_latches & 0x07) | ((s->head_sel & 1) << 3);
        mac_iwm_sony_command(s, ca_sel);
    }

    reg = ((s->iwm_latches & 0xC0) >> 5) | ((s->iwm_latches & 0x10) >> 4);
    d = mac_iwm_selected_drive(s, NULL);

    switch (reg) {
    case IWM_READALLONES:
        return 0xFF;
    case IWM_READDATA:
        if (!d->motor_on) {
            return 0xFF;
        }
        return mac_iwm_next_gcr_nibble(s);
    case IWM_READSTATUS0:
    case IWM_READSTATUS1:
        ca_sel = (s->iwm_latches & 0x07) | ((s->head_sel & 1) << 3);
        return (s->iwm_mode & 0x1F) |
               ((s->iwm_latches & (1 << IWMLB_ENABLE)) ? 0x20 : 0) |
               (mac_iwm_sony_sense(s, ca_sel) ? 0x80 : 0);
    case IWM_READWHANDSHAKE0:
    case IWM_READWHANDSHAKE1:
        return 0xC0;
    default:
        return 0xFF;
    }
}

static void mac_iwm_write_iwm(MacIWMState *s, hwaddr addr, uint64_t value)
{
    uint8_t latch, bit, reg, ca_sel;
    uint8_t prev = s->iwm_latches;
    MacIWMDrive *d;

    addr >>= REG_SHIFT;
    latch = (addr >> 1) & 7;
    bit = addr & 1;

    if (bit) {
        s->iwm_latches |= (1 << latch);
    } else {
        s->iwm_latches &= ~(1 << latch);
    }

    if (latch == IWMLB_LSTRB && bit && !(prev & (1 << IWMLB_LSTRB))) {
        ca_sel = (s->iwm_latches & 0x07) | ((s->head_sel & 1) << 3);
        mac_iwm_sony_command(s, ca_sel);
    }

    reg = ((s->iwm_latches & 0xC0) >> 5) | ((s->iwm_latches & 0x10) >> 4);
    d = mac_iwm_selected_drive(s, NULL);

    switch (reg) {
    case IWM_WRITESETMODE:
        s->iwm_mode = (uint8_t)value & 0x1F;
        if (s->is_swim) {
            uint8_t ism_bit = (value & SWIM_ISM_MODE) ? 1 : 0;
            switch (s->iwm_switch) {
            case 0:
                if (ism_bit) {
                    s->iwm_switch = 1;
                }
                break;
            case 1:
                s->iwm_switch = ism_bit ? 1 : 2;
                break;
            case 2:
                s->iwm_switch = ism_bit ? 3 : 0;
                break;
            case 3:
                if (ism_bit) {
                    s->ism_mode = true;
                    s->swim_mode |= SWIM_ISM_MODE;
                    s->iwm_switch = 0;
                } else {
                    s->iwm_switch = 2;
                }
                break;
            }
        }
        break;
    case IWM_WRITEDATA:
        if (d->gcr_wlen < (int)sizeof(d->gcr_wbuf)) {
            d->gcr_wbuf[d->gcr_wlen++] = (uint8_t)value;
            if (d->gcr_wlen >= 710 && (uint8_t)value == 0xFF &&
                d->gcr_wbuf[d->gcr_wlen - 2] == 0xAA &&
                d->gcr_wbuf[d->gcr_wlen - 3] == 0xDE) {
                mac_iwm_decode_gcr_write(d, mac_iwm_active_head(s));
                d->gcr_wlen = 0;
            }
        } else {
            d->gcr_wlen = 0;
        }
        break;
    default:
        break;
    }
}

static uint64_t mac_iwm_read_ism(MacIWMState *s, hwaddr addr)
{
    uint8_t reg = (addr >> REG_SHIFT) & 0x0F;
    uint8_t ca_sel;
    MacIWMDrive *d;

    switch (reg) {
    case SWIM_READ_DATA:
    case SWIM_READ_MARK:
        return mac_iwm_fifo_pop(s);
    case SWIM_READ_ERROR: {
        uint8_t err = s->swim_error;
        s->swim_error = 0;
        return err;
    }
    case SWIM_READ_PARAMETER: {
        uint8_t val = s->swim_pram[s->swim_pram_idx++];
        s->swim_pram_idx &= 0x0F;
        return val;
    }
    case SWIM_READ_PHASE:
        return s->swim_phase;
    case SWIM_READ_SETUP:
        return s->swim_setup;
    case SWIM_READ_STATUS:
        return s->swim_mode | SWIM_ISM_MODE;
    case SWIM_READ_HANDSHAKE: {
        uint8_t hs = 0;

        mac_iwm_fifo_fill(s);
        ca_sel = (s->swim_phase & 0x07) | ((s->head_sel & 1) << 3);
        d = mac_iwm_selected_drive(s, NULL);

        if (s->swim_mode & SWIM_WRITE_MODE) {
            hs |= SWIM_HS_DAT1BYTE | SWIM_HS_DAT2BYTE;
        } else {
            if (s->fifo_count >= 1) {
                hs |= SWIM_HS_DAT1BYTE;
                if (s->fifo_mark[0]) {
                    hs |= SWIM_HS_MARK_BYTE;
                }
            }
            if (s->fifo_count >= 2) {
                hs |= SWIM_HS_DAT2BYTE;
            }
        }
        /* Bit 1 of rHANDSHAKE is CRC error (0 = CRC zero / valid). */
        if (mac_iwm_sony_sense(s, ca_sel)) {
            hs |= SWIM_HS_SENSE;
        }
        if (d->motor_on || (s->swim_mode & SWIM_MOTON)) {
            hs |= SWIM_HS_MOTEN;
        }
        if (s->swim_error) {
            hs |= SWIM_HS_ERROR;
        }
        return hs;
    }
    default:
        return 0;
    }
}

static void mac_iwm_write_ism(MacIWMState *s, hwaddr addr, uint64_t value)
{
    uint8_t reg = (addr >> REG_SHIFT) & 0x0F;
    uint8_t v = (uint8_t)value;

    switch (reg) {
    case SWIM_WRITE_DATA:
        if ((s->swim_mode & SWIM_ACTION) && (s->swim_mode & SWIM_WRITE_MODE) &&
            s->ism_wlen < (int)sizeof(s->ism_wbuf)) {
            s->ism_wmark[s->ism_wlen] = 0;
            s->ism_wbuf[s->ism_wlen++] = v;
        }
        break;
    case SWIM_WRITE_MARK:
        if ((s->swim_mode & SWIM_ACTION) && (s->swim_mode & SWIM_WRITE_MODE) &&
            s->ism_wlen < (int)sizeof(s->ism_wbuf)) {
            s->ism_wmark[s->ism_wlen] = 1;
            s->ism_wbuf[s->ism_wlen++] = v;
        }
        break;
    case SWIM_WRITE_CRC:
        break;
    case SWIM_WRITE_PARAMETER:
        s->swim_pram[s->swim_pram_idx++] = v;
        s->swim_pram_idx &= 0x0F;
        break;
    case SWIM_WRITE_PHASE: {
        uint8_t prev_lstrb = s->swim_phase & 0x08;
        s->swim_phase = v;
        if (!prev_lstrb && (v & 0x08)) {
            uint8_t ca_sel = (v & 0x07) | ((s->head_sel & 1) << 3);
            mac_iwm_sony_command(s, ca_sel);
        }
        break;
    }
    case SWIM_WRITE_SETUP:
        s->swim_setup = v;
        break;
    case SWIM_WRITE_MODE0:
        if (v & SWIM_ACTION) {
            MacIWMDrive *d = mac_iwm_selected_drive(s, NULL);
            d->last_mfm_ns = qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL);
        }
        if ((s->swim_mode & SWIM_WRITE_MODE) && (v & SWIM_ACTION)) {
            mac_iwm_ism_flush_write(s);
        }
        s->swim_mode &= ~v;
        s->swim_pram_idx = 0;
        if ((s->swim_mode & SWIM_CLFIFO) || (v & SWIM_CLFIFO)) {
            s->fifo_count = 0;
            s->crc_zero = false;
            s->ism_seeking_mark = true;
        }
        if (!(s->swim_mode & SWIM_ISM_MODE)) {
            s->ism_mode = false;
            s->drive_sel = 0;
            s->iwm_latches = 0;
        }
        break;
    case SWIM_WRITE_MODE1:
        s->swim_mode |= v;
        if (v & SWIM_CLFIFO) {
            s->fifo_count = 0;
            s->crc_zero = false;
            s->ism_seeking_mark = true;
            s->ism_wlen = 0;
        }
        if (v & SWIM_ACTION) {
            MacIWMDrive *d = mac_iwm_selected_drive(s, NULL);
            int64_t now = qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL);
            if (d->is_mfm_media && d->mfm_valid && d->mfm_len > 0 &&
                d->last_mfm_ns > 0 && now - d->last_mfm_ns >= 2000000LL) {
                int64_t adv = ((now - d->last_mfm_ns) / 16000LL) % d->mfm_len;
                d->mfm_pos = (d->mfm_pos + (int)adv) % d->mfm_len;
            }
            d->last_mfm_ns = now;
        }
        if ((v & SWIM_ACTION) && !(s->swim_mode & SWIM_WRITE_MODE)) {
            mac_iwm_fifo_fill(s);
        }
        break;
    default:
        break;
    }
}

static uint64_t mac_iwm_read(void *opaque, hwaddr addr, unsigned size)
{
    MacIWMState *s = MAC_IWM(opaque);

    if (s->ism_mode) {
        return mac_iwm_read_ism(s, addr);
    }
    return mac_iwm_read_iwm(s, addr);
}

static void mac_iwm_write(void *opaque, hwaddr addr, uint64_t value,
                          unsigned size)
{
    MacIWMState *s = MAC_IWM(opaque);

    if (s->ism_mode) {
        mac_iwm_write_ism(s, addr, value);
    } else {
        mac_iwm_write_iwm(s, addr, value);
    }
}

static const MemoryRegionOps mac_iwm_ops = {
    .read = mac_iwm_read,
    .write = mac_iwm_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 2,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 2,
    },
};

static void mac_iwm_set_head_sel(void *opaque, int n, int level)
{
    MacIWMState *s = MAC_IWM(opaque);
    s->head_sel = level ? 1 : 0;
}

static void mac_iwm_set_drive_sel(void *opaque, int n, int level)
{
    MacIWMState *s = MAC_IWM(opaque);
    s->drive_sel = level ? 1 : 0;
}

static void mac_iwm_reset_hold(Object *obj, ResetType type)
{
    MacIWMState *s = MAC_IWM(obj);
    int i;

    s->iwm_latches = 0;
    s->iwm_mode = 0;
    s->iwm_switch = 0;
    s->ism_mode = false;
    s->swim_phase = 0;
    s->swim_setup = 0;
    s->swim_mode = 0;
    s->swim_error = 0;
    s->swim_pram_idx = 0;
    s->fifo_count = 0;
    s->crc_zero = false;
    s->ism_seeking_mark = true;
    s->ism_wlen = 0;
    s->ism_last_sec = -1;
    s->snd_pg2 = true;

    for (i = 0; i < MAC_IWM_NUM_DRIVES; i++) {
        MacIWMDrive *d = &s->drives[i];
        d->ejected = false;
        d->motor_on = false;
        d->mfm_mode = false;
        d->step_dir = false;
        d->track = 0;
        d->gcr_valid = false;
        d->mfm_valid = false;
        d->gcr_wlen = 0;
        mac_iwm_detect_media(d);
    }
}

static void mac_iwm_realize(DeviceState *dev, Error **errp)
{
    MacIWMState *s = MAC_IWM(dev);
    int i;

    mac_iwm_init_gcr_decode();
    mac_iwm_init_pwm_lfsr();

    for (i = 0; i < MAC_IWM_NUM_DRIVES; i++) {
        if (s->drives[i].blk) {
            uint64_t perm = BLK_PERM_CONSISTENT_READ;
            if (blk_supports_write_perm(s->drives[i].blk)) {
                perm |= BLK_PERM_WRITE;
            }
            blk_set_perm(s->drives[i].blk, perm, BLK_PERM_ALL, &error_abort);
            mac_iwm_detect_media(&s->drives[i]);
        }
    }
}

static void mac_iwm_init(Object *obj)
{
    MacIWMState *s = MAC_IWM(obj);
    SysBusDevice *sbd = SYS_BUS_DEVICE(obj);

    memory_region_init_io(&s->mmio, obj, &mac_iwm_ops, s, "mac-iwm", 0x2000);
    sysbus_init_mmio(sbd, &s->mmio);
    qdev_init_gpio_in_named(DEVICE(obj), mac_iwm_set_head_sel, "head-sel", 1);
    qdev_init_gpio_in_named(DEVICE(obj), mac_iwm_set_drive_sel, "drive-sel", 1);
}

static const VMStateDescription vmstate_mac_iwm = {
    .name = "mac-iwm",
    .version_id = 1,
    .minimum_version_id = 1,
    .fields = (const VMStateField[]) {
        VMSTATE_BOOL(ism_mode, MacIWMState),
        VMSTATE_UINT8(iwm_latches, MacIWMState),
        VMSTATE_UINT8(iwm_mode, MacIWMState),
        VMSTATE_UINT8(swim_phase, MacIWMState),
        VMSTATE_UINT8(swim_setup, MacIWMState),
        VMSTATE_UINT8(swim_mode, MacIWMState),
        VMSTATE_END_OF_LIST(),
    },
};

static const Property mac_iwm_properties[] = {
    DEFINE_PROP_BOOL("is-swim", MacIWMState, is_swim, false),
    DEFINE_PROP_BOOL("double-sided-drive", MacIWMState, double_sided_drive, true),
    DEFINE_PROP_DRIVE("driveA", MacIWMState, drives[0].blk),
    DEFINE_PROP_DRIVE("driveB", MacIWMState, drives[1].blk),
};

static void mac_iwm_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    ResettableClass *rc = RESETTABLE_CLASS(klass);

    dc->realize = mac_iwm_realize;
    dc->vmsd = &vmstate_mac_iwm;
    rc->phases.hold = mac_iwm_reset_hold;
    device_class_set_props(dc, mac_iwm_properties);
}

static const TypeInfo mac_iwm_info = {
    .name = TYPE_MAC_IWM,
    .parent = TYPE_SYS_BUS_DEVICE,
    .instance_size = sizeof(MacIWMState),
    .instance_init = mac_iwm_init,
    .class_init = mac_iwm_class_init,
};

static void mac_iwm_register_types(void)
{
    type_register_static(&mac_iwm_info);
}

type_init(mac_iwm_register_types)
