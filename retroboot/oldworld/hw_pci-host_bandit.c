/*
 * Apple Bandit PCI Host Bridge & Hammerhead Memory Controller
 * (Power Macintosh 7500/8500/9500 "TNT" architecture)
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "hw/core/irq.h"
#include "hw/core/qdev-properties.h"
#include "hw/pci/pci.h"
#include "hw/pci/pci_device.h"
#include "hw/pci-host/bandit.h"
#include "migration/vmstate.h"
#include "qemu/log.h"
#include "qemu/module.h"
#include "qemu/units.h"
#include "system/address-spaces.h"

/* --------------------------------------------------------------------------
 * Hammerhead Memory & Board Controller (0xF8000000)
 * -------------------------------------------------------------------------- */

enum {
    HH_REG_CPU_ID     = 0x00, /* 0x000: board/CPU ID (0x39 = TNT) */
    HH_REG_MEM_CTRL   = 0x01, /* 0x010 */
    HH_REG_WHO_AM_I   = 0x02, /* 0x020: Chaos/7500 flags (bit 31 = Chaos/7500) */
    HH_REG_BUS_SPEED  = 0x03, /* 0x030: bus speed bits [29:27] (3 = 50 MHz) */
    HH_REG_MEM_TIM0   = 0x09, /* 0x090 */
    HH_REG_MEM_TIM1   = 0x0A, /* 0x0A0 */
    HH_REG_L2_CACHE   = 0x0B, /* 0x0B0 */
    HH_REG_ARBITER    = 0x0C, /* 0x0C0 */
};

static uint64_t hammerhead_read(void *opaque, hwaddr addr, unsigned size)
{
    HammerheadState *s = HAMMERHEAD(opaque);
    uint32_t reg = (addr >> 4) & 0xFFU;

    switch (reg) {
    case HH_REG_CPU_ID:
        return s->cpu_id;
    case HH_REG_WHO_AM_I:
    case HH_REG_BUS_SPEED:
        return s->regs[reg];
    default:
        qemu_log_mask(LOG_UNIMP, "hammerhead: read reg 0x%" HWADDR_PRIx " -> 0x%x\n",
                      addr, s->regs[reg]);
        return s->regs[reg];
    }
}

static void hammerhead_write(void *opaque, hwaddr addr, uint64_t val, unsigned size)
{
    HammerheadState *s = HAMMERHEAD(opaque);
    uint32_t reg = (addr >> 4) & 0xFFU;

    qemu_log_mask(LOG_UNIMP, "hammerhead: write reg 0x%" HWADDR_PRIx " = 0x%" PRIx64 "\n",
                  addr, val);
    s->regs[reg] = (uint32_t)val;
}

static const MemoryRegionOps hammerhead_ops = {
    .read = hammerhead_read,
    .write = hammerhead_write,
    .endianness = DEVICE_BIG_ENDIAN,
    .valid = {
        .min_access_size = 1,
        .max_access_size = 4,
    },
    .impl = {
        .min_access_size = 4,
        .max_access_size = 4,
    },
};

static void hammerhead_reset(DeviceState *dev)
{
    HammerheadState *s = HAMMERHEAD(dev);

    memset(s->regs, 0, sizeof(s->regs));
    s->regs[HH_REG_CPU_ID] = s->cpu_id;
    s->regs[HH_REG_WHO_AM_I] = s->who_am_i;
    s->regs[HH_REG_BUS_SPEED] = 0x58000000U;
}

static void hammerhead_realize(DeviceState *dev, Error **errp)
{
    HammerheadState *s = HAMMERHEAD(dev);
    SysBusDevice *sbd = SYS_BUS_DEVICE(dev);

    memory_region_init_io(&s->mr, OBJECT(dev), &hammerhead_ops, s,
                          "hammerhead", 0x1000);
    sysbus_init_mmio(sbd, &s->mr);
}

static const Property hammerhead_properties[] = {
    DEFINE_PROP_UINT32("cpu-id", HammerheadState, cpu_id, 0x39000000U),
    DEFINE_PROP_UINT32("who-am-i", HammerheadState, who_am_i, 0x80000000U),
};

static const VMStateDescription vmstate_hammerhead = {
    .name = "hammerhead",
    .version_id = 1,
    .minimum_version_id = 1,
    .fields = (const VMStateField[]) {
        VMSTATE_UINT32_ARRAY(regs, HammerheadState, 256),
        VMSTATE_END_OF_LIST()
    }
};

static void hammerhead_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);

    dc->realize = hammerhead_realize;
    device_class_set_legacy_reset(dc, hammerhead_reset);
    dc->vmsd = &vmstate_hammerhead;
    device_class_set_props(dc, hammerhead_properties);
}

static const TypeInfo hammerhead_info = {
    .name          = TYPE_HAMMERHEAD,
    .parent        = TYPE_SYS_BUS_DEVICE,
    .instance_size = sizeof(HammerheadState),
    .class_init    = hammerhead_class_init,
};

/* --------------------------------------------------------------------------
 * Bandit / Chaos PCI Host Bridge (0xF2000000 / 0xF0000000)
 * -------------------------------------------------------------------------- */

static PCIDevice *bandit_pci_resolve(PCIHostState *phb, hwaddr addr,
                                     uint32_t *out_reg)
{
    uint32_t cfg = phb->config_reg;

    if (cfg & 1U) {
        /* Type-1 configuration cycle */
        *out_reg = (cfg & 0xFCU) | ((uint32_t)addr & 3U);
        return pci_find_device(phb->bus, (cfg >> 16) & 0xFFU,
                               (cfg >> 8) & 0xFFU);
    }

    /* Type-0 configuration cycle: one-hot IDSEL in AD[11..31] */
    uint32_t idsel = cfg & 0xFFFFF800U;
    if (!idsel) {
        return NULL;
    }
    uint32_t slot = ctz32(idsel);
    uint32_t func = (cfg >> 8) & 7U;
    *out_reg = (cfg & 0xFCU) | ((uint32_t)addr & 3U);
    return pci_find_device(phb->bus, 0, PCI_DEVFN(slot, func));
}

static uint64_t bandit_pci_data_read(void *opaque, hwaddr addr, unsigned size)
{
    PCIHostState *phb = PCI_HOST_BRIDGE(opaque);
    uint32_t reg = 0;
    PCIDevice *d = bandit_pci_resolve(phb, addr, &reg);

    if (!d) {
        return MAKE_64BIT_MASK(0, size * 8);
    }
    return pci_host_config_read_common(d, reg, pci_config_size(d), size);
}

static void bandit_pci_data_write(void *opaque, hwaddr addr,
                                  uint64_t val, unsigned size)
{
    PCIHostState *phb = PCI_HOST_BRIDGE(opaque);
    uint32_t reg = 0;
    PCIDevice *d = bandit_pci_resolve(phb, addr, &reg);

    if (!d) {
        return;
    }
    pci_host_config_write_common(d, reg, pci_config_size(d), val, size);
}

static const MemoryRegionOps bandit_pci_data_ops = {
    .read = bandit_pci_data_read,
    .write = bandit_pci_data_write,
    .endianness = DEVICE_LITTLE_ENDIAN,
};

static int bandit_pci_map_irq(PCIDevice *pci_dev, int irq_num)
{
    int slot = PCI_SLOT(pci_dev->devfn);
    switch (slot) {
    case 0x0D: /* PCI slot A1 */
        return 0;
    case 0x0E: /* PCI slot B1 */
        return 1;
    case 0x0F: /* PCI slot C1 */
        return 2;
    default:
        return (irq_num + slot) & 3;
    }
}

static void bandit_pci_set_irq(void *opaque, int irq_num, int level)
{
    BanditPciState *s = BANDIT_PCI_HOST(opaque);

    if (irq_num >= 0 && irq_num < ARRAY_SIZE(s->irqs) && s->irqs[irq_num]) {
        qemu_set_irq(s->irqs[irq_num], level);
    }
}

static void bandit_pci_dev_realize(PCIDevice *d, Error **errp)
{
    /* Bandit allows writes to host-bridge control registers (0x50..0x7F) */
    memset(d->wmask + 0x50, 0xFF, 0x30);
    d->config[PCI_COMMAND] = PCI_COMMAND_MEMORY | PCI_COMMAND_MASTER;
}

static void bandit_pci_dev_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);
    PCIDeviceClass *pdc = PCI_DEVICE_CLASS(klass);

    pdc->realize = bandit_pci_dev_realize;
    pdc->vendor_id = PCI_VENDOR_ID_APPLE;
    pdc->device_id = PCI_DEVICE_ID_APPLE_BANDIT;
    pdc->revision = 0x03;
    pdc->class_id = PCI_CLASS_BRIDGE_HOST;
    dc->user_creatable = false;
}

static const TypeInfo bandit_pci_dev_info = {
    .name          = TYPE_BANDIT_PCI_DEV,
    .parent        = TYPE_PCI_DEVICE,
    .instance_size = sizeof(PCIDevice),
    .class_init    = bandit_pci_dev_class_init,
    .interfaces = (const InterfaceInfo[]) {
        { INTERFACE_CONVENTIONAL_PCI_DEVICE },
        { },
    },
};

static void bandit_realize(DeviceState *dev, Error **errp)
{
    BanditPciState *s = BANDIT_PCI_HOST(dev);
    PCIHostState *phb = PCI_HOST_BRIDGE(dev);
    SysBusDevice *sbd = SYS_BUS_DEVICE(dev);
    MemoryRegion *sysmem = get_system_memory();

    memory_region_init(&s->pci_mmio, OBJECT(dev), "bandit-pci-mmio",
                       0x100000000ULL);
    memory_region_init_io(&s->pci_io, OBJECT(dev), &unassigned_io_ops,
                          dev, "bandit-pci-io", BANDIT_IO_SIZE);

    phb->bus = pci_register_root_bus(dev, NULL, bandit_pci_set_irq,
                                     bandit_pci_map_irq, s,
                                     &s->pci_mmio, &s->pci_io,
                                     PCI_DEVFN(11, 0), 4, TYPE_PCI_BUS);

    memory_region_init_io(&phb->conf_mem, OBJECT(dev), &pci_host_conf_le_ops,
                          dev, "bandit-pci-conf", 4 * KiB);
    memory_region_init_io(&phb->data_mem, OBJECT(dev), &bandit_pci_data_ops,
                          dev, "bandit-pci-data", 4 * KiB);

    sysbus_init_mmio(sbd, &phb->conf_mem);
    sysbus_init_mmio(sbd, &phb->data_mem);
    qdev_init_gpio_out_named(dev, s->irqs, "bandit-pci-irq", 4);

    if (s->create_bridge_dev) {
        PCIDevice *br = pci_create_simple(phb->bus, PCI_DEVFN(11, 0),
                                          TYPE_BANDIT_PCI_DEV);
        pci_set_word(br->config + PCI_DEVICE_ID, s->device_id);
        br->config[PCI_REVISION_ID] = s->revision;
    }

    if (s->io_base) {
        memory_region_add_subregion(sysmem, s->io_base, &s->pci_io);
    }
    if (s->mmio_lo_size) {
        memory_region_init_alias(&s->mmio_alias_lo, OBJECT(dev),
                                 "bandit-pci-mmio-lo", &s->pci_mmio,
                                 s->mmio_lo_base, s->mmio_lo_size);
        memory_region_add_subregion(sysmem, s->mmio_lo_base, &s->mmio_alias_lo);
    }
    if (s->mmio_hi_size) {
        memory_region_init_alias(&s->mmio_alias_hi, OBJECT(dev),
                                 "bandit-pci-mmio-hi", &s->pci_mmio,
                                 s->mmio_hi_base, s->mmio_hi_size);
        memory_region_add_subregion(sysmem, s->mmio_hi_base, &s->mmio_alias_hi);
    }
}

static const Property bandit_properties[] = {
    DEFINE_PROP_UINT16("device-id", BanditPciState, device_id,
                       PCI_DEVICE_ID_APPLE_BANDIT),
    DEFINE_PROP_UINT8("revision", BanditPciState, revision, 0x03),
    DEFINE_PROP_BOOL("create-bridge-dev", BanditPciState,
                     create_bridge_dev, true),
    DEFINE_PROP_UINT64("io-base", BanditPciState, io_base, 0xF2000000ULL),
    DEFINE_PROP_UINT64("mmio-lo-base", BanditPciState,
                       mmio_lo_base, 0x80000000ULL),
    DEFINE_PROP_UINT64("mmio-lo-size", BanditPciState,
                       mmio_lo_size, 0x10000000ULL),
    DEFINE_PROP_UINT64("mmio-hi-base", BanditPciState,
                       mmio_hi_base, 0xF3000000ULL),
    DEFINE_PROP_UINT64("mmio-hi-size", BanditPciState,
                       mmio_hi_size, 0x01000000ULL),
};

static void bandit_class_init(ObjectClass *klass, const void *data)
{
    DeviceClass *dc = DEVICE_CLASS(klass);

    dc->realize = bandit_realize;
    device_class_set_props(dc, bandit_properties);
    set_bit(DEVICE_CATEGORY_BRIDGE, dc->categories);
}

static const TypeInfo bandit_pci_info = {
    .name          = TYPE_BANDIT_PCI_HOST,
    .parent        = TYPE_PCI_HOST_BRIDGE,
    .instance_size = sizeof(BanditPciState),
    .class_init    = bandit_class_init,
};

static void bandit_register_types(void)
{
    type_register_static(&hammerhead_info);
    type_register_static(&bandit_pci_dev_info);
    type_register_static(&bandit_pci_info);
}

type_init(bandit_register_types)
