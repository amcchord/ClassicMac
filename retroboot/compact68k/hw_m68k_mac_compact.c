/*
 * Apple Compact Macintosh family emulation (128K, 512K, Plus, SE, Classic)
 *
 * Emulates the 24-bit MC68000 Macintosh architecture:
 *   - 512x342 1-bit mono framebuffer (main & alternate buffer via VIA PA6)
 *   - 6522 VIA (0xEFE1FE, 60.15 Hz VBL, 1 Hz RTC + PRAM)
 *   - Z8530 SCC (0x800000..0xBFFFFF, with DCD quadrature mouse interrupts)
 *   - IWM / SWIM floppy controller (0xDFE1FF)
 *   - NCR 5380 SCSI controller with pseudo-DMA (0x580000, Plus/SE/Classic)
 *   - M0110/M0110A VIA keyboard + quadrature mouse (128K/512K/Plus)
 *   - ADB keyboard + mouse (SE/Classic), plus Classic System 6.0.3 ROM disk
 *   - Classic 22.255 kHz PWM audio output
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qemu/units.h"
#include "qemu/datadir.h"
#include "qemu/cutils.h"
#include "qemu/error-report.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "qemu/timer.h"
#include "qapi/error.h"
#include "exec/target_page.h"
#include "system/address-spaces.h"
#include "system/block-backend.h"
#include "system/qtest.h"
#include "system/reset.h"
#include "system/rtc.h"
#include "system/runstate.h"
#include "system/system.h"
#include "hw/core/boards.h"
#include "hw/core/irq.h"
#include "hw/core/loader.h"
#include "hw/core/nmi.h"
#include "hw/core/qdev-properties.h"
#include "hw/core/qdev-properties-system.h"
#include "hw/core/sysbus.h"
#include "hw/m68k/mac_compact.h"
#include "migration/vmstate.h"
#include "ui/console.h"
#include "ui/input.h"

#define MAC_CLOCK                   3686400
#define VIA_TIMER_FREQ              783360
#define VIA_60HZ_TIMER_PERIOD_NS    16625800
#define RTC_OFFSET                  2082844800

#define MAC_COMPACT_SCREEN_W        512
#define MAC_COMPACT_SCREEN_H        342
#define MAC_COMPACT_SCREEN_STRIDE   (MAC_COMPACT_SCREEN_W / 8)
#define MAC_COMPACT_SCREEN_BYTES    (MAC_COMPACT_SCREEN_STRIDE * MAC_COMPACT_SCREEN_H)

#define MAC_COMPACT_ROM_ADDR        0x400000
#define MAC_COMPACT_ROM_WIN_SIZE    0x100000
#define MAC_COMPACT_SCSI_ADDR       0x580000
#define MAC_COMPACT_HIGH_RAM_ADDR   0x600000
#define MAC_COMPACT_HIGH_RAM_SIZE   0x200000
#define MAC_COMPACT_SCC_ADDR        0x800000
#define MAC_COMPACT_SCC_SIZE        0x400000
#define MAC_COMPACT_IWM_ADDR        0xC00000
#define MAC_COMPACT_IWM_SIZE        0x200000
#define MAC_COMPACT_VIA_ADDR        0xE80000
#define MAC_COMPACT_VIA_SIZE        0x080000

/* VIA 1 IRQ bits */
#define VIA1_IRQ_ONE_SECOND_BIT     CA2_INT_BIT
#define VIA1_IRQ_60HZ_BIT           CA1_INT_BIT
#define VIA1_IRQ_KBD_READY_BIT      SR_INT_BIT
#define VIA1_IRQ_ADB_DATA_BIT       CB2_INT_BIT
#define VIA1_IRQ_ADB_CLOCK_BIT      CB1_INT_BIT

/* VIA Port A bits */
#define VIA1A_vSccWrReq             0x80
#define VIA1A_vPage2                0x40
#define VIA1A_vHeadSel              0x20
#define VIA1A_vOverlay              0x10
#define VIA1A_vSndPg2               0x08
#define VIA1A_vSndVol               0x07

/* VIA Port B bits */
#define VIA1B_vSound                0x80
#define VIA1B_vH4                   0x40
#define VIA1B_vY2                   0x20
#define VIA1B_vX2                   0x10
#define VIA1B_vSW                   0x08
#define VIA1B_vADBS2                0x20
#define VIA1B_vADBS1                0x10
#define VIA1B_vADBInt               0x08
#define VIA1B_vRTCEnb               0x04
#define VIA1B_vRTCClk               0x02
#define VIA1B_vRTCData              0x01

#define VIA1B_vADB_StateMask        (VIA1B_vADBS1 | VIA1B_vADBS2)
#define VIA1B_vADB_StateShift       4
#define VIA1ACR_vShiftOut           0x10

#define ADB_STATE_NEW               0
#define ADB_STATE_EVEN              1
#define ADB_STATE_ODD               2
#define ADB_STATE_IDLE              3

/* PWM Audio */
#define MAC_PWM_FREQ                22255
#define MAC_PWM_SAMPLES_PER_FRAME   370

enum {
    REG_0,
    REG_1,
    REG_2,
    REG_3,
    REG_TEST,
    REG_WPROTECT,
    REG_PRAM_ADDR,
    REG_PRAM_ADDR_LAST = REG_PRAM_ADDR + 19,
    REG_PRAM_SECT,
    REG_PRAM_SECT_LAST = REG_PRAM_SECT + 7,
    REG_INVALID,
    REG_EMPTY = 0xff,
};

/*
 * Classic M0110/M0110A keycode table (raw 6-bit keycode; encoded on wire as
 * (code << 1) | 1, with bit 7 set on key-up).
 */
static uint8_t mac_m0110_keycode(QKeyCode qcode)
{
    switch (qcode) {
    case Q_KEY_CODE_A: return 0x00;
    case Q_KEY_CODE_S: return 0x01;
    case Q_KEY_CODE_D: return 0x02;
    case Q_KEY_CODE_F: return 0x03;
    case Q_KEY_CODE_H: return 0x04;
    case Q_KEY_CODE_G: return 0x05;
    case Q_KEY_CODE_Z: return 0x06;
    case Q_KEY_CODE_X: return 0x07;
    case Q_KEY_CODE_C: return 0x08;
    case Q_KEY_CODE_V: return 0x09;
    case Q_KEY_CODE_B: return 0x0B;
    case Q_KEY_CODE_Q: return 0x0C;
    case Q_KEY_CODE_W: return 0x0D;
    case Q_KEY_CODE_E: return 0x0E;
    case Q_KEY_CODE_R: return 0x0F;
    case Q_KEY_CODE_Y: return 0x10;
    case Q_KEY_CODE_T: return 0x11;
    case Q_KEY_CODE_1: return 0x12;
    case Q_KEY_CODE_2: return 0x13;
    case Q_KEY_CODE_3: return 0x14;
    case Q_KEY_CODE_4: return 0x15;
    case Q_KEY_CODE_6: return 0x16;
    case Q_KEY_CODE_5: return 0x17;
    case Q_KEY_CODE_EQUAL: return 0x18;
    case Q_KEY_CODE_9: return 0x19;
    case Q_KEY_CODE_7: return 0x1A;
    case Q_KEY_CODE_MINUS: return 0x1B;
    case Q_KEY_CODE_8: return 0x1C;
    case Q_KEY_CODE_0: return 0x1D;
    case Q_KEY_CODE_BRACKET_RIGHT: return 0x1E;
    case Q_KEY_CODE_O: return 0x1F;
    case Q_KEY_CODE_U: return 0x20;
    case Q_KEY_CODE_BRACKET_LEFT: return 0x21;
    case Q_KEY_CODE_I: return 0x22;
    case Q_KEY_CODE_P: return 0x23;
    case Q_KEY_CODE_RET: return 0x24;
    case Q_KEY_CODE_L: return 0x25;
    case Q_KEY_CODE_J: return 0x26;
    case Q_KEY_CODE_APOSTROPHE: return 0x27;
    case Q_KEY_CODE_K: return 0x28;
    case Q_KEY_CODE_SEMICOLON: return 0x29;
    case Q_KEY_CODE_BACKSLASH: return 0x2A;
    case Q_KEY_CODE_COMMA: return 0x2B;
    case Q_KEY_CODE_SLASH: return 0x2C;
    case Q_KEY_CODE_N: return 0x2D;
    case Q_KEY_CODE_M: return 0x2E;
    case Q_KEY_CODE_DOT: return 0x2F;
    case Q_KEY_CODE_TAB: return 0x30;
    case Q_KEY_CODE_SPC: return 0x31;
    case Q_KEY_CODE_GRAVE_ACCENT: return 0x32;
    case Q_KEY_CODE_BACKSPACE: return 0x33;
    case Q_KEY_CODE_META_L:
    case Q_KEY_CODE_META_R: return 0x37;
    case Q_KEY_CODE_SHIFT:
    case Q_KEY_CODE_SHIFT_R: return 0x38;
    case Q_KEY_CODE_CAPS_LOCK: return 0x39;
    case Q_KEY_CODE_ALT:
    case Q_KEY_CODE_ALT_R: return 0x3A;
    default: return 0xFF;
    }
}

/* ---------- Classic PWM Audio ---------- */

static void mac_compact_audio_out_cb(void *opaque, int free_b)
{
    MacCompactAudioState *s = MAC_COMPACT_AUDIO(opaque);
    uint8_t buf[1024];

    while (free_b > 0) {
        int chunk = MIN(free_b, (int)sizeof(buf));
        int i;

        if (!s->enabled || s->volume == 0 || s->ring_count == 0) {
            memset(buf, 0x80, chunk);
        } else {
            for (i = 0; i < chunk; i++) {
                if (s->ring_count > 0) {
                    buf[i] = s->ring[s->ring_r];
                    s->ring_r = (s->ring_r + 1) % (int)sizeof(s->ring);
                    s->ring_count--;
                } else {
                    buf[i] = 0x80;
                }
            }
        }

        audio_be_write(s->audio_be, s->voice, buf, chunk);
        free_b -= chunk;
    }
}

static void mac_compact_audio_push_frame(MacCompactAudioState *s)
{
    uint32_t offset;
    int i;

    if (!s->voice || !s->ram_ptr || !s->enabled || s->volume == 0) {
        return;
    }

    if (s->page2) {
        if (s->ram_size < 0x300) {
            return;
        }
        offset = s->ram_size - 0x300;
    } else {
        if (s->ram_size < 0x5F00) {
            return;
        }
        offset = s->ram_size - 0x5F00;
    }

    for (i = 0; i < MAC_PWM_SAMPLES_PER_FRAME; i++) {
        uint8_t raw = s->ram_ptr[offset + i * 2];
        int32_t centered = (int32_t)raw - 128;
        int32_t scaled = (centered * s->volume) / 7;
        uint8_t out = (uint8_t)CLAMP(scaled + 128, 0, 255);

        if (s->ring_count < (int)sizeof(s->ring)) {
            s->ring[s->ring_w] = out;
            s->ring_w = (s->ring_w + 1) % (int)sizeof(s->ring);
            s->ring_count++;
        }
    }
}

static void mac_compact_audio_update_ctrl(MacCompactAudioState *s, bool enabled,
                                          bool page2, uint8_t volume)
{
    bool prev_active = s->enabled && s->volume > 0;
    bool next_active;

    s->enabled = enabled;
    s->page2 = page2;
    s->volume = volume & 0x07;
    next_active = s->enabled && s->volume > 0;

    if (s->voice && prev_active != next_active) {
        if (!next_active) {
            s->ring_r = 0;
            s->ring_w = 0;
            s->ring_count = 0;
        }
        audio_be_set_active_out(s->audio_be, s->voice, next_active ? 1 : 0);
    }
}

static void mac_compact_audio_reset_hold(Object *obj, ResetType type)
{
    MacCompactAudioState *s = MAC_COMPACT_AUDIO(obj);

    s->enabled = false;
    s->page2 = true;
    s->volume = 0;
    s->ring_r = 0;
    s->ring_w = 0;
    s->ring_count = 0;
    if (s->voice) {
        audio_be_set_active_out(s->audio_be, s->voice, 0);
    }
}

static void mac_compact_audio_realize(DeviceState *dev, Error **errp)
{
    MacCompactAudioState *s = MAC_COMPACT_AUDIO(dev);
    struct audsettings as;

    if (!audio_be_check(&s->audio_be, errp)) {
        return;
    }

    as.freq = MAC_PWM_FREQ;
    as.nchannels = 1;
    as.fmt = AUDIO_FORMAT_U8;
    as.big_endian = HOST_BIG_ENDIAN;

    s->voice = audio_be_open_out(s->audio_be, s->voice, "mac-compact.pwm", s,
                                 mac_compact_audio_out_cb, &as);
    if (!s->voice) {
        error_setg(errp, "Initializing compact Mac PWM audio failed");
        return;
    }
}

static const Property mac_compact_audio_properties[] = {
    DEFINE_AUDIO_PROPERTIES(MacCompactAudioState, audio_be),
};

static void mac_compact_audio_class_init(ObjectClass *oc, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(oc);
    ResettableClass *rc = RESETTABLE_CLASS(oc);

    dc->realize = mac_compact_audio_realize;
    rc->phases.hold = mac_compact_audio_reset_hold;
    device_class_set_props(dc, mac_compact_audio_properties);
}

/* ---------- VIA 1 (RTC, PRAM, VBL, Keyboard/ADB, Overlay, HeadSel) ---------- */

static void via1_sixty_hz_update(MacCompactVIAState *v1s)
{
    v1s->next_sixty_hz = (qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) +
                          VIA_60HZ_TIMER_PERIOD_NS) /
                         VIA_60HZ_TIMER_PERIOD_NS * VIA_60HZ_TIMER_PERIOD_NS;
    timer_mod(v1s->sixty_hz_timer, v1s->next_sixty_hz);
}

static void via1_one_second_update(MacCompactVIAState *v1s)
{
    v1s->next_second = (qemu_clock_get_ms(QEMU_CLOCK_VIRTUAL) + 1000) /
                       1000 * 1000;
    timer_mod(v1s->one_second_timer, v1s->next_second);
}

static void via1_sixty_hz(void *opaque)
{
    MacCompactVIAState *v1s = opaque;
    MOS6522State *s = MOS6522(v1s);
    qemu_irq irq = qdev_get_gpio_in(DEVICE(s), VIA1_IRQ_60HZ_BIT);

    qemu_irq_lower(irq);
    qemu_irq_raise(irq);
    qemu_irq_pulse(v1s->vbl_notify_irq);

    via1_sixty_hz_update(v1s);
}

static void via1_one_second(void *opaque)
{
    MacCompactVIAState *v1s = opaque;
    MOS6522State *s = MOS6522(v1s);
    qemu_irq irq = qdev_get_gpio_in(DEVICE(s), VIA1_IRQ_ONE_SECOND_BIT);

    qemu_irq_lower(irq);
    qemu_irq_raise(irq);

    via1_one_second_update(v1s);
}

static void pram_update(MacCompactVIAState *v1s)
{
    if (v1s->blk) {
        if (blk_pwrite(v1s->blk, 0, sizeof(v1s->PRAM), v1s->PRAM, 0) < 0) {
            qemu_log("mac_compact_via: cannot write PRAM\n");
        }
    }
}

static int via1_rtc_compact_cmd(uint8_t value)
{
    uint8_t read = value & 0x80;

    value &= 0x7f;

    if ((value & 0x78) == 0x38) {
        return read | (REG_PRAM_SECT + (value & 0x07));
    }
    if ((value & 0x03) == 0x01) {
        value >>= 2;
        if ((value & 0x18) == 0) {
            return read | (REG_0 + (value & 0x03));
        } else if ((value == 0x0c) && !read) {
            return REG_TEST;
        } else if ((value == 0x0d) && !read) {
            return REG_WPROTECT;
        } else if ((value & 0x1c) == 0x08) {
            return read | (REG_PRAM_ADDR + 0x10 + (value & 0x03));
        } else if ((value & 0x10) == 0x10) {
            return read | (REG_PRAM_ADDR + (value & 0x0f));
        }
    }
    return REG_INVALID;
}

static void via1_rtc_update(MacCompactVIAState *v1s)
{
    MOS6522State *s = MOS6522(v1s);
    int cmd, sector, addr;
    uint32_t t;

    if (s->b & VIA1B_vRTCEnb) {
        v1s->data_out_cnt = 0;
        v1s->data_in_cnt = 0;
        v1s->cmd = REG_EMPTY;
        v1s->alt = REG_EMPTY;
        return;
    }

    if (s->dirb & VIA1B_vRTCData) {
        if (!(v1s->last_b & VIA1B_vRTCClk) && (s->b & VIA1B_vRTCClk)) {
            v1s->data_out <<= 1;
            v1s->data_out |= s->b & VIA1B_vRTCData;
            v1s->data_out_cnt++;
        }
    } else {
        if ((v1s->last_b & VIA1B_vRTCClk) && !(s->b & VIA1B_vRTCClk) &&
            v1s->data_in_cnt) {
            s->b = (s->b & ~VIA1B_vRTCData) |
                   ((v1s->data_in >> 7) & VIA1B_vRTCData);
            v1s->data_in <<= 1;
            v1s->data_in_cnt--;
        }
        return;
    }

    if (v1s->data_out_cnt != 8) {
        return;
    }

    v1s->data_out_cnt = 0;

    if (v1s->cmd == REG_EMPTY) {
        cmd = via1_rtc_compact_cmd(v1s->data_out);
        if (cmd == REG_INVALID) {
            return;
        }

        if (cmd & 0x80) {
            switch (cmd & 0x7f) {
            case REG_0 ... REG_3:
                t = v1s->tick_offset +
                    (uint32_t)(qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) /
                               NANOSECONDS_PER_SECOND);
                v1s->data_in = (t >> ((cmd & 0x03) << 3)) & 0xff;
                v1s->data_in_cnt = 8;
                break;
            case REG_PRAM_ADDR ... REG_PRAM_ADDR_LAST:
                v1s->data_in = v1s->PRAM[(cmd & 0x7f) - REG_PRAM_ADDR];
                v1s->data_in_cnt = 8;
                break;
            case REG_PRAM_SECT ... REG_PRAM_SECT_LAST:
                v1s->cmd = cmd;
                break;
            default:
                break;
            }
            return;
        }

        if (cmd == REG_WPROTECT || !v1s->wprotect) {
            v1s->cmd = cmd;
        }
        return;
    }

    if (v1s->alt == REG_EMPTY) {
        switch (v1s->cmd & 0x7f) {
        case REG_0 ... REG_3:
            v1s->cmd = REG_EMPTY;
            break;
        case REG_TEST:
            v1s->cmd = REG_EMPTY;
            break;
        case REG_WPROTECT:
            v1s->wprotect = !!(v1s->data_out & 0x80);
            v1s->cmd = REG_EMPTY;
            break;
        case REG_PRAM_ADDR ... REG_PRAM_ADDR_LAST:
            v1s->PRAM[v1s->cmd - REG_PRAM_ADDR] = v1s->data_out;
            pram_update(v1s);
            v1s->cmd = REG_EMPTY;
            break;
        case REG_PRAM_SECT ... REG_PRAM_SECT_LAST:
            addr = (v1s->data_out >> 2) & 0x1f;
            sector = (v1s->cmd & 0x7f) - REG_PRAM_SECT;
            if (v1s->cmd & 0x80) {
                v1s->data_in = v1s->PRAM[sector * 32 + addr];
                v1s->data_in_cnt = 8;
                v1s->cmd = REG_EMPTY;
            } else {
                v1s->alt = addr;
            }
            break;
        default:
            v1s->cmd = REG_EMPTY;
            break;
        }
        return;
    }

    sector = v1s->cmd - REG_PRAM_SECT;
    if (sector >= 0 && sector < 8) {
        v1s->PRAM[sector * 32 + v1s->alt] = v1s->data_out;
        pram_update(v1s);
    }
    v1s->alt = REG_EMPTY;
    v1s->cmd = REG_EMPTY;
}

/* ADB on SE / Classic */

static void adb_via_poll(void *opaque)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);
    MOS6522State *s = MOS6522(v1s);
    ADBBusState *adb_bus = &v1s->adb_bus;
    uint8_t obuf[9];
    uint8_t *data = &s->sr;
    int olen;

    if (!v1s->has_adb || adb_bus->autopoll_mask == 0) {
        return;
    }

    adb_autopoll_block(adb_bus);

    if (v1s->adb_data_in_size > 0 && v1s->adb_data_in_index == 0) {
        *data = v1s->adb_data_out[0];
        s->b &= ~VIA1B_vADBInt;
        qemu_irq_raise(v1s->adb_data_ready);
    } else {
        v1s->adb_data_in_index = 0;
        v1s->adb_data_out_index = 0;
        olen = adb_poll(adb_bus, obuf, adb_bus->autopoll_mask);

        if (olen > 0) {
            *data = obuf[0];
            olen--;
            memcpy(v1s->adb_data_in, &obuf[1], olen);
            v1s->adb_data_in_size = olen;
            s->b &= ~VIA1B_vADBInt;
            qemu_irq_raise(v1s->adb_data_ready);
        } else {
            *data = v1s->adb_autopoll_cmd;
            obuf[0] = 0xff;
            obuf[1] = 0xff;
            olen = 2;
            memcpy(v1s->adb_data_in, obuf, olen);
            v1s->adb_data_in_size = olen;
            s->b &= ~VIA1B_vADBInt;
            qemu_irq_raise(v1s->adb_data_ready);
        }
    }
}

static int adb_via_send_len(uint8_t data)
{
    uint8_t cmd = data & 0xc;
    uint8_t reg = data & 0x3;

    switch (cmd) {
    case 0x8:
        switch (reg) {
        case 2:
        case 3:
            return 3;
        default:
            return 1;
        }
    default:
        return 1;
    }
}

static void adb_via_send(MacCompactVIAState *v1s, int state, uint8_t data)
{
    MOS6522State *ms = MOS6522(v1s);
    ADBBusState *adb_bus = &v1s->adb_bus;
    uint16_t autopoll_mask;

    switch (state) {
    case ADB_STATE_NEW:
        adb_autopoll_block(adb_bus);
        if (adb_bus->status & ADB_STATUS_POLLREPLY) {
            ms->b &= ~VIA1B_vADBInt;
        } else {
            ms->b |= VIA1B_vADBInt;
            v1s->adb_data_out_index = 0;
            v1s->adb_data_out[v1s->adb_data_out_index++] = data;
        }
        qemu_irq_raise(v1s->adb_data_ready);
        break;
    case ADB_STATE_EVEN:
    case ADB_STATE_ODD:
        ms->b |= VIA1B_vADBInt;
        if (v1s->adb_data_out_index < (int)sizeof(v1s->adb_data_out)) {
            v1s->adb_data_out[v1s->adb_data_out_index++] = data;
        }
        qemu_irq_raise(v1s->adb_data_ready);
        break;
    case ADB_STATE_IDLE:
        ms->b |= VIA1B_vADBInt;
        adb_autopoll_unblock(adb_bus);
        return;
    }

    if (v1s->adb_data_out_index == adb_via_send_len(v1s->adb_data_out[0])) {
        v1s->adb_data_in_size = adb_request(adb_bus, v1s->adb_data_in,
                                            v1s->adb_data_out,
                                            v1s->adb_data_out_index);
        v1s->adb_data_in_index = 0;

        if (adb_bus->status & ADB_STATUS_BUSTIMEOUT) {
            v1s->adb_data_in[0] = 0xff;
            v1s->adb_data_in[1] = 0xff;
            v1s->adb_data_in_size = 2;
        }

        if ((v1s->adb_data_out[0] & 0xf) == 0xc) {
            v1s->adb_autopoll_cmd = v1s->adb_data_out[0];
            autopoll_mask = 1 << (v1s->adb_autopoll_cmd >> 4);
            adb_set_autopoll_enabled(adb_bus, true);
            adb_set_autopoll_mask(adb_bus, autopoll_mask);
        }
    }
}

static void adb_via_receive(MacCompactVIAState *v1s, int state, uint8_t *data)
{
    MOS6522State *ms = MOS6522(v1s);
    ADBBusState *adb_bus = &v1s->adb_bus;
    uint16_t pending;

    switch (state) {
    case ADB_STATE_NEW:
        ms->b |= VIA1B_vADBInt;
        return;
    case ADB_STATE_IDLE:
        ms->b |= VIA1B_vADBInt;
        adb_autopoll_unblock(adb_bus);
        break;
    case ADB_STATE_EVEN:
    case ADB_STATE_ODD:
        switch (v1s->adb_data_in_index) {
        case 0:
            *data = v1s->adb_data_in[0];
            if (adb_bus->status & ADB_STATUS_BUSTIMEOUT) {
                ms->b &= ~VIA1B_vADBInt;
            } else {
                ms->b |= VIA1B_vADBInt;
            }
            v1s->adb_data_in_index++;
            break;
        case 1:
            *data = v1s->adb_data_in[1];
            pending = adb_bus->pending & ~(1 << (v1s->adb_autopoll_cmd >> 4));
            if (pending) {
                ms->b &= ~VIA1B_vADBInt;
            } else {
                ms->b |= VIA1B_vADBInt;
            }
            v1s->adb_data_in_index++;
            break;
        default:
            if (v1s->adb_data_in_index < v1s->adb_data_in_size) {
                *data = v1s->adb_data_in[v1s->adb_data_in_index];
                ms->b |= VIA1B_vADBInt;
            } else if (v1s->adb_data_in_index == v1s->adb_data_in_size) {
                *data = (adb_bus->status & ADB_STATUS_BUSTIMEOUT) ? 0xff : 0;
                ms->b &= ~VIA1B_vADBInt;
            } else {
                *data = 0xff;
                ms->b &= ~VIA1B_vADBInt;
                adb_bus->status = 0;
                adb_autopoll_unblock(adb_bus);
            }
            if (v1s->adb_data_in_index <= v1s->adb_data_in_size) {
                v1s->adb_data_in_index++;
            }
            break;
        }
        qemu_irq_raise(v1s->adb_data_ready);
        break;
    }
}

static void via1_adb_update(MacCompactVIAState *v1s)
{
    MOS6522State *s = MOS6522(v1s);
    int oldstate = (v1s->last_b & VIA1B_vADB_StateMask) >> VIA1B_vADB_StateShift;
    int state = (s->b & VIA1B_vADB_StateMask) >> VIA1B_vADB_StateShift;

    if (state != oldstate) {
        if (s->acr & VIA1ACR_vShiftOut) {
            v1s->adb_waiting_sr = false;
            adb_via_send(v1s, state, s->sr);
        } else {
            v1s->adb_waiting_sr = (state == ADB_STATE_NEW);
            adb_via_receive(v1s, state, &s->sr);
        }
    }
}

/* M0110/M0110A keyboard on 128K / 512K / Plus */

static void via1_kbd_push_byte(MacCompactVIAState *v1s, uint8_t b)
{
    if (v1s->kbd_qcount < (int)sizeof(v1s->kbd_queue)) {
        v1s->kbd_queue[v1s->kbd_qtail] = b;
        v1s->kbd_qtail = (v1s->kbd_qtail + 1) % (int)sizeof(v1s->kbd_queue);
        v1s->kbd_qcount++;
    }
}

static uint8_t via1_kbd_pop_byte(MacCompactVIAState *v1s)
{
    uint8_t b = 0x7B;

    if (v1s->kbd_qcount > 0) {
        b = v1s->kbd_queue[v1s->kbd_qhead];
        v1s->kbd_qhead = (v1s->kbd_qhead + 1) % (int)sizeof(v1s->kbd_queue);
        v1s->kbd_qcount--;
    }
    return b;
}

static void via1_kbd_reply_timer(void *opaque)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);
    MOS6522State *ms = MOS6522(v1s);
    uint8_t resp = 0x7B;

    switch (v1s->kbd_pending_cmd) {
    case 0x10: /* Inquiry */
    case 0x14: /* Instant */
        resp = via1_kbd_pop_byte(v1s);
        break;
    case 0x16: /* Model Number (M0110A = 0x0B) */
        resp = 0x0B;
        break;
    case 0x36: /* Test */
        resp = 0x7D;
        break;
    default:
        resp = 0x7B;
        break;
    }

    v1s->kbd_pending_cmd = 0;
    v1s->kbd_waiting_shift_in = false;
    ms->sr = resp;
    qemu_irq_raise(v1s->adb_data_ready);
}

static void via1_kbd_maybe_respond(MacCompactVIAState *v1s)
{
    MOS6522State *ms = MOS6522(v1s);

    if (v1s->has_adb || !v1s->kbd_waiting_shift_in || (ms->acr & VIA1ACR_vShiftOut)) {
        return;
    }

    if (v1s->kbd_pending_cmd == 0x10 && v1s->kbd_qcount == 0) {
        timer_mod(v1s->kbd_timer,
                  qemu_clock_get_ms(QEMU_CLOCK_VIRTUAL) + 16);
    } else {
        timer_mod(v1s->kbd_timer,
                  qemu_clock_get_us(QEMU_CLOCK_VIRTUAL) / 1000 + 1);
    }
}

static void via1_update_outputs(MacCompactVIAState *v1s)
{
    MOS6522State *ms = MOS6522(v1s);
    MacCompactMachineState *m = v1s->machine;

    if (!m) {
        return;
    }

    m->video_page2 = !!(ms->a & VIA1A_vPage2);
    qemu_set_irq(v1s->head_sel_irq, !!(ms->a & VIA1A_vHeadSel));
    if (v1s->overlay_via) {
        qemu_set_irq(v1s->overlay_irq, !!(ms->a & VIA1A_vOverlay));
    } else if (!v1s->is_classic) {
        bool drive2_sel = (ms->dira & VIA1A_vOverlay) &&
                          !(ms->a & VIA1A_vOverlay);
        qemu_set_irq(v1s->drive_sel_irq, drive2_sel);
    }

    m->iwm.snd_pg2 = !!(ms->a & VIA1A_vSndPg2);
    mac_compact_audio_update_ctrl(&m->audio,
                                  !(ms->b & VIA1B_vSound),
                                  !!(ms->a & VIA1A_vSndPg2),
                                  ms->a & VIA1A_vSndVol);
}

static uint64_t mac_compact_via_read(void *opaque, hwaddr addr, unsigned size)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);
    MOS6522State *ms = MOS6522(v1s);
    uint64_t ret;

    addr = (addr >> 9) & 0xf;
    ret = mos6522_read(ms, addr, size);

    if (addr == VIA_REG_B && !v1s->has_adb) {
        uint8_t h4 = ((qemu_clock_get_ns(QEMU_CLOCK_VIRTUAL) / 22467) & 1)
                     ? VIA1B_vH4 : 0;
        uint8_t input_mask = VIA1B_vH4 | VIA1B_vY2 | VIA1B_vX2 | VIA1B_vSW;
        ret = (ret & ~input_mask) | (v1s->kbd_pb_val & (VIA1B_vY2 | VIA1B_vX2 | VIA1B_vSW)) | h4;
    } else if ((addr == VIA_REG_A || addr == VIA_REG_ANH) && !v1s->has_adb) {
        ret |= VIA1A_vSccWrReq;
    } else if ((addr == VIA_REG_A || addr == VIA_REG_ANH) && v1s->is_classic) {
        /* Macintosh Classic ties VIA1 PA3 low so ROM detects Classic vs SE */
        ret &= ~((~ms->dira) & VIA1A_vSndPg2);
    }

    return ret;
}

static void via1_timer_calibration_hack(MacCompactVIAState *v1s, hwaddr addr,
                                        uint64_t val)
{
    uint8_t v = (uint8_t)val;

    if (!v1s->has_adb) {
        return;
    }

    if (addr == VIA_REG_IER && v == 0x7f) {
        v1s->timer_hack_state = 0;
        return;
    }

    switch (v1s->timer_hack_state) {
    case 0:
        if (addr == VIA_REG_T2CL && v == 0x0f) {
            v1s->timer_hack_state = 1;
        }
        break;
    case 1:
        if (addr == VIA_REG_T2CH && v == 0x03) {
            v1s->timer_hack_state = 2;
        } else {
            v1s->timer_hack_state = 0;
        }
        break;
    case 2:
        if (addr == VIA_REG_IER && v == 0x20) {
            uint16_t dbra = lduw_be_phys(&address_space_memory, 0x0d00);
            uint16_t sccdb = lduw_be_phys(&address_space_memory, 0x0d02);

            if (dbra == 0 || dbra > 0x0c00) {
                stw_be_phys(&address_space_memory, 0x0d00, 0x03d3);
            }
            if (sccdb == 0 || sccdb > 0x0800) {
                stw_be_phys(&address_space_memory, 0x0d02, 0x01e9);
            }
            v1s->timer_hack_state = 3;
        } else if (addr != VIA_REG_T2CL && addr != VIA_REG_T2CH) {
            v1s->timer_hack_state = 0;
        }
        break;
    default:
        break;
    }
}

static void mac_compact_via_write(void *opaque, hwaddr addr, uint64_t val,
                                  unsigned size)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);
    MOS6522State *ms = MOS6522(v1s);
    int oldstate, state;
    int oldsr = ms->sr;

    addr = (addr >> 9) & 0xf;
    via1_timer_calibration_hack(v1s, addr, val);
    mos6522_write(ms, addr, val, size);

    switch (addr) {
    case VIA_REG_A:
    case VIA_REG_ANH:
        v1s->ora_latch = (uint8_t)val;
        via1_update_outputs(v1s);
        break;
    case VIA_REG_DIRA:
        ms->a = (ms->a & ~ms->dira) | (v1s->ora_latch & ms->dira);
        via1_update_outputs(v1s);
        break;
    case VIA_REG_B:
        v1s->orb_latch = (uint8_t)val;
        via1_rtc_update(v1s);
        if (v1s->has_adb) {
            via1_adb_update(v1s);
        }
        via1_update_outputs(v1s);
        v1s->last_b = ms->b;
        break;
    case VIA_REG_DIRB:
        ms->b = (ms->b & ~ms->dirb) | (v1s->orb_latch & ms->dirb);
        via1_rtc_update(v1s);
        via1_update_outputs(v1s);
        v1s->last_b = ms->b;
        break;
    case VIA_REG_ACR:
        via1_kbd_maybe_respond(v1s);
        break;
    case VIA_REG_SR:
        if (v1s->has_adb) {
            oldstate = (v1s->last_b & VIA1B_vADB_StateMask) >>
                       VIA1B_vADB_StateShift;
            state = (ms->b & VIA1B_vADB_StateMask) >> VIA1B_vADB_StateShift;
            if (oldstate == ADB_STATE_NEW && state == ADB_STATE_NEW &&
                (ms->acr & VIA1ACR_vShiftOut) &&
                (oldsr == 0 || v1s->adb_waiting_sr)) {
                v1s->adb_waiting_sr = false;
                adb_via_send(v1s, state, ms->sr);
            }
        } else if (ms->acr & VIA1ACR_vShiftOut) {
            v1s->kbd_pending_cmd = ms->sr;
            v1s->kbd_waiting_shift_in = true;
            /* Complete shift-out */
            qemu_irq_raise(v1s->adb_data_ready);
        }
        break;
    default:
        break;
    }
}

static const MemoryRegionOps mac_compact_via_ops = {
    .read = mac_compact_via_read,
    .write = mac_compact_via_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
};

static void mac_compact_via_postload_cb(void *opaque, bool running,
                                        RunState state)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);

    qemu_del_vm_change_state_handler(v1s->vmstate);
    v1s->vmstate = NULL;
    pram_update(v1s);
}

static int mac_compact_via_post_load(void *opaque, int version_id)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(opaque);

    if (v1s->blk) {
        v1s->vmstate = qemu_add_vm_change_state_handler(
                           mac_compact_via_postload_cb, v1s);
    }
    return 0;
}

static void mac_compact_via_reset_hold(Object *obj, ResetType type)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(obj);
    MOS6522State *ms = MOS6522(v1s);
    MOS6522DeviceClass *mdc = MOS6522_GET_CLASS(ms);

    if (mdc->parent_phases.hold) {
        mdc->parent_phases.hold(obj, type);
    }

    ms->timers[0].frequency = VIA_TIMER_FREQ;
    ms->timers[1].frequency = VIA_TIMER_FREQ;
    ms->t2_hold = true;
    ms->coherent_timers = true;

    ms->dira = 0;
    ms->a = 0xFF;
    v1s->ora_latch = 0xFF;
    ms->dirb = v1s->has_adb ? 0x00 : 0x87;
    ms->b = v1s->has_adb
            ? (VIA1B_vADB_StateMask | VIA1B_vADBInt | VIA1B_vRTCEnb |
               VIA1B_vSound)
            : (VIA1B_vSound | VIA1B_vSW | VIA1B_vRTCEnb);
    v1s->orb_latch = ms->b;
    v1s->last_b = ms->b;

    v1s->cmd = REG_EMPTY;
    v1s->alt = REG_EMPTY;
    v1s->data_out_cnt = 0;
    v1s->data_in_cnt = 0;

    v1s->kbd_qhead = 0;
    v1s->kbd_qtail = 0;
    v1s->kbd_qcount = 0;
    v1s->kbd_pending_cmd = 0;
    v1s->kbd_waiting_shift_in = false;
    v1s->kbd_pb_val = VIA1B_vSW;

    if (v1s->has_adb) {
        v1s->adb_waiting_sr = false;
        adb_set_autopoll_mask(&v1s->adb_bus, 0);
        adb_set_autopoll_enabled(&v1s->adb_bus, false);
    }
    v1s->timer_hack_state = 0;

    if (v1s->is_classic && v1s->machine) {
        MacCompactMachineState *m = v1s->machine;

        if (m->rom_disk) {
            bool xpram_valid = (v1s->PRAM[0x00] == 0xa8 &&
                                v1s->PRAM[0x0c] == 'B' &&
                                v1s->PRAM[0x0d] == 'u' &&
                                v1s->PRAM[0x0e] == 'g' &&
                                v1s->PRAM[0x0f] == 's');
            bool startup_set = (v1s->PRAM[0x78] || v1s->PRAM[0x79] ||
                                v1s->PRAM[0x7a] || v1s->PRAM[0x7b]);
            if (!v1s->blk || !xpram_valid || !startup_set) {
                /*
                 * Seed valid 20-byte PRAM magic (0xa8 at 0x00) and XPRAM signature
                 * ("Bugs" at 0x0c..0x0f) so cold boot preserves 0x0006ffcb at 0x78.
                 */
                v1s->PRAM[0x00] = 0xa8;
                v1s->PRAM[0x04] = 0xcc;
                v1s->PRAM[0x05] = 0x0a;
                v1s->PRAM[0x06] = 0xcc;
                v1s->PRAM[0x07] = 0x0a;
                v1s->PRAM[0x0c] = 'B';
                v1s->PRAM[0x0d] = 'u';
                v1s->PRAM[0x0e] = 'g';
                v1s->PRAM[0x0f] = 's';
                v1s->PRAM[0x10] = 0x03;
                v1s->PRAM[0x11] = 0x88;
                v1s->PRAM[0x13] = 0x4c;
                v1s->PRAM[0x78] = 0x00;
                v1s->PRAM[0x79] = 0x06;
                v1s->PRAM[0x7a] = 0xff;
                v1s->PRAM[0x7b] = 0xcb;
            }
        } else if (!v1s->blk) {
            memset(&v1s->PRAM[0x78], 0, 4);
        }
    }

    via1_update_outputs(v1s);
}

static void mac_compact_via_realize(DeviceState *dev, Error **errp)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(dev);
    struct tm tm;
    int ret;

    v1s->one_second_timer = timer_new_ms(QEMU_CLOCK_VIRTUAL, via1_one_second,
                                         v1s);
    via1_one_second_update(v1s);
    v1s->sixty_hz_timer = timer_new_ns(QEMU_CLOCK_VIRTUAL, via1_sixty_hz,
                                       v1s);
    via1_sixty_hz_update(v1s);
    v1s->kbd_timer = timer_new_ms(QEMU_CLOCK_VIRTUAL, via1_kbd_reply_timer,
                                  v1s);

    qemu_get_timedate(&tm, 0);
    v1s->tick_offset = (uint32_t)mktimegm(&tm) + RTC_OFFSET;

    v1s->adb_data_ready = qdev_get_gpio_in(dev, VIA1_IRQ_KBD_READY_BIT);
    if (v1s->has_adb) {
        adb_register_autopoll_callback(&v1s->adb_bus, adb_via_poll, v1s);
    }

    if (v1s->blk) {
        int64_t len = blk_getlength(v1s->blk);
        if (len != sizeof(v1s->PRAM) && len != 512) {
            error_setg(errp, "PRAM file must be %zu bytes", sizeof(v1s->PRAM));
            return;
        }
        ret = blk_set_perm(v1s->blk,
                           BLK_PERM_CONSISTENT_READ | BLK_PERM_WRITE,
                           BLK_PERM_ALL, errp);
        if (ret < 0) {
            return;
        }
        ret = blk_pread(v1s->blk, 0, sizeof(v1s->PRAM), v1s->PRAM, 0);
        if (ret < 0) {
            error_setg_errno(errp, -ret, "failed to read PRAM");
            return;
        }
    }
}

static void mac_compact_via_init(Object *obj)
{
    MacCompactVIAState *v1s = MAC_COMPACT_VIA(obj);
    SysBusDevice *sbd = SYS_BUS_DEVICE(v1s);

    memory_region_init_io(&v1s->via_mem, obj, &mac_compact_via_ops, v1s,
                          "mac-compact-via", 0x2000);
    sysbus_init_mmio(sbd, &v1s->via_mem);

    qbus_init(&v1s->adb_bus, sizeof(v1s->adb_bus), TYPE_ADB_BUS, DEVICE(v1s),
              "adb.0");

    qdev_init_gpio_out_named(DEVICE(obj), &v1s->head_sel_irq, "head-sel", 1);
    qdev_init_gpio_out_named(DEVICE(obj), &v1s->drive_sel_irq, "drive-sel", 1);
    qdev_init_gpio_out_named(DEVICE(obj), &v1s->overlay_irq, "overlay", 1);
    qdev_init_gpio_out_named(DEVICE(obj), &v1s->vbl_notify_irq, "vbl-notify", 1);
}

static const VMStateDescription vmstate_mac_compact_via = {
    .name = "mac-compact-via",
    .version_id = 1,
    .minimum_version_id = 1,
    .post_load = mac_compact_via_post_load,
    .fields = (const VMStateField[]) {
        VMSTATE_STRUCT(parent_obj, MacCompactVIAState, 0, vmstate_mos6522,
                       MOS6522State),
        VMSTATE_UINT8_ARRAY(PRAM, MacCompactVIAState, 256),
        VMSTATE_UINT32(tick_offset, MacCompactVIAState),
        VMSTATE_INT32(timer_hack_state, MacCompactVIAState),
        VMSTATE_END_OF_LIST(),
    },
};

static const Property mac_compact_via_properties[] = {
    DEFINE_PROP_DRIVE("drive", MacCompactVIAState, blk),
    DEFINE_PROP_BOOL("has-adb", MacCompactVIAState, has_adb, false),
    DEFINE_PROP_BOOL("overlay-via", MacCompactVIAState, overlay_via, true),
    DEFINE_PROP_BOOL("is-classic", MacCompactVIAState, is_classic, false),
};

static void mac_compact_via_class_init(ObjectClass *oc, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(oc);
    ResettableClass *rc = RESETTABLE_CLASS(oc);

    dc->realize = mac_compact_via_realize;
    dc->vmsd = &vmstate_mac_compact_via;
    rc->phases.hold = mac_compact_via_reset_hold;
    device_class_set_props(dc, mac_compact_via_properties);
}

/* ---------- Interrupt Routing (IPL1 VIA, IPL2 SCC, IPL4 NMI) ---------- */

static void mac_compact_update_irq(MacCompactMachineState *m)
{
    int i;

    for (i = 7; i >= 0; i--) {
        if ((m->irq_levels >> i) & 1) {
            m68k_set_irq_level(&m->cpu, i + 1, i + 25);
            return;
        }
    }
    m68k_set_irq_level(&m->cpu, 0, 0);
}

static void mac_compact_via_irq(void *opaque, int n, int level)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);

    if (level) {
        m->irq_levels |= BIT(0);
    } else {
        m->irq_levels &= ~BIT(0);
    }
    mac_compact_update_irq(m);
}

static void mac_compact_update_scc_irq(MacCompactMachineState *m)
{
    bool ext_irq = false;
    int ch;

    if (m->scc_wr9 & 0x08) { /* MIE */
        for (ch = 0; ch < 2; ch++) {
            if (m->scc_extint[ch] && (m->scc_wr1[ch] & 0x01) &&
                (m->scc_wr15[ch] & 0x08)) {
                ext_irq = true;
            }
        }
    }

    if (m->escc_irq_level || ext_irq) {
        m->irq_levels |= BIT(1);
    } else {
        m->irq_levels &= ~BIT(1);
    }
    mac_compact_update_irq(m);
}

static void mac_compact_escc_irq(void *opaque, int n, int level)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);

    m->escc_irq_level = level != 0;
    mac_compact_update_scc_irq(m);
}

static void mac_compact_nmi(NMIState *n, int cpu_index, Error **errp)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(n);

    m->irq_levels |= BIT(3);
    mac_compact_update_irq(m);
    m->irq_levels &= ~BIT(3);
    mac_compact_update_irq(m);
}

/* ---------- Overlay Control ---------- */

static void mac_compact_set_overlay(MacCompactMachineState *m, bool enabled)
{
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_GET_CLASS(m);

    if (m->overlay == enabled) {
        return;
    }
    m->overlay = enabled;
    memory_region_transaction_begin();
    memory_region_set_enabled(&m->low_container, !enabled);
    if (mcc->rom_overlay_via) {
        memory_region_set_enabled(&m->high_container, enabled);
    }
    memory_region_transaction_commit();
}

static void mac_compact_overlay_irq(void *opaque, int n, int level)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);

    mac_compact_set_overlay(m, level != 0);
}

/* ---------- SCC Bus Wrapper (0x800000..0xBFFFFF + DCD mouse) ---------- */

static uint64_t mac_compact_scc_read(void *opaque, hwaddr addr, unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->escc), 0);
    hwaddr scc_off = addr & 6;
    int ch = (addr >> 1) & 1; /* 0 = Ch B, 1 = Ch A */
    bool is_data = (addr & 4) != 0;
    uint64_t val = 0;

    memory_region_dispatch_read(mr, scc_off, &val, size_memop(1),
                                MEMTXATTRS_UNSPECIFIED);
    val &= 0xFF;

    if (!is_data) {
        uint8_t reg = m->scc_reg_ptr[ch];
        m->scc_reg_ptr[ch] = 0;
        if (reg == 0) {
            if (m->scc_dcd[ch]) {
                val |= 0x08;
            } else {
                val &= ~0x08;
            }
        } else if (reg == 2 && ch == 0) {
            if (m->scc_extint[1]) {
                val = (val & ~0x0e) | 0x0a; /* Ch A Ext/Status */
            } else if (m->scc_extint[0]) {
                val = (val & ~0x0e) | 0x02; /* Ch B Ext/Status */
            }
        } else if (reg == 3 && ch == 1) {
            if (m->scc_extint[1]) {
                val |= 0x08; /* INTR_EXTINTA */
            }
            if (m->scc_extint[0]) {
                val |= 0x01; /* INTR_EXTINTB */
            }
        } else if (reg == 15) {
            val = m->scc_wr15[ch];
        }
    }

    return val;
}

static void mac_compact_scc_write(void *opaque, hwaddr addr, uint64_t value,
                                  unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->escc), 0);
    hwaddr scc_off = addr & 6;
    int ch = (addr >> 1) & 1; /* 0 = Ch B, 1 = Ch A */
    bool is_data = (addr & 4) != 0;
    uint8_t v = (uint8_t)value;

    memory_region_dispatch_write(mr, scc_off, v, size_memop(1),
                                 MEMTXATTRS_UNSPECIFIED);

    if (!is_data) {
        uint8_t reg = m->scc_reg_ptr[ch];
        if (reg == 0) {
            uint8_t cmd = v & 0x38;
            m->scc_reg_ptr[ch] = v & 0x07;
            if (cmd == 0x08) {
                m->scc_reg_ptr[ch] |= 0x08;
            } else if (cmd == 0x10) {
                /* Reset Ext/Status Interrupts */
                m->scc_extint[ch] = false;
                mac_compact_update_scc_irq(m);
            }
        } else {
            m->scc_reg_ptr[ch] = 0;
            if (reg == 1) {
                m->scc_wr1[ch] = v;
                mac_compact_update_scc_irq(m);
            } else if (reg == 9) {
                m->scc_wr9 = v;
                if (v & 0xC0) {
                    m->scc_extint[0] = false;
                    m->scc_extint[1] = false;
                }
                mac_compact_update_scc_irq(m);
            } else if (reg == 15) {
                m->scc_wr15[ch] = v;
                mac_compact_update_scc_irq(m);
            }
        }
    }
}

static const MemoryRegionOps mac_compact_scc_ops = {
    .read = mac_compact_scc_read,
    .write = mac_compact_scc_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 2,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 1,
    },
};

/* ---------- IWM / VIA Mirrored Wrappers ---------- */

static uint64_t mac_compact_iwm_read(void *opaque, hwaddr addr, unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->iwm), 0);
    uint64_t val = 0;

    memory_region_dispatch_read(mr, addr & 0x1FFF, &val, size_memop(size),
                                MEMTXATTRS_UNSPECIFIED);
    return val;
}

static void mac_compact_iwm_write(void *opaque, hwaddr addr, uint64_t value,
                                  unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->iwm), 0);

    memory_region_dispatch_write(mr, addr & 0x1FFF, value, size_memop(size),
                                 MEMTXATTRS_UNSPECIFIED);
}

static const MemoryRegionOps mac_compact_iwm_wrap_ops = {
    .read = mac_compact_iwm_read,
    .write = mac_compact_iwm_write,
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

static uint64_t mac_compact_via_wrap_read(void *opaque, hwaddr addr,
                                          unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->via1), 1);
    uint64_t val = 0;

    memory_region_dispatch_read(mr, addr & 0x1FFF, &val, size_memop(size),
                                MEMTXATTRS_UNSPECIFIED);
    return val;
}

static void mac_compact_via_wrap_write(void *opaque, hwaddr addr,
                                       uint64_t value, unsigned size)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MemoryRegion *mr = sysbus_mmio_get_region(SYS_BUS_DEVICE(&m->via1), 1);

    memory_region_dispatch_write(mr, addr & 0x1FFF, value, size_memop(size),
                                 MEMTXATTRS_UNSPECIFIED);
}

static const MemoryRegionOps mac_compact_via_wrap_ops = {
    .read = mac_compact_via_wrap_read,
    .write = mac_compact_via_wrap_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
};

static uint64_t mac_compact_unmapped_read(void *opaque, hwaddr addr,
                                          unsigned size)
{
    return 0xFFFFFFFFULL;
}

static void mac_compact_unmapped_write(void *opaque, hwaddr addr,
                                       uint64_t value, unsigned size)
{
}

static const MemoryRegionOps mac_compact_unmapped_ops = {
    .read = mac_compact_unmapped_read,
    .write = mac_compact_unmapped_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .impl = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
};

/* ---------- Quadrature Mouse & Classic Keyboard (128K / 512K / Plus) ---------- */

static void mac_compact_mouse_step(void *opaque)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    bool x_changed = false;
    bool y_changed = false;

    if (m->mouse_dx != 0 && !m->scc_extint[1]) {
        int dir = (m->mouse_dx > 0) ? 1 : -1;
        uint8_t prev_x1 = m->scc_dcd[1] ? 1 : 0;
        uint8_t x1, x2;

        m->mouse_phase_x = (m->mouse_phase_x + dir) & 3;
        m->mouse_dx -= dir;

        x1 = ((m->mouse_phase_x >> 1) ^ (m->mouse_phase_x & 1)) & 1;
        x2 = (m->mouse_phase_x >> 1) & 1;

        if (x2) {
            m->via1.kbd_pb_val |= VIA1B_vX2;
        } else {
            m->via1.kbd_pb_val &= ~VIA1B_vX2;
        }

        if (x1 != prev_x1) {
            m->scc_dcd[1] = x1 != 0; /* Ch A DCD = X1 */
            m->scc_extint[1] = true;
            x_changed = true;
        }
    }

    if (m->mouse_dy != 0 && !m->scc_extint[0]) {
        int dir = (m->mouse_dy > 0) ? 1 : -1;
        uint8_t prev_y1 = m->scc_dcd[0] ? 1 : 0;
        uint8_t y1, y2;

        /* Y increases downwards, opposite sense to X in the VIA/SCC quadrature pair */
        m->mouse_phase_y = (m->mouse_phase_y - dir) & 3;
        m->mouse_dy -= dir;

        y1 = ((m->mouse_phase_y >> 1) ^ (m->mouse_phase_y & 1)) & 1;
        y2 = (m->mouse_phase_y >> 1) & 1;

        if (y2) {
            m->via1.kbd_pb_val |= VIA1B_vY2;
        } else {
            m->via1.kbd_pb_val &= ~VIA1B_vY2;
        }

        if (y1 != prev_y1) {
            m->scc_dcd[0] = y1 != 0; /* Ch B DCD = Y1 */
            m->scc_extint[0] = true;
            y_changed = true;
        }
    }

    if (x_changed || y_changed) {
        mac_compact_update_scc_irq(m);
    }

    if (m->mouse_dx != 0 || m->mouse_dy != 0) {
        timer_mod(m->mouse_timer,
                  qemu_clock_get_us(QEMU_CLOCK_VIRTUAL) + 500);
    }
}

static void mac_compact_mouse_event(DeviceState *dev, QemuConsole *src,
                                    InputEvent *evt)
{
    MacCompactMachineState *m = MAC_COMPACT_VIA(dev)->machine;

    switch (evt->type) {
    case INPUT_EVENT_KIND_REL:
        if (evt->u.rel.data->axis == INPUT_AXIS_X) {
            m->mouse_dx += evt->u.rel.data->value * 2;
        } else if (evt->u.rel.data->axis == INPUT_AXIS_Y) {
            m->mouse_dy += evt->u.rel.data->value * 2;
        }
        break;
    case INPUT_EVENT_KIND_BTN:
        if (evt->u.btn.data->button == INPUT_BUTTON_LEFT) {
            m->mouse_btn_down = evt->u.btn.data->down;
            if (m->mouse_btn_down) {
                m->via1.kbd_pb_val &= ~VIA1B_vSW;
            } else {
                m->via1.kbd_pb_val |= VIA1B_vSW;
            }
        }
        break;
    default:
        break;
    }
}

static void mac_compact_mouse_sync(DeviceState *dev)
{
    MacCompactMachineState *m = MAC_COMPACT_VIA(dev)->machine;

    if (m->mouse_dx != 0 || m->mouse_dy != 0) {
        mac_compact_mouse_step(m);
    }
}

static const QemuInputHandler mac_compact_mouse_handler = {
    .name = "mac-compact-mouse",
    .mask = INPUT_EVENT_MASK_BTN | INPUT_EVENT_MASK_REL,
    .event = mac_compact_mouse_event,
    .sync = mac_compact_mouse_sync,
};

static void mac_compact_kbd_event(DeviceState *dev, QemuConsole *src,
                                  InputEvent *evt)
{
    MacCompactMachineState *m = MAC_COMPACT_VIA(dev)->machine;
    KeyValue *key;
    uint8_t code;

    if (evt->type != INPUT_EVENT_KIND_KEY) {
        return;
    }

    key = evt->u.key.data->key;
    if (key->type != KEY_VALUE_KIND_QCODE) {
        return;
    }

    code = mac_m0110_keycode(key->u.qcode.data);
    if (code == 0xFF) {
        return;
    }

    code = (uint8_t)((code << 1) | 1 | (evt->u.key.data->down ? 0 : 0x80));
    via1_kbd_push_byte(&m->via1, code);
    via1_kbd_maybe_respond(&m->via1);
}

static const QemuInputHandler mac_compact_kbd_handler = {
    .name = "mac-compact-kbd",
    .mask = INPUT_EVENT_MASK_KEY,
    .event = mac_compact_kbd_event,
};

/* ---------- 512x342 1-bit Mono Framebuffer & VBL Notification ---------- */

static void mac_compact_gfx_invalidate(void *opaque)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    m->force_full_redraw = true;
}

static void mac_compact_gfx_update(void *opaque)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MachineState *machine = MACHINE(m);
    DisplaySurface *surface = qemu_console_surface(m->con);
    uint8_t *ram_ptr = memory_region_get_ram_ptr(machine->ram);
    uint32_t vram_off;
    uint8_t *dst;
    int dst_stride;
    int y, x, b;
    DirtyBitmapSnapshot *snap = NULL;
    int min_y = MAC_COMPACT_SCREEN_H;
    int max_y = -1;

    if (!surface || surface_width(surface) != MAC_COMPACT_SCREEN_W ||
        surface_height(surface) != MAC_COMPACT_SCREEN_H) {
        return;
    }

    if (m->video_page2) {
        vram_off = (uint32_t)machine->ram_size - 0x5900;
    } else {
        if (machine->ram_size < 0xD900) {
            vram_off = (uint32_t)machine->ram_size - 0x5900;
        } else {
            vram_off = (uint32_t)machine->ram_size - 0xD900;
        }
    }

    if (m->last_page2 != m->video_page2) {
        m->force_full_redraw = true;
        m->last_page2 = m->video_page2;
    }

    snap = memory_region_snapshot_and_clear_dirty(machine->ram, vram_off,
                                                  MAC_COMPACT_SCREEN_BYTES,
                                                  DIRTY_MEMORY_VGA);

    dst = surface_data(surface);
    dst_stride = surface_stride(surface);

    for (y = 0; y < MAC_COMPACT_SCREEN_H; y++) {
        uint32_t line_off = vram_off + y * MAC_COMPACT_SCREEN_STRIDE;

        if (!m->force_full_redraw &&
            !memory_region_snapshot_get_dirty(machine->ram, snap, line_off,
                                              MAC_COMPACT_SCREEN_STRIDE)) {
            continue;
        }

        uint32_t *d = (uint32_t *)(dst + (size_t)y * dst_stride);
        const uint8_t *s = ram_ptr + line_off;

        for (x = 0; x < MAC_COMPACT_SCREEN_STRIDE; x++) {
            uint8_t byte = s[x];
            for (b = 7; b >= 0; b--) {
                *d++ = (byte & (1 << b)) ? 0xFF000000U : 0xFFFFFFFFU;
            }
        }
        if (y < min_y) {
            min_y = y;
        }
        if (y > max_y) {
            max_y = y;
        }
    }

    g_free(snap);
    m->force_full_redraw = false;

    if (max_y >= min_y) {
        dpy_gfx_update(m->con, 0, min_y, MAC_COMPACT_SCREEN_W,
                       max_y - min_y + 1);
    }
}

static const GraphicHwOps mac_compact_gfx_ops = {
    .invalidate = mac_compact_gfx_invalidate,
    .gfx_update = mac_compact_gfx_update,
};

static void mac_compact_vbl_notify(void *opaque, int n, int level)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);

    if (!level) {
        return;
    }

    mac_compact_audio_push_frame(&m->audio);
    m->vbl_count++;
}

/* ---------- Machine Reset & Initialization ---------- */

static void mac_compact_cpu_reset(void *opaque)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(opaque);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_GET_CLASS(m);
    M68kCPU *cpu = &m->cpu;
    CPUState *cs = CPU(cpu);

    m->irq_levels = 0;
    m->video_page2 = true;
    m->last_page2 = true;
    m->vbl_count = 0;
    m->rom_disk_keys_held = false;
    m->rom_disk_keys_done = false;
    m->force_full_redraw = true;
    m->mouse_dx = 0;
    m->mouse_dy = 0;
    m->escc_irq_level = false;
    memset(m->scc_reg_ptr, 0, sizeof(m->scc_reg_ptr));
    memset(m->scc_wr1, 0, sizeof(m->scc_wr1));
    memset(m->scc_wr15, 0, sizeof(m->scc_wr15));
    m->scc_wr9 = 0;
    memset(m->scc_dcd, 0, sizeof(m->scc_dcd));
    memset(m->scc_extint, 0, sizeof(m->scc_extint));

    mac_compact_set_overlay(m, mcc->rom_overlay_via);

    cpu_reset(cs);
    /* Compact Mac ROMs execute 0 RESET opcodes on cold boot; arm restart-resets immediately */
    cpu->reset_insns = 1;
    if (m->rom_vectors_valid) {
        cpu->env.aregs[7] = m->rom_reset_sp;
        cpu->env.pc = m->rom_reset_pc;
    }
}

static void mac_compact_setup_ram_mirrors(MacCompactMachineState *m,
                                          uint32_t ram_size)
{
    MachineState *machine = MACHINE(m);
    uint32_t off;
    int idx = 0;

    for (off = 0; off < 0x400000; off += ram_size) {
        g_assert(idx < MAC_COMPACT_MAX_RAM_ALIASES);
        memory_region_init_alias(&m->ram_low_aliases[idx], OBJECT(m),
                                 "ram-low-mirror", machine->ram, 0, ram_size);
        memory_region_add_subregion(&m->low_container, off,
                                    &m->ram_low_aliases[idx]);
        idx++;
    }

    idx = 0;
    for (off = 0; off < MAC_COMPACT_HIGH_RAM_SIZE; off += ram_size) {
        uint32_t sz = MIN(ram_size, MAC_COMPACT_HIGH_RAM_SIZE - off);
        g_assert(idx < MAC_COMPACT_MAX_RAM_ALIASES);
        memory_region_init_alias(&m->ram_high_aliases[idx], OBJECT(m),
                                 "ram-high-mirror", machine->ram, 0, sz);
        memory_region_add_subregion(&m->high_container, off,
                                    &m->ram_high_aliases[idx]);
        idx++;
    }
}

static void mac_compact_init(MachineState *machine)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(machine);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_GET_CLASS(m);
    DeviceState *dev;
    SysBusDevice *sysbus;
    DriveInfo *dinfo;
    const char *bios_name = machine->firmware ?: "MacROM.bin";
    g_autofree char *filename = NULL;
    uint32_t ram_size = (uint32_t)machine->ram_size;
    uint32_t off;
    int idx;
    int bios_size = -1;

    if (ram_size < mcc->min_ram_size || ram_size > mcc->max_ram_size ||
        !is_power_of_2(ram_size)) {
        error_report("Invalid RAM size %u KiB for %s (supported: %u..%u KiB power of 2)",
                     (unsigned)(ram_size / KiB), MACHINE_CLASS(mcc)->name,
                     (unsigned)(mcc->min_ram_size / KiB),
                     (unsigned)(mcc->max_ram_size / KiB));
        exit(1);
    }

    /* CPU: MC68000 with 24-bit physical address bus */
    object_initialize_child(OBJECT(machine), "cpu", &m->cpu,
                            machine->cpu_type);
    object_property_set_bool(OBJECT(&m->cpu), "addr-24bit", true, &error_abort);
    qdev_realize(DEVICE(&m->cpu), NULL, &error_fatal);
    qemu_register_reset(mac_compact_cpu_reset, m);

    /* Overlay & normal RAM containers */
    memory_region_init(&m->low_container, OBJECT(machine),
                       "mac-compact.low-ram", 0x400000);
    memory_region_add_subregion(get_system_memory(), 0x000000,
                                &m->low_container);

    memory_region_init(&m->high_container, OBJECT(machine),
                       "mac-compact.high-ram", MAC_COMPACT_HIGH_RAM_SIZE);
    memory_region_add_subregion(get_system_memory(),
                                MAC_COMPACT_HIGH_RAM_ADDR, &m->high_container);

    mac_compact_setup_ram_mirrors(m, ram_size);

    /* ROM (mirrored in 0x400000..0x4FFFFF and during overlay at 0x000000) */
    memory_region_init_rom(&m->rom, NULL, "mac-compact.rom",
                           mcc->rom_size, &error_abort);
    if (mcc->model == MAC_COMPACT_PLUS) {
        memory_region_init_io(&m->unmapped_rom, OBJECT(machine),
                              &mac_compact_unmapped_ops, m,
                              "mac-compact.unmapped-rom",
                              MAC_COMPACT_ROM_WIN_SIZE);
        memory_region_add_subregion_overlap(get_system_memory(),
                                            MAC_COMPACT_ROM_ADDR,
                                            &m->unmapped_rom, -1);
    }
    idx = 0;
    for (off = 0; off < MAC_COMPACT_ROM_WIN_SIZE; off += mcc->rom_size) {
        if (mcc->model == MAC_COMPACT_PLUS && (off & mcc->rom_size)) {
            /*
             * Mac Plus ROM checks *(uint32_t *)0x420000 != *(uint32_t *)0x440000
             * to distinguish Mac Plus (with SCSI) from Mac 512Ke (512Ke mirrors
             * the 128 KiB ROM at 0x420000; Plus leaves 0x420000 unmapped).
             */
            continue;
        }
        g_assert(idx < (int)ARRAY_SIZE(m->rom_aliases));
        memory_region_init_alias(&m->rom_aliases[idx], OBJECT(machine),
                                 "mac-compact.rom-alias", &m->rom, 0,
                                 mcc->rom_size);
        memory_region_add_subregion(get_system_memory(),
                                    MAC_COMPACT_ROM_ADDR + off,
                                    &m->rom_aliases[idx]);
        idx++;
    }

    idx = 0;
    for (off = 0; off < 0x400000; off += mcc->rom_size) {
        if (idx >= MAC_COMPACT_MAX_RAM_ALIASES) {
            break;
        }
        memory_region_init_alias(&m->rom_low_aliases[idx], OBJECT(machine),
                                 "mac-compact.rom-low", &m->rom, 0,
                                 mcc->rom_size);
        memory_region_add_subregion_overlap(get_system_memory(), off,
                                            &m->rom_low_aliases[idx], -1);
        idx++;
    }

    /* Wait: use low_container priority vs rom_low_aliases so disabling
     * low_container reveals rom_low_aliases underneath! */
    memory_region_set_enabled(&m->low_container, !mcc->rom_overlay_via);
    memory_region_set_enabled(&m->high_container, mcc->rom_overlay_via);

    filename = qemu_find_file(QEMU_FILE_TYPE_BIOS, bios_name);
    if (filename) {
        bios_size = load_image_targphys(filename, MAC_COMPACT_ROM_ADDR,
                                        mcc->rom_size, NULL);
    }

    if (!qtest_enabled()) {
        uint8_t *ptr;

        if (bios_size <= 0 || bios_size > (int)mcc->rom_size) {
            error_report("Could not load compact Mac ROM '%s' (expected up to %u bytes)",
                         bios_name, mcc->rom_size);
            exit(1);
        }
        ptr = rom_ptr(MAC_COMPACT_ROM_ADDR, bios_size);
        assert(ptr != NULL);
        m->rom_reset_sp = ldl_be_p(ptr);
        m->rom_reset_pc = ldl_be_p(ptr + 4);
        m->rom_vectors_valid = true;
    }

    /* PWM Audio */
    object_initialize_child(OBJECT(machine), "audio", &m->audio,
                            TYPE_MAC_COMPACT_AUDIO);
    if (machine->audiodev) {
        qdev_prop_set_string(DEVICE(&m->audio), "audiodev", machine->audiodev);
    }
    m->audio.ram_ptr = memory_region_get_ram_ptr(machine->ram);
    m->audio.ram_size = ram_size;
    sysbus_realize(SYS_BUS_DEVICE(&m->audio), &error_fatal);

    /* VIA 1 */
    object_initialize_child(OBJECT(machine), "via1", &m->via1,
                            TYPE_MAC_COMPACT_VIA);
    m->via1.machine = m;
    qdev_prop_set_bit(DEVICE(&m->via1), "has-adb", mcc->has_adb);
    qdev_prop_set_bit(DEVICE(&m->via1), "overlay-via", mcc->rom_overlay_via);
    qdev_prop_set_bit(DEVICE(&m->via1), "is-classic",
                      mcc->model == MAC_COMPACT_CLASSIC);
    dinfo = drive_get(IF_MTD, 0, 0);
    if (dinfo) {
        qdev_prop_set_drive(DEVICE(&m->via1), "drive",
                            blk_by_legacy_dinfo(dinfo));
    }
    sysbus = SYS_BUS_DEVICE(&m->via1);
    sysbus_realize(sysbus, &error_fatal);
    sysbus_connect_irq(sysbus, 0,
                       qemu_allocate_irq(mac_compact_via_irq, m, 0));
    qdev_connect_gpio_out_named(DEVICE(&m->via1), "overlay", 0,
                                qemu_allocate_irq(mac_compact_overlay_irq, m, 0));
    qdev_connect_gpio_out_named(DEVICE(&m->via1), "vbl-notify", 0,
                                qemu_allocate_irq(mac_compact_vbl_notify, m, 0));

    memory_region_init_io(&m->via_wrap, OBJECT(machine),
                          &mac_compact_via_wrap_ops, m, "mac-compact.via-wrap",
                          MAC_COMPACT_VIA_SIZE);
    memory_region_add_subregion(get_system_memory(), MAC_COMPACT_VIA_ADDR,
                                &m->via_wrap);

    if (mcc->has_adb) {
        BusState *adb_bus = qdev_get_child_bus(DEVICE(&m->via1), "adb.0");
        dev = qdev_new(TYPE_ADB_KEYBOARD);
        qdev_realize_and_unref(dev, adb_bus, &error_fatal);
        dev = qdev_new(TYPE_ADB_MOUSE);
        qdev_realize_and_unref(dev, adb_bus, &error_fatal);
    } else {
        m->mouse_timer = timer_new_us(QEMU_CLOCK_VIRTUAL,
                                      mac_compact_mouse_step, m);
        m->mouse_ihs = qemu_input_handler_register(DEVICE(&m->via1),
                                                   &mac_compact_mouse_handler);
        m->kbd_ihs = qemu_input_handler_register(DEVICE(&m->via1),
                                                 &mac_compact_kbd_handler);
    }

    /* Z8530 SCC */
    object_initialize_child(OBJECT(machine), "escc", &m->escc, TYPE_ESCC);
    dev = DEVICE(&m->escc);
    qdev_prop_set_uint32(dev, "disabled", 0);
    qdev_prop_set_uint32(dev, "frequency", MAC_CLOCK);
    qdev_prop_set_uint32(dev, "it_shift", 1);
    qdev_prop_set_bit(dev, "bit_swap", true);
    qdev_prop_set_chr(dev, "chrA", serial_hd(0));
    qdev_prop_set_chr(dev, "chrB", serial_hd(1));
    qdev_prop_set_uint32(dev, "chnBtype", 0);
    qdev_prop_set_uint32(dev, "chnAtype", 0);
    sysbus = SYS_BUS_DEVICE(dev);
    sysbus_realize(sysbus, &error_fatal);

    object_initialize_child(OBJECT(machine), "escc_orgate", &m->escc_orgate,
                            TYPE_OR_IRQ);
    object_property_set_int(OBJECT(&m->escc_orgate), "num-lines", 2,
                            &error_fatal);
    qdev_realize(DEVICE(&m->escc_orgate), NULL, &error_fatal);
    sysbus_connect_irq(sysbus, 0, qdev_get_gpio_in(DEVICE(&m->escc_orgate), 0));
    sysbus_connect_irq(sysbus, 1, qdev_get_gpio_in(DEVICE(&m->escc_orgate), 1));
    qdev_connect_gpio_out(DEVICE(&m->escc_orgate), 0,
                          qemu_allocate_irq(mac_compact_escc_irq, m, 0));

    memory_region_init_io(&m->scc_wrap, OBJECT(machine), &mac_compact_scc_ops,
                          m, "mac-compact.scc-wrap", MAC_COMPACT_SCC_SIZE);
    memory_region_add_subregion(get_system_memory(), MAC_COMPACT_SCC_ADDR,
                                &m->scc_wrap);

    /* IWM / SWIM Floppy Controller */
    object_initialize_child(OBJECT(machine), "iwm", &m->iwm, TYPE_MAC_IWM);
    qdev_prop_set_bit(DEVICE(&m->iwm), "is-swim", mcc->is_swim);
    qdev_prop_set_bit(DEVICE(&m->iwm), "double-sided-drive",
                      mcc->double_sided_drive);
    m->iwm.ram_ptr = memory_region_get_ram_ptr(machine->ram);
    m->iwm.ram_size = ram_size;
    m->iwm.snd_pg2 = true;
    dinfo = drive_get(IF_FLOPPY, 0, 0);
    if (dinfo) {
        qdev_prop_set_drive(DEVICE(&m->iwm), "driveA",
                            blk_by_legacy_dinfo(dinfo));
    }
    dinfo = drive_get(IF_FLOPPY, 0, 1);
    if (dinfo) {
        qdev_prop_set_drive(DEVICE(&m->iwm), "driveB",
                            blk_by_legacy_dinfo(dinfo));
    }
    sysbus_realize(SYS_BUS_DEVICE(&m->iwm), &error_fatal);
    qdev_connect_gpio_out_named(DEVICE(&m->via1), "head-sel", 0,
                                qdev_get_gpio_in_named(DEVICE(&m->iwm),
                                                       "head-sel", 0));
    qdev_connect_gpio_out_named(DEVICE(&m->via1), "drive-sel", 0,
                                qdev_get_gpio_in_named(DEVICE(&m->iwm),
                                                       "drive-sel", 0));

    memory_region_init_io(&m->iwm_wrap, OBJECT(machine),
                          &mac_compact_iwm_wrap_ops, m, "mac-compact.iwm-wrap",
                          MAC_COMPACT_IWM_SIZE);
    memory_region_add_subregion(get_system_memory(), MAC_COMPACT_IWM_ADDR,
                                &m->iwm_wrap);

    /* NCR 5380 SCSI (Plus / SE / Classic) */
    if (mcc->has_scsi) {
        object_initialize_child(OBJECT(machine), "ncr5380", &m->ncr5380,
                                TYPE_NCR5380);
        sysbus = SYS_BUS_DEVICE(&m->ncr5380);
        sysbus_realize(sysbus, &error_fatal);
        memory_region_add_subregion(get_system_memory(), MAC_COMPACT_SCSI_ADDR,
                                    sysbus_mmio_get_region(sysbus, 0));
        scsi_bus_legacy_handle_cmdline(&m->ncr5380.bus);
    }

    /* High unmapped region (0xF00000..0xFFFFFF) */
    memory_region_init_io(&m->unmapped_high, OBJECT(machine),
                          &mac_compact_unmapped_ops, m,
                          "mac-compact.unmapped-high", 0x100000);
    memory_region_add_subregion(get_system_memory(), 0xF00000,
                                &m->unmapped_high);

    /* 512x342 1-bit monochrome console */
    m->con = graphic_console_init(DEVICE(&m->via1), 0, &mac_compact_gfx_ops, m);
    qemu_console_resize(m->con, MAC_COMPACT_SCREEN_W, MAC_COMPACT_SCREEN_H);
}

static bool mac_compact_get_rom_disk(Object *obj, Error **errp)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(obj);
    return m->rom_disk;
}

static void mac_compact_set_rom_disk(Object *obj, bool value, Error **errp)
{
    MacCompactMachineState *m = MAC_COMPACT_MACHINE(obj);
    m->rom_disk = value;
}

static GlobalProperty hw_compat_mac_compact_cpu[] = {
    { M68K_CPU_TYPE_NAME("m68000"), "restart-resets", "on" },
};

static GlobalProperty hw_compat_mac_compact[] = {
    { M68K_CPU_TYPE_NAME("m68000"), "restart-resets", "on" },
    { "scsi-hd", "quirk_mode_page_vendor_specific_apple", "on" },
    { "scsi-hd", "quirk_mode_page_apple_vendor", "on" },
    { "scsi-hd", "vendor", " SEAGATE" },
    { "scsi-hd", "product", "          ST225N" },
    { "scsi-hd", "ver", "1.0 " },
    { "scsi-cd", "quirk_mode_page_apple_vendor", "on" },
    { "scsi-cd", "quirk_mode_sense_rom_use_dbd", "on" },
    { "scsi-cd", "quirk_mode_page_vendor_specific_apple", "on" },
    { "scsi-cd", "quirk_mode_page_truncated", "on" },
    { "scsi-cd", "vendor", "MATSHITA" },
    { "scsi-cd", "product", "CD-ROM CR-8005" },
    { "scsi-cd", "ver", "1.0k" },
};

static void mac_compact_base_class_init(ObjectClass *oc, const void *data)
{
    static const char * const valid_cpu_types[] = {
        M68K_CPU_TYPE_NAME("m68000"),
        NULL
    };
    MachineClass *mc = MACHINE_CLASS(oc);
    NMIClass *nc = NMI_CLASS(oc);

    mc->init = mac_compact_init;
    mc->default_cpu_type = M68K_CPU_TYPE_NAME("m68000");
    mc->valid_cpu_types = valid_cpu_types;
    mc->max_cpus = 1;
    mc->default_ram_id = "mac-compact.ram";
    machine_add_audiodev_property(mc);
    nc->nmi_monitor_handler = mac_compact_nmi;
}

static void mac128k_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_CLASS(oc);

    mc->desc = "Apple Macintosh 128K";
    mc->default_ram_size = 128 * KiB;
    mc->block_default_type = IF_FLOPPY;
    mcc->model = MAC_COMPACT_128K;
    mcc->rom_size = 64 * KiB;
    mcc->min_ram_size = 128 * KiB;
    mcc->max_ram_size = 128 * KiB;
    mcc->has_scsi = false;
    mcc->has_adb = false;
    mcc->is_swim = false;
    mcc->double_sided_drive = false;
    mcc->rom_overlay_via = true;
    compat_props_add(mc->compat_props, hw_compat_mac_compact_cpu,
                     G_N_ELEMENTS(hw_compat_mac_compact_cpu));
}

static void mac512k_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_CLASS(oc);

    mc->desc = "Apple Macintosh 512K";
    mc->default_ram_size = 512 * KiB;
    mc->block_default_type = IF_FLOPPY;
    mcc->model = MAC_COMPACT_512K;
    mcc->rom_size = 64 * KiB;
    mcc->min_ram_size = 512 * KiB;
    mcc->max_ram_size = 512 * KiB;
    mcc->has_scsi = false;
    mcc->has_adb = false;
    mcc->is_swim = false;
    mcc->double_sided_drive = false;
    mcc->rom_overlay_via = true;
    compat_props_add(mc->compat_props, hw_compat_mac_compact_cpu,
                     G_N_ELEMENTS(hw_compat_mac_compact_cpu));
}

static void macplus_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_CLASS(oc);

    mc->desc = "Apple Macintosh Plus";
    mc->default_ram_size = 4 * MiB;
    mc->block_default_type = IF_SCSI;
    mcc->model = MAC_COMPACT_PLUS;
    mcc->rom_size = 128 * KiB;
    mcc->min_ram_size = 1 * MiB;
    mcc->max_ram_size = 4 * MiB;
    mcc->has_scsi = true;
    mcc->has_adb = false;
    mcc->is_swim = false;
    mcc->double_sided_drive = true;
    mcc->rom_overlay_via = true;
    compat_props_add(mc->compat_props, hw_compat_mac_compact,
                     G_N_ELEMENTS(hw_compat_mac_compact));
}

static void macse_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_CLASS(oc);

    mc->desc = "Apple Macintosh SE (FDHD)";
    mc->default_ram_size = 4 * MiB;
    mc->block_default_type = IF_SCSI;
    mcc->model = MAC_COMPACT_SE;
    mcc->rom_size = 256 * KiB;
    mcc->min_ram_size = 1 * MiB;
    mcc->max_ram_size = 4 * MiB;
    mcc->has_scsi = true;
    mcc->has_adb = true;
    mcc->is_swim = true;
    mcc->double_sided_drive = true;
    mcc->rom_overlay_via = false;
    compat_props_add(mc->compat_props, hw_compat_mac_compact,
                     G_N_ELEMENTS(hw_compat_mac_compact));
}

static void macclassic_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);
    MacCompactMachineClass *mcc = MAC_COMPACT_MACHINE_CLASS(oc);

    mc->desc = "Apple Macintosh Classic";
    mc->default_ram_size = 4 * MiB;
    mc->block_default_type = IF_SCSI;
    mcc->model = MAC_COMPACT_CLASSIC;
    mcc->rom_size = 512 * KiB;
    mcc->min_ram_size = 1 * MiB;
    mcc->max_ram_size = 4 * MiB;
    mcc->has_scsi = true;
    mcc->has_adb = true;
    mcc->is_swim = true;
    mcc->double_sided_drive = true;
    mcc->rom_overlay_via = false;
    compat_props_add(mc->compat_props, hw_compat_mac_compact,
                     G_N_ELEMENTS(hw_compat_mac_compact));

    object_class_property_add_bool(oc, "rom-disk", mac_compact_get_rom_disk,
                                   mac_compact_set_rom_disk);
    object_class_property_set_description(oc, "rom-disk",
        "Set to on to boot the built-in System 6.0.3 ROM disk at 0x440000");
}

static const TypeInfo mac_compact_types[] = {
    {
        .name = TYPE_MAC_COMPACT_AUDIO,
        .parent = TYPE_SYS_BUS_DEVICE,
        .instance_size = sizeof(MacCompactAudioState),
        .class_init = mac_compact_audio_class_init,
    },
    {
        .name = TYPE_MAC_COMPACT_VIA,
        .parent = TYPE_MOS6522,
        .instance_size = sizeof(MacCompactVIAState),
        .instance_init = mac_compact_via_init,
        .class_init = mac_compact_via_class_init,
    },
    {
        .name = TYPE_MAC_COMPACT_MACHINE,
        .parent = TYPE_MACHINE,
        .abstract = true,
        .instance_size = sizeof(MacCompactMachineState),
        .class_size = sizeof(MacCompactMachineClass),
        .class_init = mac_compact_base_class_init,
        .interfaces = (const InterfaceInfo[]) {
            { TYPE_NMI },
            { }
        },
    },
    {
        .name = MACHINE_TYPE_NAME("mac128k"),
        .parent = TYPE_MAC_COMPACT_MACHINE,
        .class_init = mac128k_class_init,
    },
    {
        .name = MACHINE_TYPE_NAME("mac512k"),
        .parent = TYPE_MAC_COMPACT_MACHINE,
        .class_init = mac512k_class_init,
    },
    {
        .name = MACHINE_TYPE_NAME("macplus"),
        .parent = TYPE_MAC_COMPACT_MACHINE,
        .class_init = macplus_class_init,
    },
    {
        .name = MACHINE_TYPE_NAME("macse"),
        .parent = TYPE_MAC_COMPACT_MACHINE,
        .class_init = macse_class_init,
    },
    {
        .name = MACHINE_TYPE_NAME("macclassic"),
        .parent = TYPE_MAC_COMPACT_MACHINE,
        .class_init = macclassic_class_init,
    },
};

DEFINE_TYPES(mac_compact_types)
