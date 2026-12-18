/*
 * NCR 5380 SCSI controller emulation with Macintosh pseudo-DMA
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "hw/core/irq.h"
#include "hw/scsi/ncr5380.h"
#include "migration/vmstate.h"
#include "system/block-backend.h"

/* NCR 5380 register indices ((addr >> 4) & 7) */
#define NCR_REG_DATA        0   /* R: Current SCSI Data / W: ODR */
#define NCR_REG_ICR         1   /* R/W: Initiator Command Register */
#define NCR_REG_MR          2   /* R/W: Mode Register */
#define NCR_REG_TCR         3   /* R/W: Target Command Register */
#define NCR_REG_CSR         4   /* R: Current SCSI Bus Status / W: SER */
#define NCR_REG_BSR         5   /* R: Bus and Status / W: Start DMA Send */
#define NCR_REG_IDR         6   /* R: Input Data / W: Start DMA Target Rx */
#define NCR_REG_RESET_INT   7   /* R: Reset Parity/IRQ / W: Start DMA Init Rx */

/* ICR bits */
#define ICR_DATA_BUS        0x01
#define ICR_ATN             0x02
#define ICR_SEL             0x04
#define ICR_BSY             0x08
#define ICR_ACK             0x10
#define ICR_LA              0x20
#define ICR_AIP             0x40
#define ICR_RST             0x80

/* MR bits */
#define MR_ARBITRATE        0x01
#define MR_DMA_MODE         0x02
#define MR_BSY_MON          0x04
#define MR_EOP_INT          0x08
#define MR_PARITY_INT       0x10
#define MR_PARITY_CHK       0x20
#define MR_TARGET           0x40
#define MR_BLOCK_DMA        0x80

/* CSR bits */
#define CSR_DBP             0x01
#define CSR_SEL             0x02
#define CSR_IO              0x04
#define CSR_CD              0x08
#define CSR_MSG             0x10
#define CSR_REQ             0x20
#define CSR_BSY             0x40
#define CSR_RST             0x80
#define CSR_PHASE_MASK      (CSR_IO | CSR_CD | CSR_MSG)

/* BSR bits */
#define BSR_ACK             0x01
#define BSR_ATN             0x02
#define BSR_BUSY_ERR        0x04
#define BSR_PHASE_MATCH     0x08
#define BSR_IRQ_ACTIVE      0x10
#define BSR_PARITY_ERR      0x20
#define BSR_DMA_REQ         0x40
#define BSR_END_DMA         0x80

static int ncr5380_cdb_len(uint8_t cmd)
{
    switch (cmd >> 5) {
    case 0:
        return 6;
    case 1:
    case 2:
        return 10;
    case 4:
        return 16;
    case 5:
        return 12;
    default:
        return 6;
    }
}

static uint8_t ncr5380_phase_csr_bits(NCR5380Phase phase)
{
    switch (phase) {
    case NCR5380_PHASE_DATA_OUT:
        return 0;
    case NCR5380_PHASE_DATA_IN:
        return CSR_IO;
    case NCR5380_PHASE_COMMAND:
        return CSR_CD;
    case NCR5380_PHASE_STATUS:
        return CSR_CD | CSR_IO;
    case NCR5380_PHASE_MESSAGE_OUT:
        return CSR_MSG | CSR_CD;
    case NCR5380_PHASE_MESSAGE_IN:
        return CSR_MSG | CSR_CD | CSR_IO;
    case NCR5380_PHASE_BUS_FREE:
    default:
        return 0;
    }
}

static void ncr5380_update_signals(NCR5380State *s)
{
    uint8_t phase_bits = ncr5380_phase_csr_bits(s->phase);
    bool phase_match = s->selected && (((phase_bits >> 2) & 7) == (s->tcr & 7));
    bool dma_ready = false;

    s->csr = (s->csr & ~CSR_PHASE_MASK) | phase_bits;
    if (s->selected) {
        s->csr |= CSR_BSY;
    } else {
        s->csr &= ~CSR_BSY;
    }
    if (s->icr & ICR_SEL) {
        s->csr |= CSR_SEL;
    } else {
        s->csr &= ~CSR_SEL;
    }
    if (s->icr & ICR_RST) {
        s->csr |= CSR_RST;
    } else {
        s->csr &= ~CSR_RST;
    }

    if (s->icr & ICR_ACK) {
        s->bsr |= BSR_ACK;
    } else {
        s->bsr &= ~BSR_ACK;
    }
    if (s->icr & ICR_ATN) {
        s->bsr |= BSR_ATN;
    } else {
        s->bsr &= ~BSR_ATN;
    }
    if (phase_match) {
        s->bsr |= BSR_PHASE_MATCH;
    } else {
        s->bsr &= ~BSR_PHASE_MATCH;
    }

    if ((s->mr & MR_DMA_MODE) && phase_match &&
        (s->phase == NCR5380_PHASE_DATA_IN ||
         s->phase == NCR5380_PHASE_DATA_OUT)) {
        if (!s->req_completed &&
            (s->phase == NCR5380_PHASE_DATA_OUT ||
             s->scsi_buf_pos < s->scsi_buf_len)) {
            dma_ready = true;
        }
    }

    if ((s->mr & MR_DMA_MODE) && s->dma_send &&
        s->phase == NCR5380_PHASE_STATUS && (s->bsr & BSR_END_DMA)) {
        dma_ready = true;
    }

    if (dma_ready) {
        s->bsr |= BSR_DMA_REQ;
    } else {
        s->bsr &= ~BSR_DMA_REQ;
    }

    qemu_set_irq(s->drq, dma_ready ? 1 : 0);
    qemu_set_irq(s->irq, (s->bsr & BSR_IRQ_ACTIVE) ? 1 : 0);
}

static void ncr5380_release_req(NCR5380State *s)
{
    if (s->current_req) {
        s->current_req->hba_private = NULL;
        scsi_req_cancel(s->current_req);
        scsi_req_unref(s->current_req);
        s->current_req = NULL;
    }
    s->scsi_buf = NULL;
    s->scsi_buf_len = 0;
    s->scsi_buf_pos = 0;
    s->req_completed = false;
    s->req_in_flight = false;
}

static void ncr5380_bus_free(NCR5380State *s)
{
    ncr5380_release_req(s);
    s->selected = false;
    s->phase = NCR5380_PHASE_BUS_FREE;
    s->csr &= ~(CSR_BSY | CSR_REQ | CSR_PHASE_MASK);
    s->cdb_len = 0;
    s->cdb_expected = 0;
    s->pending_req_on_ack_fall = false;
    s->pending_phase_req = false;
    s->dma_send = false;
    ncr5380_update_signals(s);
}

static void ncr5380_ensure_data(NCR5380State *s)
{
    if (!s->current_req || s->req_completed ||
        s->scsi_buf_pos < s->scsi_buf_len) {
        return;
    }

    if (!s->req_in_flight) {
        s->req_in_flight = true;
        scsi_req_continue(s->current_req);
    }

    while (!s->req_completed && s->scsi_buf_pos >= s->scsi_buf_len &&
           s->current_req && s->current_req->dev &&
           s->current_req->dev->conf.blk) {
        blk_drain(s->current_req->dev->conf.blk);
        if (!s->req_completed && s->scsi_buf_pos >= s->scsi_buf_len &&
            !s->req_in_flight) {
            s->req_in_flight = true;
            scsi_req_continue(s->current_req);
        } else {
            break;
        }
    }
}

static void ncr5380_enter_status(NCR5380State *s)
{
    s->phase = NCR5380_PHASE_STATUS;
    s->cur_data = s->status_byte;
    if (s->mr & MR_DMA_MODE) {
        s->bsr |= BSR_END_DMA;
        if (s->mr & MR_EOP_INT) {
            s->bsr |= BSR_IRQ_ACTIVE;
        }
    }
    if (s->icr & ICR_ACK) {
        s->pending_req_on_ack_fall = false;
        s->pending_phase_req = true;
        s->csr &= ~CSR_REQ;
    } else {
        s->pending_req_on_ack_fall = false;
        s->pending_phase_req = false;
        s->csr |= CSR_REQ;
    }
    ncr5380_update_signals(s);
}

static void ncr5380_transfer_data(SCSIRequest *req, uint32_t len)
{
    NCR5380State *s = req->hba_private;

    if (!s || req != s->current_req) {
        return;
    }

    s->req_in_flight = false;
    s->scsi_buf = scsi_req_get_buf(req);
    s->scsi_buf_len = (int)len;
    s->scsi_buf_pos = 0;

    if (req->cmd.mode == SCSI_XFER_TO_DEV) {
        s->phase = NCR5380_PHASE_DATA_OUT;
    } else {
        s->phase = NCR5380_PHASE_DATA_IN;
        if (s->scsi_buf_len > 0) {
            s->cur_data = s->scsi_buf[0];
        }
    }

    if (s->icr & ICR_ACK) {
        s->pending_req_on_ack_fall = false;
        s->pending_phase_req = true;
        s->csr &= ~CSR_REQ;
    } else {
        s->pending_req_on_ack_fall = false;
        s->pending_phase_req = false;
        s->csr |= CSR_REQ;
    }
    ncr5380_update_signals(s);
}

static void ncr5380_command_complete(SCSIRequest *req, size_t resid)
{
    NCR5380State *s = req->hba_private;

    if (!s || req != s->current_req) {
        return;
    }

    s->req_in_flight = false;
    s->status_byte = (uint8_t)req->status;
    s->req_completed = true;
    s->scsi_buf = NULL;
    s->scsi_buf_len = 0;
    s->scsi_buf_pos = 0;
    s->current_req = NULL;
    req->hba_private = NULL;
    scsi_req_unref(req);

    ncr5380_enter_status(s);
}

static void ncr5380_request_cancelled(SCSIRequest *req)
{
    NCR5380State *s = req->hba_private;

    if (s && req == s->current_req) {
        s->current_req = NULL;
        req->hba_private = NULL;
        s->req_in_flight = false;
        s->req_completed = true;
    }
}

static const struct SCSIBusInfo ncr5380_scsi_info = {
    .tcq = false,
    .max_target = 7,
    .max_lun = 1,
    .transfer_data = ncr5380_transfer_data,
    .complete = ncr5380_command_complete,
    .cancel = ncr5380_request_cancelled,
};

static void ncr5380_submit_cdb(NCR5380State *s)
{
    SCSIDevice *dev = scsi_device_find(&s->bus, 0, s->target_id, 0);
    int32_t n;

    if (!dev) {
        ncr5380_bus_free(s);
        return;
    }

    ncr5380_release_req(s);
    s->req_completed = false;
    s->status_byte = 0;
    s->current_req = scsi_req_new(dev, 0, 0, s->cdb, s->cdb_len, s);
    s->req_in_flight = true;
    n = scsi_req_enqueue(s->current_req);
    if (n != 0) {
        s->req_in_flight = true;
        scsi_req_continue(s->current_req);
        if (!s->req_completed && s->scsi_buf_pos >= s->scsi_buf_len &&
            s->current_req && s->current_req->dev &&
            s->current_req->dev->conf.blk) {
            blk_drain(s->current_req->dev->conf.blk);
        }
    }
}

static void ncr5380_ack_rising(NCR5380State *s)
{
    s->csr &= ~CSR_REQ;
    switch (s->phase) {
    case NCR5380_PHASE_COMMAND:
        if (s->cdb_len < NCR5380_CDB_MAX) {
            s->cdb[s->cdb_len++] = s->odr;
            if (s->cdb_len == 1) {
                s->cdb_expected = ncr5380_cdb_len(s->cdb[0]);
            }
            if (s->cdb_len >= s->cdb_expected) {
                ncr5380_submit_cdb(s);
            } else {
                s->pending_req_on_ack_fall = true;
            }
        }
        break;
    case NCR5380_PHASE_DATA_IN:
        if (s->scsi_buf_pos < s->scsi_buf_len) {
            s->scsi_buf_pos++;
        }
        s->pending_req_on_ack_fall = true;
        break;
    case NCR5380_PHASE_DATA_OUT:
        if (s->scsi_buf && s->scsi_buf_pos < s->scsi_buf_len) {
            s->scsi_buf[s->scsi_buf_pos++] = s->odr;
        }
        s->pending_req_on_ack_fall = true;
        break;
    case NCR5380_PHASE_STATUS:
    case NCR5380_PHASE_MESSAGE_IN:
    case NCR5380_PHASE_MESSAGE_OUT:
        s->pending_req_on_ack_fall = true;
        break;
    default:
        break;
    }
    ncr5380_update_signals(s);
}

static void ncr5380_ack_falling(NCR5380State *s)
{
    if (s->pending_phase_req) {
        s->pending_phase_req = false;
        if (s->phase == NCR5380_PHASE_DATA_IN &&
            s->scsi_buf && s->scsi_buf_pos < s->scsi_buf_len) {
            s->cur_data = s->scsi_buf[s->scsi_buf_pos];
        }
        s->csr |= CSR_REQ;
        ncr5380_update_signals(s);
        return;
    }
    if (!s->pending_req_on_ack_fall) {
        ncr5380_update_signals(s);
        return;
    }
    s->pending_req_on_ack_fall = false;
    s->pending_phase_req = false;

    switch (s->phase) {
    case NCR5380_PHASE_COMMAND:
        s->csr |= CSR_REQ;
        break;
    case NCR5380_PHASE_DATA_IN:
        ncr5380_ensure_data(s);
        if (!s->req_completed && s->scsi_buf_pos < s->scsi_buf_len) {
            s->cur_data = s->scsi_buf[s->scsi_buf_pos];
            s->csr |= CSR_REQ;
        } else if (s->req_completed) {
            ncr5380_enter_status(s);
        }
        break;
    case NCR5380_PHASE_DATA_OUT:
        ncr5380_ensure_data(s);
        if (!s->req_completed && s->scsi_buf_pos < s->scsi_buf_len) {
            s->csr |= CSR_REQ;
        } else if (s->req_completed) {
            ncr5380_enter_status(s);
        }
        break;
    case NCR5380_PHASE_STATUS:
        s->phase = NCR5380_PHASE_MESSAGE_IN;
        s->cur_data = 0x00;
        s->csr |= CSR_REQ;
        break;
    case NCR5380_PHASE_MESSAGE_IN:
        ncr5380_bus_free(s);
        return;
    case NCR5380_PHASE_MESSAGE_OUT:
        if (s->icr & ICR_ATN) {
            s->csr |= CSR_REQ;
        } else {
            s->phase = NCR5380_PHASE_COMMAND;
            s->cdb_len = 0;
            s->csr |= CSR_REQ;
        }
        break;
    default:
        break;
    }
    ncr5380_update_signals(s);
}

static uint8_t ncr5380_pdma_read_byte(NCR5380State *s)
{
    uint8_t val = 0;

    if (s->phase != NCR5380_PHASE_DATA_IN) {
        return 0;
    }

    ncr5380_ensure_data(s);
    if (s->scsi_buf && s->scsi_buf_pos < s->scsi_buf_len) {
        val = s->scsi_buf[s->scsi_buf_pos++];
        s->cur_data = val;
    }
    if (s->scsi_buf_pos >= s->scsi_buf_len) {
        ncr5380_ensure_data(s);
    }
    ncr5380_update_signals(s);
    return val;
}

static void ncr5380_pdma_write_byte(NCR5380State *s, uint8_t val)
{
    if (s->phase != NCR5380_PHASE_DATA_OUT) {
        return;
    }

    ncr5380_ensure_data(s);
    if (s->scsi_buf && s->scsi_buf_pos < s->scsi_buf_len) {
        s->scsi_buf[s->scsi_buf_pos++] = val;
    }
    if (s->scsi_buf_pos >= s->scsi_buf_len) {
        ncr5380_ensure_data(s);
    }
    ncr5380_update_signals(s);
}

static void ncr5380_try_select(NCR5380State *s)
{
    uint8_t mask;
    int id;

    if (s->selected || s->phase != NCR5380_PHASE_BUS_FREE) {
        return;
    }
    if (!(s->icr & ICR_SEL) || (s->icr & ICR_BSY) || (s->mr & MR_TARGET)) {
        return;
    }
    mask = s->odr & 0x7F;
    if (!mask) {
        return;
    }
    id = ctz32(mask);
    if (id < 7 && scsi_device_find(&s->bus, 0, id, 0)) {
        s->selected = true;
        s->target_id = (uint8_t)id;
        s->bsr &= ~BSR_END_DMA;
        ncr5380_update_signals(s);
    }
}

static uint64_t ncr5380_read(void *opaque, hwaddr addr, unsigned size)
{
    NCR5380State *s = NCR5380(opaque);
    uint8_t reg;

    /* A9 (0x200) selects pseudo-DMA with DACK */
    if (addr & 0x200) {
        uint64_t val = 0;
        unsigned i;

        for (i = 0; i < size; i++) {
            val = (val << 8) | ncr5380_pdma_read_byte(s);
        }
        return val;
    }

    reg = (addr >> 4) & 7;
    switch (reg) {
    case NCR_REG_DATA:
        if (s->phase == NCR5380_PHASE_DATA_IN &&
            s->scsi_buf && s->scsi_buf_pos < s->scsi_buf_len) {
            return s->scsi_buf[s->scsi_buf_pos];
        }
        return s->cur_data;
    case NCR_REG_ICR:
        return s->icr;
    case NCR_REG_MR:
        return s->mr;
    case NCR_REG_TCR:
        return s->tcr;
    case NCR_REG_CSR:
        ncr5380_update_signals(s);
        return s->csr;
    case NCR_REG_BSR:
        ncr5380_update_signals(s);
        return s->bsr;
    case NCR_REG_IDR:
        return s->cur_data;
    case NCR_REG_RESET_INT:
        s->bsr &= ~(BSR_PARITY_ERR | BSR_IRQ_ACTIVE | BSR_BUSY_ERR);
        ncr5380_update_signals(s);
        return 0;
    default:
        return 0;
    }
}

static void ncr5380_write(void *opaque, hwaddr addr, uint64_t value,
                          unsigned size)
{
    NCR5380State *s = NCR5380(opaque);
    uint8_t reg;
    uint8_t v = (uint8_t)value;

    /* A9 (0x200) selects pseudo-DMA with DACK */
    if (addr & 0x200) {
        unsigned i;

        for (i = 0; i < size; i++) {
            uint8_t byte = (uint8_t)(value >> ((size - 1 - i) * 8));
            ncr5380_pdma_write_byte(s, byte);
        }
        return;
    }

    reg = (addr >> 4) & 7;
    switch (reg) {
    case NCR_REG_DATA:
        s->odr = v;
        s->cur_data = v;
        ncr5380_try_select(s);
        break;
    case NCR_REG_ICR: {
        uint8_t prev = s->icr;
        s->icr = v;

        if (v & ICR_RST) {
            ncr5380_bus_free(s);
            s->mr = 0;
            s->tcr = 0;
            s->bsr = 0;
            s->icr = v;
            ncr5380_update_signals(s);
            break;
        }

        /* Selection */
        ncr5380_try_select(s);
        if ((prev & ICR_SEL) && !(v & ICR_SEL) && s->selected &&
            s->phase == NCR5380_PHASE_BUS_FREE) {
            s->phase = (v & ICR_ATN) ? NCR5380_PHASE_MESSAGE_OUT
                                     : NCR5380_PHASE_COMMAND;
            s->cdb_len = 0;
            s->cdb_expected = 0;
            s->csr |= CSR_REQ;
        }

        /* ACK handshake */
        if (!(prev & ICR_ACK) && (v & ICR_ACK)) {
            ncr5380_ack_rising(s);
        } else if ((prev & ICR_ACK) && !(v & ICR_ACK)) {
            ncr5380_ack_falling(s);
        } else {
            ncr5380_update_signals(s);
        }
        break;
    }
    case NCR_REG_MR:
        s->mr = v;
        if (v & MR_ARBITRATE) {
            /* Immediate arbitration win in single-initiator QEMU */
            s->icr |= ICR_AIP;
            s->icr &= ~ICR_LA;
        } else {
            s->icr &= ~ICR_AIP;
        }
        if (!(v & MR_DMA_MODE)) {
            s->bsr &= ~(BSR_DMA_REQ | BSR_END_DMA);
            s->dma_send = false;
        }
        ncr5380_update_signals(s);
        break;
    case NCR_REG_TCR:
        s->tcr = v & 0x07;
        ncr5380_update_signals(s);
        break;
    case NCR_REG_CSR:
        /* W: Select Enable Register */
        s->ser = v;
        break;
    case NCR_REG_BSR:
        /* W: Start DMA Send (Data-Out) */
        s->dma_send = true;
        s->bsr &= ~BSR_END_DMA;
        ncr5380_update_signals(s);
        break;
    case NCR_REG_IDR:
        /* W: Start DMA Target Receive */
        break;
    case NCR_REG_RESET_INT:
        /* W: Start DMA Initiator Receive (Data-In) */
        s->dma_send = false;
        s->bsr &= ~BSR_END_DMA;
        ncr5380_ensure_data(s);
        ncr5380_update_signals(s);
        break;
    default:
        break;
    }
}

static const MemoryRegionOps ncr5380_ops = {
    .read = ncr5380_read,
    .write = ncr5380_write,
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

static void ncr5380_reset_hold(Object *obj, ResetType type)
{
    NCR5380State *s = NCR5380(obj);

    ncr5380_bus_free(s);
    s->odr = 0;
    s->icr = 0;
    s->mr = 0;
    s->tcr = 0;
    s->csr = 0;
    s->bsr = 0;
    s->ser = 0;
    s->cur_data = 0;
}

static void ncr5380_realize(DeviceState *dev, Error **errp)
{
    NCR5380State *s = NCR5380(dev);

    scsi_bus_init(&s->bus, sizeof(s->bus), dev, &ncr5380_scsi_info);
}

static void ncr5380_init(Object *obj)
{
    NCR5380State *s = NCR5380(obj);
    SysBusDevice *sbd = SYS_BUS_DEVICE(obj);

    memory_region_init_io(&s->mmio, obj, &ncr5380_ops, s, "ncr5380", 0x80000);
    sysbus_init_mmio(sbd, &s->mmio);
    sysbus_init_irq(sbd, &s->irq);
    sysbus_init_irq(sbd, &s->drq);
}

static const VMStateDescription vmstate_ncr5380 = {
    .name = "ncr5380",
    .version_id = 1,
    .minimum_version_id = 1,
    .fields = (const VMStateField[]) {
        VMSTATE_UINT8(odr, NCR5380State),
        VMSTATE_UINT8(icr, NCR5380State),
        VMSTATE_UINT8(mr, NCR5380State),
        VMSTATE_UINT8(tcr, NCR5380State),
        VMSTATE_UINT8(csr, NCR5380State),
        VMSTATE_UINT8(bsr, NCR5380State),
        VMSTATE_UINT8(ser, NCR5380State),
        VMSTATE_UINT8(cur_data, NCR5380State),
        VMSTATE_BOOL(selected, NCR5380State),
        VMSTATE_UINT8(target_id, NCR5380State),
        VMSTATE_END_OF_LIST(),
    },
};

static void ncr5380_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    ResettableClass *rc = RESETTABLE_CLASS(klass);

    dc->realize = ncr5380_realize;
    dc->vmsd = &vmstate_ncr5380;
    rc->phases.hold = ncr5380_reset_hold;
}

static const TypeInfo ncr5380_info = {
    .name = TYPE_NCR5380,
    .parent = TYPE_SYS_BUS_DEVICE,
    .instance_size = sizeof(NCR5380State),
    .instance_init = ncr5380_init,
    .class_init = ncr5380_class_init,
};

static void ncr5380_register_types(void)
{
    type_register_static(&ncr5380_info);
}

type_init(ncr5380_register_types)
