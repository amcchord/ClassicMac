/*
 * Apple Macintosh IWM / SWIM floppy disk controller emulation
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_BLOCK_MAC_IWM_H
#define HW_BLOCK_MAC_IWM_H

#include "hw/core/sysbus.h"
#include "system/block-backend.h"
#include "qom/object.h"

#define TYPE_MAC_IWM "mac-iwm"
OBJECT_DECLARE_SIMPLE_TYPE(MacIWMState, MAC_IWM)

#define MAC_IWM_NUM_DRIVES 2
#define MAC_IWM_GCR_TRACK_MAX 16384
#define MAC_IWM_MFM_TRACK_MAX 16384

typedef struct MacIWMDrive {
    BlockBackend *blk;
    bool inserted;
    bool ejected;
    bool write_protected;
    bool is_mfm_media;      /* 1.44MB HD MFM vs 400K/800K GCR */
    bool double_sided;      /* true for 800K / 1.44MB, false for 400K */
    bool motor_on;
    bool mfm_mode;          /* SuperDrive mode: MFM vs GCR */
    bool step_dir;          /* true = outward (toward track 0), false = inward */
    uint8_t track;          /* 0..79 */
    uint32_t data_offset;   /* 0 for raw, 84 for Disk Copy 4.2 */
    uint32_t tag_offset;    /* offset to 12-byte tags in DC4.2, or 0 */
    uint32_t tacho_count;

    /* GCR track nibble buffer */
    bool gcr_valid;
    uint8_t gcr_head;
    uint8_t gcr_track_num;
    uint8_t gcr_buf[MAC_IWM_GCR_TRACK_MAX];
    int gcr_len;
    int gcr_pos;

    /* GCR write capture buffer */
    uint8_t gcr_wbuf[1024];
    int gcr_wlen;

    /* SWIM ISM MFM/GCR track buffer */
    bool mfm_valid;
    uint8_t mfm_head;
    uint8_t mfm_track_num;
    uint8_t mfm_buf[MAC_IWM_MFM_TRACK_MAX];
    uint8_t mfm_mark[MAC_IWM_MFM_TRACK_MAX];
    int mfm_len;
    int mfm_pos;
    int64_t last_mfm_ns;
} MacIWMDrive;

struct MacIWMState {
    SysBusDevice parent_obj;

    MemoryRegion mmio;
    bool is_swim;
    bool double_sided_drive;
    uint8_t head_sel;       /* External SEL line (VIA1 PA5) */
    uint8_t drive_sel;      /* Internal Drive 2 select (VIA1 PA4 low on SE/Classic) */

    /* IWM state */
    uint8_t iwm_latches;    /* CA0..CA2, LSTRB, ENABLE, SELECT, Q6, Q7 */
    uint8_t iwm_mode;
    uint8_t iwm_switch;     /* Sequence detector to enter SWIM ISM mode */

    /* SWIM ISM state */
    bool ism_mode;
    uint8_t swim_phase;
    uint8_t swim_setup;
    uint8_t swim_mode;
    uint8_t swim_error;
    uint8_t swim_pram[16];
    uint8_t swim_pram_idx;

    /* SWIM 2-byte FIFO */
    uint8_t fifo_data[2];
    uint8_t fifo_mark[2];
    uint8_t fifo_crc[2];
    int fifo_count;
    bool crc_zero;
    bool ism_seeking_mark;

    /* SWIM MFM write state */
    uint8_t ism_wbuf[1024];
    uint8_t ism_wmark[1024];
    int ism_wlen;
    int ism_last_sec;

    uint8_t *ram_ptr;
    uint32_t ram_size;
    bool snd_pg2;

    MacIWMDrive drives[MAC_IWM_NUM_DRIVES];
};

#endif /* HW_BLOCK_MAC_IWM_H */
