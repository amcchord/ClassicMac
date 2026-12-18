/*
 * NCR 5380 SCSI controller emulation for compact Macintosh
 *
 * Copyright (c) 2026 RetroBoot contributors
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_SCSI_NCR5380_H
#define HW_SCSI_NCR5380_H

#include "hw/core/sysbus.h"
#include "hw/scsi/scsi.h"
#include "qom/object.h"

#define TYPE_NCR5380 "ncr5380"
OBJECT_DECLARE_SIMPLE_TYPE(NCR5380State, NCR5380)

#define NCR5380_CDB_MAX 16

typedef enum {
    NCR5380_PHASE_BUS_FREE = 0,
    NCR5380_PHASE_DATA_OUT,
    NCR5380_PHASE_DATA_IN,
    NCR5380_PHASE_COMMAND,
    NCR5380_PHASE_STATUS,
    NCR5380_PHASE_MESSAGE_OUT,
    NCR5380_PHASE_MESSAGE_IN,
} NCR5380Phase;

struct NCR5380State {
    SysBusDevice parent_obj;

    MemoryRegion mmio;
    SCSIBus bus;
    qemu_irq irq;
    qemu_irq drq;

    /* 5380 registers */
    uint8_t odr;
    uint8_t icr;
    uint8_t mr;
    uint8_t tcr;
    uint8_t csr;
    uint8_t bsr;
    uint8_t ser;
    uint8_t cur_data;

    /* Bus / transfer state */
    bool selected;
    uint8_t target_id;
    NCR5380Phase phase;

    uint8_t cdb[NCR5380_CDB_MAX];
    int cdb_len;
    int cdb_expected;

    SCSIRequest *current_req;
    uint8_t *scsi_buf;
    int scsi_buf_len;
    int scsi_buf_pos;
    bool req_completed;
    bool req_in_flight;
    bool pending_req_on_ack_fall;
    bool pending_phase_req;
    bool dma_send;
    uint8_t status_byte;
};

#endif /* HW_SCSI_NCR5380_H */
