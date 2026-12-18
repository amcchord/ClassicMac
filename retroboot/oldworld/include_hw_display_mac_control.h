/*
 * Apple "Control" onboard framebuffer & RaDACal CLUT definitions
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_DISPLAY_MAC_CONTROL_H
#define HW_DISPLAY_MAC_CONTROL_H

#include "hw/pci/pci_device.h"
#include "qom/object.h"
#include "qemu/timer.h"
#include "ui/console.h"

#define TYPE_MAC_CONTROL "mac-control"
OBJECT_DECLARE_SIMPLE_TYPE(MacControlState, MAC_CONTROL)

#define CONTROL_VRAM_SIZE      (4 * 1024 * 1024)
#define CONTROL_BANK_SIZE      (2 * 1024 * 1024)
#define CONTROL_APERTURE_SIZE  0x04000000U
#define CONTROL_CMAP_BASE      0xF301B000U

struct MacControlState {
    /*< private >*/
    PCIDevice parent_obj;

    /*< public >*/
    MemoryRegion fb_container;
    MemoryRegion vram_mr;
    MemoryRegion bank1_be;
    MemoryRegion bank2_be_contig;
    MemoryRegion bank2_be_probe;
    MemoryRegion bank1_le;
    MemoryRegion bank2_le_contig;
    MemoryRegion bank2_le_probe;
    MemoryRegion ctrl_mr;
    MemoryRegion cmap_mr;
    uint8_t *vram;

    QemuConsole *con;
    QEMUTimer *vbl_timer;
    qemu_irq irq;
    int64_t vbl_period_ns;

    /* Timing & control registers (vswin..hserr + ctrl..intr_stat) */
    uint32_t regs[32];
    uint32_t vcount;
    bool crtc_on;
    bool crtc_was_on;
    bool full_update;

    /* Monitor sense wiring */
    uint32_t mon_sense_val;
    uint16_t default_sense;

    /* RaDACal CLUT state */
    uint8_t clut_addr;
    uint8_t clut_sub;
    uint8_t clut_rgb[256][3];
    uint32_t pal32[256];
    uint8_t radacal_regs[64];
    uint8_t crsr_rgb[8][3];
    uint32_t crsr_pal32[8];

    /* Active display geometry */
    uint32_t width;
    uint32_t height;
    uint32_t depth;
    uint32_t pitch;

    /* Clock params via CUDA I2C 0x50 */
    uint8_t clock_params[4];
};

bool mac_control_i2c_cmd(void *opaque, uint8_t dev_addr, bool has_subaddr,
                         uint8_t subaddr, const uint8_t *tx, int tx_len,
                         bool is_read, uint8_t *rx, int *rx_len);

#endif /* HW_DISPLAY_MAC_CONTROL_H */
