/*
 * Apple Bandit PCI Host Bridge & Hammerhead Memory Controller
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#ifndef HW_PCI_HOST_BANDIT_H
#define HW_PCI_HOST_BANDIT_H

#include "hw/core/sysbus.h"
#include "hw/pci/pci_host.h"
#include "qom/object.h"

#define TYPE_BANDIT_PCI_HOST "bandit-pcihost"
OBJECT_DECLARE_SIMPLE_TYPE(BanditPciState, BANDIT_PCI_HOST)

#define TYPE_BANDIT_PCI_DEV "bandit-pci"

#define TYPE_HAMMERHEAD "hammerhead"
OBJECT_DECLARE_SIMPLE_TYPE(HammerheadState, HAMMERHEAD)

#define PCI_VENDOR_ID_APPLE        0x106b
#define PCI_DEVICE_ID_APPLE_BANDIT 0x0001
#define PCI_DEVICE_ID_APPLE_CONTROL 0x0003

#define BANDIT_IO_SIZE 0x00800000U

struct BanditPciState {
    /*< private >*/
    PCIHostState parent_obj;

    /*< public >*/
    MemoryRegion pci_mmio;
    MemoryRegion pci_io;
    MemoryRegion mmio_alias_lo;
    MemoryRegion mmio_alias_hi;
    qemu_irq irqs[4];

    uint16_t device_id;
    uint8_t revision;
    bool create_bridge_dev;
    uint64_t io_base;
    uint64_t mmio_lo_base;
    uint64_t mmio_lo_size;
    uint64_t mmio_hi_base;
    uint64_t mmio_hi_size;
};

struct HammerheadState {
    /*< private >*/
    SysBusDevice parent_obj;

    /*< public >*/
    MemoryRegion mr;
    uint32_t regs[256];
    uint32_t cpu_id;
    uint32_t who_am_i;
};

#endif /* HW_PCI_HOST_BANDIT_H */
