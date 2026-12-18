/*
 * Power Macintosh 7500/8500/9500 ("TNT") machine emulation
 * (Hammerhead + Bandit + Chaos/Control + GrandCentral + MESH + CUDA)
 *
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qapi/error.h"
#include "hw/core/boards.h"
#include "hw/core/irq.h"
#include "hw/core/loader.h"
#include "hw/core/qdev-properties.h"
#include "hw/core/qdev-properties-system.h"
#include "hw/core/sysbus.h"
#include "hw/display/mac_control.h"
#include "hw/input/adb.h"
#include "hw/misc/macio/grandcentral.h"
#include "hw/pci/pci.h"
#include "hw/pci/pci_host.h"
#include "hw/pci-host/bandit.h"
#include "hw/ppc/mac_pmac7500.h"
#include "hw/ppc/ppc.h"
#include "hw/scsi/scsi.h"
#include "qemu/datadir.h"
#include "qemu/error-report.h"
#include "qemu/units.h"
#include "system/address-spaces.h"
#include "system/blockdev.h"
#include "system/reset.h"
#include "system/system.h"
#include "target/ppc/cpu.h"

#define PMAC7500_TB_FREQ   12500000UL /* 50 MHz bus / 4 */

static void pmac7500_cpu_reset(void *opaque)
{
    PowerPCCPU *cpu = opaque;
    CPUPPCState *env = &cpu->env;

    cpu_reset(CPU(cpu));
    cpu_ppc_tb_reset(env);
    env->nip = 0xFFF00100UL;
}

static void pmac7500_init(MachineState *machine)
{
    MemoryRegion *sysmem = get_system_memory();
    PowerPCCPU *cpu;
    CPUPPCState *env;
    DeviceState *hh_dev, *bandit_dev, *chaos_dev, *gc_dev, *mesh_dev;
    PCIDevice *gc_pci, *ctrl_pci;
    GrandCentralState *gc;
    ADBBusState *adb_bus;
    DriveInfo *dinfo;
    MemoryRegion *rom_mr;
    g_autofree char *bios_path = NULL;
    int rom_size;

    /* CPU: PowerPC 604e */
    cpu = POWERPC_CPU(cpu_create(machine->cpu_type));
    env = &cpu->env;
    if (PPC_INPUT(env) != PPC_FLAGS_INPUT_6xx) {
        error_report("pmac7500: incompatible CPU bus model");
        exit(1);
    }
    cpu_ppc_tb_init(env, PMAC7500_TB_FREQ);
    qemu_register_reset(pmac7500_cpu_reset, cpu);

    /* RAM up to 512 MiB */
    if (machine->ram_size > 512 * MiB) {
        error_report("pmac7500: maximum RAM size is 512 MiB");
        exit(1);
    }
    memory_region_add_subregion(sysmem, 0, machine->ram);

    /* 4 MiB Old World PowerPC ROM at 0xFFC00000 */
    rom_mr = g_new(MemoryRegion, 1);
    memory_region_init_rom(rom_mr, NULL, "pmac7500.rom",
                           PMAC7500_ROM_SIZE, &error_fatal);
    memory_region_add_subregion(sysmem, PMAC7500_ROM_BASE, rom_mr);

    if (!machine->firmware) {
        error_report("pmac7500: -bios <pmac-7500-rom.bin> is required");
        exit(1);
    }
    bios_path = qemu_find_file(QEMU_FILE_TYPE_BIOS, machine->firmware);
    if (!bios_path) {
        error_report("pmac7500: could not find ROM image '%s'", machine->firmware);
        exit(1);
    }
    rom_size = load_image_targphys(bios_path, PMAC7500_ROM_BASE,
                                   PMAC7500_ROM_SIZE, &error_fatal);
    if (rom_size < 0 || rom_size > PMAC7500_ROM_SIZE) {
        error_report("pmac7500: invalid ROM image '%s'", bios_path);
        exit(1);
    }

    /* Hammerhead memory/board controller @ 0xF8000000 */
    hh_dev = qdev_new(TYPE_HAMMERHEAD);
    sysbus_realize_and_unref(SYS_BUS_DEVICE(hh_dev), &error_fatal);
    sysbus_mmio_map(SYS_BUS_DEVICE(hh_dev), 0, PMAC7500_HAMMERHEAD_BASE);

    /* Bandit 0 PCI host bridge @ 0xF2000000 */
    bandit_dev = qdev_new(TYPE_BANDIT_PCI_HOST);
    sysbus_realize_and_unref(SYS_BUS_DEVICE(bandit_dev), &error_fatal);
    sysbus_mmio_map(SYS_BUS_DEVICE(bandit_dev), 0, PMAC7500_BANDIT_BASE + 0x800000U);
    sysbus_mmio_map(SYS_BUS_DEVICE(bandit_dev), 1, PMAC7500_BANDIT_BASE + 0xC00000U);

    /* Chaos VCI bridge @ 0xF0000000 (hosts onboard Control display) */
    chaos_dev = qdev_new(TYPE_BANDIT_PCI_HOST);
    qdev_prop_set_bit(chaos_dev, "create-bridge-dev", false);
    qdev_prop_set_uint64(chaos_dev, "io-base", 0);
    qdev_prop_set_uint64(chaos_dev, "mmio-lo-base", 0x90000000ULL);
    qdev_prop_set_uint64(chaos_dev, "mmio-lo-size", 0x10000000ULL);
    qdev_prop_set_uint64(chaos_dev, "mmio-hi-base", 0xF1000000ULL);
    qdev_prop_set_uint64(chaos_dev, "mmio-hi-size", 0x01000000ULL);
    sysbus_realize_and_unref(SYS_BUS_DEVICE(chaos_dev), &error_fatal);
    sysbus_mmio_map(SYS_BUS_DEVICE(chaos_dev), 0, PMAC7500_CHAOS_BASE + 0x800000U);
    sysbus_mmio_map(SYS_BUS_DEVICE(chaos_dev), 1, PMAC7500_CHAOS_BASE + 0xC00000U);

    /* GrandCentral MacIO at Bandit dev 0x10 fn 0 */
    gc_pci = pci_new(PCI_DEVFN(0x10, 0), TYPE_GRANDCENTRAL);
    gc_dev = DEVICE(gc_pci);
    gc = GRANDCENTRAL(gc_pci);
    qdev_prop_set_uint64(gc_dev, "frequency", PMAC7500_TB_FREQ);
    qdev_prop_set_bit(gc_dev, "nvram-le", true);
    qdev_prop_set_uint32(gc_dev, "board-id", 0x0000F800U);
    qdev_prop_set_bit(gc_dev, "curio-stub", true);
    qdev_prop_set_bit(gc_dev, "swim3-stub", true);
    qdev_prop_set_bit(gc_dev, "treq-on-tip-abort", true);
    qdev_prop_set_uint32(gc_dev, "t2-boot-cap-us", 200);

    {
        DeviceState *escc = DEVICE(object_resolve_path_component(OBJECT(gc), "escc"));
        if (escc) {
            qdev_prop_set_chr(escc, "chrA", serial_hd(0));
            qdev_prop_set_chr(escc, "chrB", serial_hd(1));
        }
    }

    dinfo = drive_get(IF_MTD, 0, 0);
    if (dinfo) {
        qdev_prop_set_drive(gc_dev, "nvram-drive", blk_by_legacy_dinfo(dinfo));
    }
    if (machine->audiodev) {
        DeviceState *sc = DEVICE(object_resolve_path_component(OBJECT(gc), "screamer"));
        if (sc) {
            qdev_prop_set_string(sc, "audiodev", machine->audiodev);
        }
    }
    pci_realize_and_unref(gc_pci, PCI_HOST_BRIDGE(bandit_dev)->bus, &error_fatal);

    qdev_connect_gpio_out(gc_dev, 0,
                          qdev_get_gpio_in(DEVICE(cpu), PPC6xx_INPUT_INT));
    qdev_connect_gpio_out_named(bandit_dev, "bandit-pci-irq", 0,
                                qdev_get_gpio_in(gc_dev, GC_IRQ_PCI_A));
    qdev_connect_gpio_out_named(bandit_dev, "bandit-pci-irq", 1,
                                qdev_get_gpio_in(gc_dev, GC_IRQ_PCI_B));
    qdev_connect_gpio_out_named(bandit_dev, "bandit-pci-irq", 2,
                                qdev_get_gpio_in(gc_dev, GC_IRQ_PCI_C));
    qdev_connect_gpio_out_named(bandit_dev, "bandit-pci-irq", 3,
                                qdev_get_gpio_in(gc_dev, GC_IRQ_BANDIT1));

    /* Control onboard display at Chaos dev 0x0B fn 0 */
    ctrl_pci = pci_new(PCI_DEVFN(0x0B, 0), TYPE_MAC_CONTROL);
    pci_realize_and_unref(ctrl_pci, PCI_HOST_BRIDGE(chaos_dev)->bus, &error_fatal);
    qdev_connect_gpio_out(DEVICE(ctrl_pci), 0,
                          qdev_get_gpio_in(gc_dev, GC_IRQ_CONTROL));

    /* Connect Control I2C clock generator (0x50) + ADB devices onto Cuda */
    gc->cuda.i2c_cmd = mac_control_i2c_cmd;
    gc->cuda.i2c_opaque = ctrl_pci;
    adb_bus = &gc->cuda.adb_bus;
    qdev_realize_and_unref(qdev_new(TYPE_ADB_KEYBOARD), BUS(adb_bus), &error_fatal);
    qdev_realize_and_unref(qdev_new(TYPE_ADB_MOUSE), BUS(adb_bus), &error_fatal);

    /* Optional CUDA 256-byte PRAM persistence on IF_MTD index 1 */
    dinfo = drive_get(IF_MTD, 0, 1);
    if (dinfo) {
        gc->cuda.pram_blk = blk_by_legacy_dinfo(dinfo);
        if (gc->cuda.pram_blk && blk_getlength(gc->cuda.pram_blk) >= 256) {
            if (blk_attach_dev(gc->cuda.pram_blk, DEVICE(&gc->cuda)) == 0 &&
                blk_set_perm(gc->cuda.pram_blk,
                             BLK_PERM_CONSISTENT_READ | BLK_PERM_WRITE,
                             BLK_PERM_ALL, &error_fatal) == 0) {
                if (blk_pread(gc->cuda.pram_blk, 0, 256, gc->cuda.pram, 0) < 0) {
                    error_report("pmac7500: failed reading CUDA PRAM");
                }
            }
        }
    }

    /* Attach SCSI disks / CD-ROMs onto MESH */
    mesh_dev = DEVICE(object_resolve_path_component(OBJECT(gc), "mesh"));
    if (mesh_dev) {
        SCSIBus *scsi_bus = SCSI_BUS(qdev_get_child_bus(mesh_dev, "mesh-scsi.0"));
        if (scsi_bus) {
            scsi_bus_legacy_handle_cmdline(scsi_bus);
        }
    }
}

static void pmac7500_machine_class_init(ObjectClass *oc, const void *data)
{
    MachineClass *mc = MACHINE_CLASS(oc);

    mc->desc = "Power Macintosh 7500/8500/9500 (TNT)";
    mc->init = pmac7500_init;
    mc->max_cpus = 1;
    mc->default_cpu_type = POWERPC_CPU_TYPE_NAME("604e_v2.4");
    mc->default_ram_size = 64 * MiB;
    mc->default_ram_id = "pmac7500.ram";
    mc->block_default_type = IF_SCSI;
    mc->ignore_boot_device_suffixes = true;

    machine_add_audiodev_property(mc);
}

static const TypeInfo pmac7500_machine_info = {
    .name          = TYPE_PMAC7500_MACHINE,
    .parent        = TYPE_MACHINE,
    .instance_size = sizeof(Pmac7500MachineState),
    .class_init    = pmac7500_machine_class_init,
};

static void pmac7500_register_types(void)
{
    type_register_static(&pmac7500_machine_info);
}

type_init(pmac7500_register_types)
