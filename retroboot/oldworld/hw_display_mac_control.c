/*
 * Apple "Control" onboard framebuffer & RaDACal CLUT emulation
 * (Power Macintosh 7500/8500 on Chaos VCI bus)
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "hw/core/irq.h"
#include "hw/core/qdev-properties.h"
#include "hw/display/mac_control.h"
#include "hw/pci/pci.h"
#include "migration/vmstate.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "qemu/timer.h"
#include "qemu/units.h"
#include "system/address-spaces.h"
#include "ui/console.h"

#define CONTROL_I2C_CLOCK_ADDR 0x28

/* Control register indices (offset >> 4) */
enum {
    CTRL_REG_VCOUNT    = 0x00,
    CTRL_REG_VSWIN     = 0x01,
    CTRL_REG_VSBLANK   = 0x02,
    CTRL_REG_VEBLANK   = 0x03,
    CTRL_REG_VEWIN     = 0x04,
    CTRL_REG_VESYNC    = 0x05,
    CTRL_REG_VSSYNC    = 0x06,
    CTRL_REG_VPERIOD   = 0x07,
    CTRL_REG_PIPED     = 0x08,
    CTRL_REG_HPERIOD   = 0x09,
    CTRL_REG_HSBLANK   = 0x0A,
    CTRL_REG_HEBLANK   = 0x0B,
    CTRL_REG_HESYNC    = 0x0C,
    CTRL_REG_HSSYNC    = 0x0D,
    CTRL_REG_HEQ       = 0x0E,
    CTRL_REG_HLFLN     = 0x0F,
    CTRL_REG_HSERR     = 0x10,
    CTRL_REG_CNTTST    = 0x11,
    CTRL_REG_CTRL      = 0x12,
    CTRL_REG_START     = 0x13,
    CTRL_REG_PITCH     = 0x14,
    CTRL_REG_MON_SENSE = 0x15,
    CTRL_REG_VRAM_ATTR = 0x16,
    CTRL_REG_MODE      = 0x17,
    CTRL_REG_RFRCNT    = 0x18,
    CTRL_REG_INTR_ENA  = 0x19,
    CTRL_REG_INTR_STAT = 0x1A,
};

#define CTRL_BIT_BLANK     0x400U
#define CTRL_INTR_VBL      0x004U

static void control_update_irq(MacControlState *s)
{
    uint32_t ena = s->regs[CTRL_REG_INTR_ENA] & 0x08U;
    uint32_t stat = s->regs[CTRL_REG_INTR_STAT] & CTRL_INTR_VBL;
    qemu_set_irq(s->irq, !!(ena && stat));
}

static void control_update_vram_map(MacControlState *s)
{
    uint32_t attr = s->regs[CTRL_REG_VRAM_ATTR];
    bool contig_4mb = (attr == 0x51U) || ((attr & 0x40U) != 0);
    bool bank2_probe = (attr == 0x31U);

    memory_region_set_enabled(&s->bank2_be_contig, contig_4mb);
    memory_region_set_enabled(&s->bank2_le_contig, contig_4mb);
    memory_region_set_enabled(&s->bank2_be_probe, bank2_probe);
    memory_region_set_enabled(&s->bank2_le_probe, bank2_probe);
}

static uint32_t control_compute_sense_pins(MacControlState *s, uint32_t val)
{
    /*
     * Apple 3-pin + extended monitor sense emulation (12-bit code):
     *   [11:8] = static pin state when oe_n == 7 (A=bit2, B=bit1, C=bit0)
     *   [5:4]  = [B, C] when pin A (bit 2) is driven low (oe_n == 3)
     *   [3:2]  = [A, C] when pin B (bit 1) is driven low (oe_n == 5)
     *   [1:0]  = [A, B] when pin C (bit 0) is driven low (oe_n == 6)
     * Readback returns pin state in bits [8:6] (A=0x100, B=0x080, C=0x040).
     */
    uint32_t oe_n = (val >> 3) & 7U;
    uint32_t out = val & 7U;
    uint32_t pins = (s->default_sense >> 8) & 7U;

    if (oe_n == 3U && !(out & 4U)) {
        pins &= (s->default_sense >> 4) & 3U;
    } else if (oe_n == 5U && !(out & 2U)) {
        uint32_t ac = (s->default_sense >> 2) & 3U;
        pins &= ((ac & 2U) << 1) | (ac & 1U);
    } else if (oe_n == 6U && !(out & 1U)) {
        pins &= (s->default_sense & 3U) << 1;
    } else {
        for (int i = 0; i < 3; i++) {
            if (!(oe_n & (1U << i)) && !(out & (1U << i))) {
                pins &= ~(1U << i);
            }
        }
    }

    return (pins & 7U) << 6;
}

static inline uint32_t control_pack_rgb(const uint8_t rgb[3])
{
    return 0xFF000000U |
           ((uint32_t)rgb[0] << 16) |
           ((uint32_t)rgb[1] << 8) |
           (uint32_t)rgb[2];
}

static void control_rebuild_palette(MacControlState *s)
{
    for (int i = 0; i < 256; i++) {
        s->pal32[i] = control_pack_rgb(s->clut_rgb[i]);
    }
    for (int i = 0; i < 8; i++) {
        s->crsr_pal32[i] = control_pack_rgb(s->crsr_rgb[i]);
    }
}

static uint32_t control_active_depth(const MacControlState *s)
{
    uint32_t rc = s->radacal_regs[0x20];
    switch (rc & 0x0CU) {
    case 0x04:
        return 16;
    case 0x08:
        return 32;
    default:
        /* Fallback to Control's mode register if radacal_ctrl hasn't been set */
        if (s->regs[CTRL_REG_VRAM_ATTR] == 0x51U) {
            if (s->regs[CTRL_REG_MODE] == 2) {
                return 16;
            }
            if (s->regs[CTRL_REG_MODE] == 1) {
                return 32;
            }
        } else {
            if (s->regs[CTRL_REG_MODE] == 1) {
                return 16;
            }
            if (s->regs[CTRL_REG_MODE] == 0 && (s->regs[CTRL_REG_CTRL] & 0x33U)) {
                return 32;
            }
        }
        return 8;
    }
}

static void control_recompute_mode(MacControlState *s)
{
    uint32_t hsblank = s->regs[CTRL_REG_HSBLANK];
    uint32_t heblank = s->regs[CTRL_REG_HEBLANK];
    uint32_t vsblank = s->regs[CTRL_REG_VSBLANK];
    uint32_t veblank = s->regs[CTRL_REG_VEBLANK];
    uint32_t new_w = 0, new_h = 0;

    if (hsblank > heblank) {
        /* RaDACal bit 6 (0x40) doubles pixels per Control CRTC count (>=1280px). */
        uint32_t mult = (s->radacal_regs[0x20] & 0x40U) ? 4U : 2U;
        new_w = (hsblank - heblank) * mult;
    }
    if (vsblank > veblank) {
        new_h = (vsblank - veblank) / 2U;
    }

    if (new_w < 320 || new_w > 1920 || new_h < 200 || new_h > 1200) {
        new_w = 640;
        new_h = 480;
    }

    s->width = new_w;
    s->height = new_h;
    s->depth = control_active_depth(s);
    s->pitch = s->regs[CTRL_REG_PITCH];
    if (s->pitch < s->width * (s->depth / 8)) {
        s->pitch = s->width * (s->depth / 8);
    }

    if (s->con) {
        DisplaySurface *surface = qemu_console_surface(s->con);
        if (!surface || surface_width(surface) != (int)s->width ||
            surface_height(surface) != (int)s->height ||
            surface_bits_per_pixel(surface) != 32) {
            qemu_console_resize(s->con, s->width, s->height);
        }
    }
    s->full_update = true;
}

static void control_draw_display(void *opaque)
{
    MacControlState *s = MAC_CONTROL(opaque);
    DisplaySurface *surface = qemu_console_surface(s->con);
    uint8_t *dst_base;
    int dst_stride;
    uint32_t fb_off;
    uint32_t row_bytes;
    DirtyBitmapSnapshot *snap;
    int y_start = -1;

    if (!surface || surface_bits_per_pixel(surface) != 32) {
        return;
    }

    dst_base = surface_data(surface);
    dst_stride = surface_stride(surface);

    if (!s->crtc_on) {
        if (s->full_update || s->crtc_was_on) {
            for (uint32_t y = 0; y < s->height; y++) {
                memset(dst_base + y * dst_stride, 0, s->width * 4);
            }
            s->crtc_was_on = false;
            s->full_update = false;
            dpy_gfx_update(s->con, 0, 0, s->width, s->height);
        }
        return;
    }

    if (!s->crtc_was_on) {
        s->crtc_was_on = true;
        s->full_update = true;
    }

    row_bytes = s->width * (s->depth / 8);
    /* Control pads each row by 0x20: 16-byte RaDACal cursor prefix + 16-byte tail. */
    uint32_t h_off = (s->pitch > row_bytes && (s->pitch - row_bytes) <= 0x40)
                     ? ((s->pitch - row_bytes) / 2) : 0;
    fb_off = (s->regs[CTRL_REG_START] + h_off) & (CONTROL_VRAM_SIZE - 1);
    snap = memory_region_snapshot_and_clear_dirty(&s->vram_mr, 0,
                                                  CONTROL_VRAM_SIZE,
                                                  DIRTY_MEMORY_VGA);

    bool hw_crsr = (s->radacal_regs[0x20] & 0x02U) && (h_off >= 16);
    uint32_t crsr_x = ((uint32_t)s->radacal_regs[0x10] << 8) | s->radacal_regs[0x11];

    for (uint32_t y = 0; y < s->height; y++) {
        uint32_t row_off = (fb_off + y * s->pitch) & (CONTROL_VRAM_SIZE - 1);
        uint32_t crsr_off = (s->regs[CTRL_REG_START] + y * s->pitch) &
                            (CONTROL_VRAM_SIZE - 1);
        uint32_t first = MIN(row_bytes, CONTROL_VRAM_SIZE - row_off);
        bool dirty = s->full_update ||
                     memory_region_snapshot_get_dirty(&s->vram_mr, snap,
                                                      row_off, first) ||
                     (first < row_bytes &&
                      memory_region_snapshot_get_dirty(&s->vram_mr, snap,
                                                       0, row_bytes - first)) ||
                     (hw_crsr && crsr_off + 16 <= CONTROL_VRAM_SIZE &&
                      memory_region_snapshot_get_dirty(&s->vram_mr, snap,
                                                       crsr_off, 16));

        if (!dirty) {
            if (y_start >= 0) {
                dpy_gfx_update(s->con, 0, y_start, s->width, y - y_start);
                y_start = -1;
            }
            continue;
        }

        if (y_start < 0) {
            y_start = y;
        }

        uint32_t *dst = (uint32_t *)(dst_base + y * dst_stride);
        if (row_off + row_bytes <= CONTROL_VRAM_SIZE) {
            const uint8_t *src = s->vram + row_off;
            if (s->depth == 32) {
                for (uint32_t x = 0; x < s->width; x++) {
                    uint32_t px = ldl_be_p(src + x * 4);
                    dst[x] = 0xFF000000U | (px & 0x00FFFFFFU);
                }
            } else if (s->depth == 16) {
                for (uint32_t x = 0; x < s->width; x++) {
                    uint16_t c = lduw_be_p(src + x * 2);
                    uint8_t r = ((c >> 10) & 0x1F) << 3;
                    uint8_t g = ((c >> 5) & 0x1F) << 3;
                    uint8_t b = (c & 0x1F) << 3;
                    r |= r >> 5;
                    g |= g >> 5;
                    b |= b >> 5;
                    dst[x] = 0xFF000000U | ((uint32_t)r << 16) |
                             ((uint32_t)g << 8) | b;
                }
            } else {
                for (uint32_t x = 0; x < s->width; x++) {
                    dst[x] = s->pal32[src[x]];
                }
            }
        } else {
            for (uint32_t x = 0; x < s->width; x++) {
                if (s->depth == 32) {
                    uint32_t off = (row_off + x * 4) & (CONTROL_VRAM_SIZE - 4);
                    dst[x] = 0xFF000000U | (ldl_be_p(s->vram + off) & 0x00FFFFFFU);
                } else if (s->depth == 16) {
                    uint32_t off = (row_off + x * 2) & (CONTROL_VRAM_SIZE - 2);
                    uint16_t c = lduw_be_p(s->vram + off);
                    uint8_t r = ((c >> 10) & 0x1F) << 3;
                    uint8_t g = ((c >> 5) & 0x1F) << 3;
                    uint8_t b = (c & 0x1F) << 3;
                    r |= r >> 5;
                    g |= g >> 5;
                    b |= b >> 5;
                    dst[x] = 0xFF000000U | ((uint32_t)r << 16) |
                             ((uint32_t)g << 8) | b;
                } else {
                    uint32_t off = (row_off + x) & (CONTROL_VRAM_SIZE - 1);
                    dst[x] = s->pal32[s->vram[off]];
                }
            }
        }
        if (hw_crsr && crsr_off + 16 <= CONTROL_VRAM_SIZE) {
            const uint8_t *csrc = s->vram + crsr_off;
            for (uint32_t cx = 0; cx < 32; cx++) {
                uint32_t sx = crsr_x + cx;
                if (sx >= s->width) {
                    break;
                }
                uint8_t b = csrc[cx >> 1];
                uint8_t nib = (cx & 1) ? (b & 0x0FU) : (b >> 4);
                if (nib & 0x08U) {
                    dst[sx] = s->crsr_pal32[(nib & 0x07U) ^ 1U];
                } else if (nib & 0x01U) {
                    dst[sx] ^= 0x00FFFFFFU;
                }
            }
        }
    }

    if (y_start >= 0) {
        dpy_gfx_update(s->con, 0, y_start, s->width, s->height - y_start);
    }

    g_free(snap);
    s->full_update = false;
}

static void control_invalidate_display(void *opaque)
{
    MacControlState *s = MAC_CONTROL(opaque);
    s->full_update = true;
}

static const GraphicHwOps control_gfx_ops = {
    .invalidate = control_invalidate_display,
    .gfx_update = control_draw_display,
};

static void control_vbl_tick(void *opaque)
{
    MacControlState *s = MAC_CONTROL(opaque);

    s->vcount = (s->vcount + 1) & 0x3FFU;
    s->regs[CTRL_REG_INTR_STAT] |= CTRL_INTR_VBL;
    control_update_irq(s);
    timer_mod(s->vbl_timer, qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) +
                            s->vbl_period_ns);
}

bool mac_control_i2c_cmd(void *opaque, uint8_t dev_addr, bool has_subaddr,
                         uint8_t subaddr, const uint8_t *tx, int tx_len,
                         bool is_read, uint8_t *rx, int *rx_len)
{
    MacControlState *s = MAC_CONTROL(opaque);

    if (dev_addr == CONTROL_I2C_CLOCK_ADDR) {
        uint8_t reg = has_subaddr ? subaddr : (tx_len >= 1 ? tx[0] : 0);
        if (is_read) {
            rx[0] = (reg < ARRAY_SIZE(s->clock_params)) ? s->clock_params[reg] : 0;
            *rx_len = 1;
            return true;
        }
        if (has_subaddr && tx_len >= 1 && reg < ARRAY_SIZE(s->clock_params)) {
            s->clock_params[reg] = tx[0];
        } else if (!has_subaddr && tx_len >= 2 && tx[0] < ARRAY_SIZE(s->clock_params)) {
            s->clock_params[tx[0]] = tx[1];
        }
        return true;
    }

    if (dev_addr == 0x44 || dev_addr == 0x45) {
        if (is_read) {
            rx[0] = 0x00;
            *rx_len = 1;
        }
        return true;
    }

    qemu_log_mask(LOG_UNIMP, "mac-control: unknown i2c addr 0x%02x read=%d tx_len=%d\n",
                  dev_addr, is_read, tx_len);
    return false;
}

static uint64_t control_regs_read(void *opaque, hwaddr addr, unsigned size)
{
    MacControlState *s = MAC_CONTROL(opaque);
    uint32_t reg = (addr >> 4) & 0x1FU;

    switch (reg) {
    case CTRL_REG_VCOUNT:
        return s->vcount;
    case CTRL_REG_MON_SENSE:
        return s->mon_sense_val;
    default:
        return s->regs[reg];
    }
}

static void control_regs_write(void *opaque, hwaddr addr,
                               uint64_t val64, unsigned size)
{
    MacControlState *s = MAC_CONTROL(opaque);
    uint32_t reg = (addr >> 4) & 0x1FU;
    uint32_t val = (uint32_t)val64;

    switch (reg) {
    case CTRL_REG_VSWIN ... CTRL_REG_HSERR:
        s->regs[reg] = val;
        if (s->crtc_on) {
            control_recompute_mode(s);
        }
        break;
    case CTRL_REG_CTRL:
        s->regs[reg] = val;
        s->crtc_on = ((val & CTRL_BIT_BLANK) == 0) && ((val & 0x33U) != 0);
        if (s->crtc_on) {
            control_recompute_mode(s);
        } else {
            s->full_update = true;
        }
        break;
    case CTRL_REG_START:
        if (s->regs[reg] != val) {
            s->regs[reg] = val;
            s->full_update = true;
        }
        break;
    case CTRL_REG_PITCH:
    case CTRL_REG_MODE:
        if (s->regs[reg] != val) {
            s->regs[reg] = val;
            if (s->crtc_on) {
                control_recompute_mode(s);
            }
        }
        break;
    case CTRL_REG_MON_SENSE:
        s->regs[reg] = val;
        s->mon_sense_val = control_compute_sense_pins(s, val);
        break;
    case CTRL_REG_VRAM_ATTR:
        s->regs[reg] = val;
        control_update_vram_map(s);
        break;
    case CTRL_REG_INTR_ENA:
        if (val & 0x04U) {
            s->regs[CTRL_REG_INTR_STAT] &= ~CTRL_INTR_VBL;
        }
        s->regs[reg] = val;
        control_update_irq(s);
        break;
    case CTRL_REG_INTR_STAT:
        s->regs[reg] &= ~val;
        control_update_irq(s);
        break;
    default:
        s->regs[reg] = val;
        break;
    }
}

static const MemoryRegionOps control_regs_ops = {
    .read = control_regs_read,
    .write = control_regs_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 4,
        .max_access_size = 4,
    },
};

static uint64_t control_cmap_read(void *opaque, hwaddr addr, unsigned size)
{
    MacControlState *s = MAC_CONTROL(opaque);
    uint32_t reg = (addr >> 4) & 0x03U;
    uint8_t val = 0;

    switch (reg) {
    case 0: /* addr */
        val = s->clut_addr;
        break;
    case 1: /* crsr */
        break;
    case 2: /* dat (RaDACal misc) */
        if (s->clut_addr < ARRAY_SIZE(s->radacal_regs)) {
            val = s->radacal_regs[s->clut_addr];
        }
        break;
    case 3: /* lut */
        val = s->clut_rgb[s->clut_addr][s->clut_sub];
        s->clut_sub++;
        if (s->clut_sub >= 3) {
            s->clut_sub = 0;
            s->clut_addr = (s->clut_addr + 1) & 0xFFU;
        }
        break;
    }
    return val;
}

static void control_cmap_write(void *opaque, hwaddr addr,
                               uint64_t val64, unsigned size)
{
    MacControlState *s = MAC_CONTROL(opaque);
    uint32_t reg = (addr >> 4) & 0x03U;
    uint8_t val = (uint8_t)val64;

    switch (reg) {
    case 0: /* addr */
        s->clut_addr = val;
        s->clut_sub = 0;
        break;
    case 1: /* crsr */
        if (s->clut_addr < 8) {
            uint8_t idx = s->clut_addr;
            s->crsr_rgb[idx][s->clut_sub] = val;
            s->clut_sub++;
            if (s->clut_sub >= 3) {
                s->crsr_pal32[idx] = control_pack_rgb(s->crsr_rgb[idx]);
                s->clut_sub = 0;
                s->clut_addr = (s->clut_addr + 1) & 0xFFU;
                s->full_update = true;
            }
        }
        break;
    case 2: /* dat (RaDACal misc) */
        if (s->clut_addr < ARRAY_SIZE(s->radacal_regs)) {
            uint8_t prev = s->radacal_regs[s->clut_addr];
            s->radacal_regs[s->clut_addr] = val;
            if (s->clut_addr == 0x20 && prev != val && s->crtc_on) {
                if ((prev & 0x4CU) != (val & 0x4CU)) {
                    control_recompute_mode(s);
                } else {
                    s->full_update = true;
                }
            } else if ((s->clut_addr == 0x10 || s->clut_addr == 0x11) &&
                       prev != val) {
                s->full_update = true;
            }
        }
        break;
    case 3: /* lut */
        s->clut_rgb[s->clut_addr][s->clut_sub] = val;
        s->clut_sub++;
        if (s->clut_sub >= 3) {
            uint8_t idx = s->clut_addr;
            s->pal32[idx] = control_pack_rgb(s->clut_rgb[idx]);
            s->clut_sub = 0;
            s->clut_addr = (s->clut_addr + 1) & 0xFFU;
            s->full_update = true;
        }
        break;
    }
}

static const MemoryRegionOps control_cmap_ops = {
    .read = control_cmap_read,
    .write = control_cmap_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 1,
    },
};

static void control_reset(DeviceState *dev)
{
    MacControlState *s = MAC_CONTROL(dev);

    pci_set_word(PCI_DEVICE(dev)->config + PCI_COMMAND, PCI_COMMAND_MEMORY);
    memset(s->regs, 0, sizeof(s->regs));
    s->regs[CTRL_REG_CTRL] = CTRL_BIT_BLANK;
    s->regs[CTRL_REG_VRAM_ATTR] = 0x51U;
    s->vcount = 0;
    s->crtc_on = false;
    s->crtc_was_on = false;
    s->full_update = true;
    s->mon_sense_val = control_compute_sense_pins(s, 0x3FU);
    s->clut_addr = 0;
    s->clut_sub = 0;
    memset(s->clut_rgb, 0, sizeof(s->clut_rgb));
    memset(s->crsr_rgb, 0, sizeof(s->crsr_rgb));
    control_rebuild_palette(s);
    memset(s->radacal_regs, 0, sizeof(s->radacal_regs));
    s->width = 640;
    s->height = 480;
    s->depth = 8;
    s->pitch = 640;
    memset(s->clock_params, 0, sizeof(s->clock_params));
    control_update_vram_map(s);
    control_update_irq(s);
}

static void control_write_config(PCIDevice *d, uint32_t address,
                                 uint32_t val, int len)
{
    uint16_t cmd = pci_get_word(d->config + PCI_COMMAND);
    if (!(cmd & PCI_COMMAND_MEMORY)) {
        pci_set_word(d->config + PCI_COMMAND, cmd | PCI_COMMAND_MEMORY);
    }
    pci_default_write_config(d, address, val, len);
    cmd = pci_get_word(d->config + PCI_COMMAND);
    if (!(cmd & PCI_COMMAND_MEMORY)) {
        pci_set_word(d->config + PCI_COMMAND, cmd | PCI_COMMAND_MEMORY);
    }
}

static void control_realize(PCIDevice *d, Error **errp)
{
    MacControlState *s = MAC_CONTROL(d);
    DeviceState *dev = DEVICE(d);

    qdev_init_gpio_out(dev, &s->irq, 1);

    memory_region_init_ram(&s->vram_mr, OBJECT(d), "mac-control.vram",
                           CONTROL_VRAM_SIZE, errp);
    if (*errp) {
        return;
    }
    memory_region_set_log(&s->vram_mr, true, DIRTY_MEMORY_VGA);
    s->vram = memory_region_get_ram_ptr(&s->vram_mr);

    memory_region_init(&s->fb_container, OBJECT(d), "mac-control.fb",
                       CONTROL_APERTURE_SIZE);

    /* Big-endian aperture (+0x800000) and direct base aperture (+0x000000) */
    memory_region_init_alias(&s->bank1_be, OBJECT(d), "mac-control.b1-be",
                             &s->vram_mr, 0, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0x800000, &s->bank1_be);

    memory_region_init_alias(&s->bank2_be_contig, OBJECT(d),
                             "mac-control.b2-be-contig",
                             &s->vram_mr, CONTROL_BANK_SIZE, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0xA00000, &s->bank2_be_contig);

    memory_region_init_alias(&s->bank2_be_probe, OBJECT(d),
                             "mac-control.b2-be-probe",
                             &s->vram_mr, CONTROL_BANK_SIZE, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0xE00000, &s->bank2_be_probe);

    memory_region_init_alias(&s->bank1_le, OBJECT(d), "mac-control.b1-le",
                             &s->vram_mr, 0, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0x000000, &s->bank1_le);

    memory_region_init_alias(&s->bank2_le_contig, OBJECT(d),
                             "mac-control.b2-le-contig",
                             &s->vram_mr, CONTROL_BANK_SIZE, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0x200000, &s->bank2_le_contig);

    memory_region_init_alias(&s->bank2_le_probe, OBJECT(d),
                             "mac-control.b2-le-probe",
                             &s->vram_mr, CONTROL_BANK_SIZE, CONTROL_BANK_SIZE);
    memory_region_add_subregion(&s->fb_container, 0x600000, &s->bank2_le_probe);

    memory_region_init_io(&s->ctrl_mr, OBJECT(d), &control_regs_ops, s,
                          "mac-control.regs", 0x1000);
    memory_region_init_io(&s->cmap_mr, OBJECT(d), &control_cmap_ops, s,
                          "mac-control.cmap", 0x1000);

    pci_register_bar(d, 1, PCI_BASE_ADDRESS_SPACE_MEMORY, &s->ctrl_mr);
    pci_register_bar(d, 2, PCI_BASE_ADDRESS_SPACE_MEMORY, &s->fb_container);

    /* RaDACal CLUT sits at fixed physical address 0xF301B000 */
    memory_region_add_subregion_overlap(get_system_memory(),
                                        CONTROL_CMAP_BASE, &s->cmap_mr, 1);

    s->con = graphic_console_init(dev, 0, &control_gfx_ops, s);
    s->width = 640;
    s->height = 480;
    s->full_update = true;
    qemu_console_resize(s->con, s->width, s->height);

    s->vbl_period_ns = NANOSECONDS_PER_SECOND / 60;
    s->vbl_timer = timer_new_ns(QEMU_CLOCK_VIRTUAL, control_vbl_tick, s);
    timer_mod(s->vbl_timer, qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) +
                            s->vbl_period_ns);
}

static const Property control_properties[] = {
    DEFINE_PROP_UINT16("monitor-sense", MacControlState, default_sense, 0x717U),
};

static int control_post_load(void *opaque, int version_id)
{
    MacControlState *s = MAC_CONTROL(opaque);
    control_rebuild_palette(s);
    control_update_vram_map(s);
    s->full_update = true;
    return 0;
}

static const VMStateDescription vmstate_mac_control = {
    .name = "mac-control",
    .version_id = 1,
    .minimum_version_id = 1,
    .post_load = control_post_load,
    .fields = (const VMStateField[]) {
        VMSTATE_PCI_DEVICE(parent_obj, MacControlState),
        VMSTATE_UINT32_ARRAY(regs, MacControlState, 32),
        VMSTATE_UINT8(clut_addr, MacControlState),
        VMSTATE_UINT8_ARRAY(radacal_regs, MacControlState, 64),
        VMSTATE_END_OF_LIST()
    }
};

static void control_class_init(ObjectClass *klass, const void *data)
{
    PCIDeviceClass *pdc = PCI_DEVICE_CLASS(klass);
    DeviceClass *dc = DEVICE_CLASS(klass);

    pdc->realize = control_realize;
    pdc->config_write = control_write_config;
    pdc->vendor_id = 0x106B;
    pdc->device_id = 0x0003;
    pdc->class_id = PCI_CLASS_DISPLAY_OTHER;
    pdc->revision = 0x00;
    device_class_set_legacy_reset(dc, control_reset);
    dc->vmsd = &vmstate_mac_control;
    device_class_set_props(dc, control_properties);
    set_bit(DEVICE_CATEGORY_DISPLAY, dc->categories);
}

static const TypeInfo control_info = {
    .name          = TYPE_MAC_CONTROL,
    .parent        = TYPE_PCI_DEVICE,
    .instance_size = sizeof(MacControlState),
    .class_init    = control_class_init,
    .interfaces = (const InterfaceInfo[]) {
        { INTERFACE_CONVENTIONAL_PCI_DEVICE },
        { },
    },
};

static void control_register_types(void)
{
    type_register_static(&control_info);
}

type_init(control_register_types)
