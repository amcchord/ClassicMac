/*
 * Apple Compact Macintosh family emulation (128K, 512K, Plus, SE, Classic)
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_M68K_MAC_COMPACT_H
#define HW_M68K_MAC_COMPACT_H

#include "hw/core/boards.h"
#include "hw/core/or-irq.h"
#include "hw/char/escc.h"
#include "hw/misc/mos6522.h"
#include "hw/input/adb.h"
#include "hw/block/mac_iwm.h"
#include "hw/scsi/ncr5380.h"
#include "qemu/audio.h"
#include "ui/console.h"
#include "ui/input.h"
#include "qom/object.h"
#include "cpu.h"

#define TYPE_MAC_COMPACT_MACHINE "mac-compact-machine"
OBJECT_DECLARE_TYPE(MacCompactMachineState, MacCompactMachineClass,
                    MAC_COMPACT_MACHINE)

#define TYPE_MAC_COMPACT_VIA "mac-compact-via"
OBJECT_DECLARE_SIMPLE_TYPE(MacCompactVIAState, MAC_COMPACT_VIA)

#define TYPE_MAC_COMPACT_AUDIO "mac-compact-audio"
OBJECT_DECLARE_SIMPLE_TYPE(MacCompactAudioState, MAC_COMPACT_AUDIO)

typedef enum {
    MAC_COMPACT_128K = 0,
    MAC_COMPACT_512K,
    MAC_COMPACT_PLUS,
    MAC_COMPACT_SE,
    MAC_COMPACT_CLASSIC,
} MacCompactModel;

struct MacCompactMachineClass {
    MachineClass parent_class;

    MacCompactModel model;
    uint32_t rom_size;
    uint32_t min_ram_size;
    uint32_t max_ram_size;
    bool has_scsi;
    bool has_adb;
    bool is_swim;
    bool double_sided_drive;
    bool rom_overlay_via;
};

struct MacCompactVIAState {
    MOS6522State parent_obj;

    MemoryRegion via_mem;
    bool has_adb;
    bool overlay_via;
    bool is_classic;

    /* Callbacks into machine state */
    void *machine;
    uint8_t kbd_pb_val;     /* Mouse X2/Y2/SW bits on 128K/512K/Plus */

    /* RTC + 256-byte PRAM */
    uint8_t PRAM[256];
    BlockBackend *blk;
    VMChangeStateEntry *vmstate;
    uint32_t tick_offset;
    uint8_t data_out;
    int data_out_cnt;
    uint8_t data_in;
    uint8_t data_in_cnt;
    uint8_t cmd;
    int wprotect;
    int alt;
    uint8_t last_b;
    uint8_t ora_latch;
    uint8_t orb_latch;

    /* ADB (SE / Classic) */
    ADBBusState adb_bus;
    qemu_irq adb_data_ready;
    int adb_data_in_size;
    int adb_data_in_index;
    int adb_data_out_index;
    uint8_t adb_data_in[128];
    uint8_t adb_data_out[16];
    uint8_t adb_autopoll_cmd;
    bool adb_waiting_sr;

    /* M0110/M0110A keyboard (128K / 512K / Plus) */
    uint8_t kbd_queue[64];
    int kbd_qhead;
    int kbd_qtail;
    int kbd_qcount;
    uint8_t kbd_pending_cmd;
    bool kbd_waiting_shift_in;
    QEMUTimer *kbd_timer;

    /* 1Hz + 60.15Hz timers */
    QEMUTimer *one_second_timer;
    int64_t next_second;
    QEMUTimer *sixty_hz_timer;
    int64_t next_sixty_hz;
    int timer_hack_state;

    /* Outgoing control lines */
    qemu_irq head_sel_irq;
    qemu_irq drive_sel_irq;
    qemu_irq overlay_irq;
    qemu_irq vbl_notify_irq;
};

struct MacCompactAudioState {
    SysBusDevice parent_obj;

    AudioBackend *audio_be;
    SWVoiceOut *voice;
    uint8_t *ram_ptr;
    uint32_t ram_size;
    bool enabled;
    bool page2;
    uint8_t volume;

    uint8_t ring[4096];
    int ring_r;
    int ring_w;
    int ring_count;
};

#define MAC_COMPACT_MAX_RAM_ALIASES 64

struct MacCompactMachineState {
    MachineState parent_obj;

    M68kCPU cpu;
    MacCompactVIAState via1;
    ESCCState escc;
    OrIRQState escc_orgate;
    MacIWMState iwm;
    NCR5380State ncr5380;
    MacCompactAudioState audio;

    MemoryRegion ram;
    MemoryRegion rom;
    MemoryRegion low_container;
    MemoryRegion high_container;
    MemoryRegion ram_low_aliases[MAC_COMPACT_MAX_RAM_ALIASES];
    MemoryRegion ram_high_aliases[MAC_COMPACT_MAX_RAM_ALIASES];
    MemoryRegion rom_low_aliases[MAC_COMPACT_MAX_RAM_ALIASES];
    MemoryRegion rom_aliases[16];
    MemoryRegion scc_wrap;
    MemoryRegion iwm_wrap;
    MemoryRegion via_wrap;
    MemoryRegion unmapped_high;
    MemoryRegion unmapped_rom;

    /* Properties */
    bool rom_disk;

    /* Runtime state */
    bool overlay;
    bool video_page2;
    bool last_page2;
    uint8_t irq_levels;
    QemuConsole *con;
    bool force_full_redraw;
    uint32_t rom_reset_sp;
    uint32_t rom_reset_pc;
    bool rom_vectors_valid;

    /* Classic rom-disk key injection */
    uint32_t vbl_count;
    uint32_t rom_disk_press_vbl;
    bool rom_disk_keys_held;
    bool rom_disk_keys_done;

    /* SCC DCD mouse quadrature wrapper (128K / 512K / Plus) */
    uint8_t scc_reg_ptr[2];
    uint8_t scc_wr1[2];
    uint8_t scc_wr15[2];
    uint8_t scc_wr9;
    bool scc_dcd[2];
    bool scc_extint[2];
    bool escc_irq_level;

    /* Quadrature mouse state (128K / 512K / Plus) */
    int mouse_dx;
    int mouse_dy;
    uint8_t mouse_phase_x;
    uint8_t mouse_phase_y;
    bool mouse_btn_down;
    QEMUTimer *mouse_timer;
    QemuInputHandlerState *mouse_ihs;
    QemuInputHandlerState *kbd_ihs;
};

#endif /* HW_M68K_MAC_COMPACT_H */
