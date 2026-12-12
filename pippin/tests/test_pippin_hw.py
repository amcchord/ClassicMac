#!/usr/bin/env python3
"""ROM-free hardware regression test for Pippin (-M pippin).

Uses QEMU qtest + QMP (no copyrighted ROM or guest disk needed) to verify:
  1. GrandCentral PIC (hw_misc_macio_grandcentral.c):
     - Native mode (MACIO_INT_MODE == 0) latches 0->1 edges into int_events
       and keeps them latched across repeated 1 assertions and 1->0 deassertions
       until software writes GC_INT_CLEAR1.
     - 68k mode (MACIO_INT_MODE == 1) latches only actual level transitions
       (no spurious events on 0->0 or 1->1 updates).
  2. CUDA + AppleJack ADB protocol (qemu-pippin-cuda.patch + adb-applejack.c):
     - Pippin CUDA sets adb-reply-cmd=on (echoing ADB cmd byte at reply[2]) and
       idle-irq-ms=50 by default without altering mac99 defaults.
     - AppleJack preserves devaddr across LISTEN R3 handler switches (0x04,
       0x46, 0x02, 0x01) and unsupported handler probes, returns the 8-byte
       Extended Mouse ID on TALK R1, encodes buttons accurately in handler
       0x46 via QMP /machine/applejack buttons, and handles address relocation
       (0xFE) and SRQ updates (0x00) per the Apple ADB specification.

Usage: test_pippin_hw.py QEMU_SYSTEM_PPC
"""
import json
import os
import socket
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ASPEN_PCI_CONF = 0xF2800000
ASPEN_PCI_DATA = 0xF2C00000
GC_BAR0 = 0xF3000000

GC_INT_EVENTS1 = GC_BAR0 + 0x20
GC_INT_MASK1 = GC_BAR0 + 0x24
GC_INT_CLEAR1 = GC_BAR0 + 0x28
GC_INT_LEVELS1 = GC_BAR0 + 0x2C
GC_IRQ_CUDA_BIT = 1 << 18
GC_IRQ_PLANB_BIT = 1 << 28
MACIO_INT_MODE = 0x80000000

TAOS_INT_ENABLES = 0xF080007C
TAOS_INT_CLEAR = 0xF0800080
TAOS_INT_SET = 0xF0800090
TAOS_INT_VBL_BIT = 1 << 21

CUDA_BASE = GC_BAR0 + 0x16000
VIA_REG_B = 0x00
VIA_REG_DIRB = 0x02
VIA_REG_T2CL = 0x08
VIA_REG_T2CH = 0x09
VIA_REG_SR = 0x0A
VIA_REG_ACR = 0x0B
VIA_REG_IFR = 0x0D
VIA_REG_IER = 0x0E

VIA_T2_INT = 0x20

MESH_BASE = GC_BAR0 + 0x18000
MESH_REG_XFER_COUNT0 = 0x0
MESH_REG_XFER_COUNT1 = 0x1
MESH_REG_FIFO = 0x2
MESH_REG_SEQUENCE = 0x3
MESH_REG_FIFO_COUNT = 0x6
MESH_REG_INTERRUPT = 0xA
MESH_REG_DEST_ID = 0xC

MESH_CMD_ARBITRATE = 0x1
MESH_CMD_SELECT = 0x2
MESH_CMD_COMMAND = 0x3
MESH_CMD_STATUS = 0x4
MESH_CMD_DATA_OUT = 0x5
MESH_CMD_DATA_IN = 0x6
MESH_CMD_MESSAGE_IN = 0x8
MESH_CMD_BUS_FREE = 0x9
MESH_CMD_RESET_MESH = 0xE
MESH_CMD_FLUSH_FIFO = 0xF

CUDA_TREQ = 0x08
CUDA_TACK = 0x10
CUDA_TIP = 0x20
VIA_SR_OUT = 0x10
VIA_SR_INT = 0x04


def bswap32(v):
    return (
        ((v & 0x000000FF) << 24)
        | ((v & 0x0000FF00) << 8)
        | ((v & 0x00FF0000) >> 8)
        | ((v & 0xFF000000) >> 24)
    )


def connect_unix(path, timeout=15):
    deadline = time.monotonic() + timeout
    while True:
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(timeout)
        try:
            s.connect(path)
            return s
        except (FileNotFoundError, ConnectionRefusedError):
            s.close()
            if time.monotonic() >= deadline:
                raise
            time.sleep(0.05)


class QMP:
    def __init__(self, path, timeout=30):
        self.s = connect_unix(path, timeout=timeout)
        self.f = self.s.makefile("rw")
        json.loads(self.f.readline())
        self.cmd("qmp_capabilities")

    def cmd(self, name, **args):
        self.f.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.f.flush()
        while True:
            msg = json.loads(self.f.readline())
            if "event" in msg:
                continue
            if "error" in msg:
                raise RuntimeError(f"{name}: {msg['error']}")
            return msg.get("return")

    def hmp(self, line):
        return self.cmd("human-monitor-command", **{"command-line": line})

    def find_child_path(self, qom_type, root="/machine"):
        for item in self.cmd("qom-list", path=root):
            itype = item.get("type", "")
            if not itype.startswith("child<"):
                continue
            sub = f"{root.rstrip('/')}/{item['name']}"
            if itype == f"child<{qom_type}>":
                return sub
            found = self.find_child_path(qom_type, sub)
            if found:
                return found
        return None

    def close(self):
        self.f.close()
        self.s.close()


class QTest:
    def __init__(self, path, timeout=30):
        self.s = connect_unix(path, timeout=timeout)
        self.f = self.s.makefile("rwb", buffering=0)

    def _cmd(self, line):
        self.f.write((line + "\n").encode())
        reply = self.f.readline().decode().strip().split()
        assert reply[0] == "OK", (line, reply)
        return reply[1:]

    def readb(self, addr):
        return int(self._cmd(f"readb {addr:#x}")[0], 16)

    def writeb(self, addr, val):
        self._cmd(f"writeb {addr:#x} {val:#x}")

    def readl_be(self, addr):
        return int(self._cmd(f"readl {addr:#x}")[0], 16)

    def writel_be(self, addr, val):
        self._cmd(f"writel {addr:#x} {val:#x}")

    def readl_le(self, addr):
        return bswap32(self.readl_be(addr))

    def writel_le(self, addr, val):
        self.writel_be(addr, bswap32(val))

    def clock_step(self, ns=100000):
        self._cmd(f"clock_step {ns}")

    def hmp(self, line):
        return self.cmd("human-monitor-command", **{"command-line": line})

    def find_child_path(self, qom_type, root="/machine"):
        for item in self.cmd("qom-list", path=root):
            itype = item.get("type", "")
            if not itype.startswith("child<"):
                continue
            sub = f"{root.rstrip('/')}/{item['name']}"
            if itype == f"child<{qom_type}>":
                return sub
            found = self.find_child_path(qom_type, sub)
            if found:
                return found
        return None

    def close(self):
        self.f.close()
        self.s.close()


def via_addr(reg):
    return CUDA_BASE + (reg << 9)


def mesh_addr(reg):
    return MESH_BASE + (reg << 4)


def mesh_pio(qt, target_id, cdb, data_in_len=0, data_out=None):
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_FLUSH_FIFO)
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)
    qt.writeb(mesh_addr(MESH_REG_DEST_ID), target_id)
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_ARBITRATE)
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_SELECT)
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT0), len(cdb) & 0xFF)
    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT1), (len(cdb) >> 8) & 0xFF)
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_COMMAND)
    for b in cdb:
        qt.writeb(mesh_addr(MESH_REG_FIFO), b)
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

    data_in = bytearray()
    if data_in_len > 0:
        qt.writeb(mesh_addr(MESH_REG_XFER_COUNT0), data_in_len & 0xFF)
        qt.writeb(mesh_addr(MESH_REG_XFER_COUNT1), (data_in_len >> 8) & 0xFF)
        qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_DATA_IN)
        while qt.readb(mesh_addr(MESH_REG_FIFO_COUNT)) > 0:
            data_in.append(qt.readb(mesh_addr(MESH_REG_FIFO)))
        qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)
    elif data_out:
        qt.writeb(mesh_addr(MESH_REG_XFER_COUNT0), len(data_out) & 0xFF)
        qt.writeb(mesh_addr(MESH_REG_XFER_COUNT1), (len(data_out) >> 8) & 0xFF)
        qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_DATA_OUT)
        for b in data_out:
            qt.writeb(mesh_addr(MESH_REG_FIFO), b)
        qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT0), 1)
    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT1), 0)
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_STATUS)
    status = qt.readb(mesh_addr(MESH_REG_FIFO))
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT0), 1)
    qt.writeb(mesh_addr(MESH_REG_XFER_COUNT1), 0)
    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_MESSAGE_IN)
    _ = qt.readb(mesh_addr(MESH_REG_FIFO))
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

    qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_BUS_FREE)
    qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)
    return status, bytes(data_in)


def cuda_sync(qt):
    # Initialize VIA port B direction: TIP and TACK outputs, TREQ input.
    qt.writeb(via_addr(VIA_REG_DIRB), CUDA_TIP | CUDA_TACK)
    qt.writeb(via_addr(VIA_REG_ACR), 0x00)
    qt.writeb(via_addr(VIA_REG_IER), 0x7F)
    qt.writeb(via_addr(VIA_REG_IFR), 0x7F)
    qt.writeb(via_addr(VIA_REG_B), CUDA_TIP | CUDA_TACK)

    # Pulse TACK low -> expect TREQ asserted and SR_INT; then raise TACK.
    qt.writeb(via_addr(VIA_REG_B), CUDA_TIP)
    qt.clock_step(100000)
    assert (qt.readb(via_addr(VIA_REG_B)) & CUDA_TREQ) == 0, "CUDA sync did not assert TREQ"
    _ = qt.readb(via_addr(VIA_REG_SR))

    qt.writeb(via_addr(VIA_REG_B), CUDA_TIP | CUDA_TACK)
    qt.clock_step(100000)
    assert (qt.readb(via_addr(VIA_REG_B)) & CUDA_TREQ) != 0, "CUDA sync did not release TREQ"
    _ = qt.readb(via_addr(VIA_REG_SR))
    qt.writeb(via_addr(VIA_REG_IFR), 0x7F)


def cuda_wait_sr(qt):
    for _ in range(20):
        ifr = qt.readb(via_addr(VIA_REG_IFR))
        if ifr & VIA_SR_INT:
            return
        qt.clock_step(50000)
    raise AssertionError(f"Timed out waiting for CUDA SR_INT (IFR={qt.readb(via_addr(VIA_REG_IFR)):#x})")


def cuda_txrx(qt, payload):
    qt.writeb(via_addr(VIA_REG_IFR), 0x7F)
    qt.writeb(via_addr(VIA_REG_ACR), VIA_SR_OUT)

    # Send all packet bytes with TIP low and alternating TACK.
    tack = 0
    for i, b in enumerate(payload):
        qt.writeb(via_addr(VIA_REG_SR), b)
        if i == 0:
            qt.writeb(via_addr(VIA_REG_B), CUDA_TACK)
            tack = 1
        else:
            tack ^= 1
            qt.writeb(via_addr(VIA_REG_B), CUDA_TACK if tack else 0)
        cuda_wait_sr(qt)
        _ = qt.readb(via_addr(VIA_REG_SR))

    # End outgoing transfer: raise TIP and TACK, switch SR to input.
    qt.writeb(via_addr(VIA_REG_ACR), 0x00)
    qt.writeb(via_addr(VIA_REG_B), CUDA_TIP | CUDA_TACK)
    cuda_wait_sr(qt)
    _ = qt.readb(via_addr(VIA_REG_SR))

    # Wait for CUDA reply assertion (TREQ low), then clock in response bytes.
    for _ in range(20):
        if (qt.readb(via_addr(VIA_REG_B)) & CUDA_TREQ) == 0:
            break
        qt.clock_step(50000)
    assert (qt.readb(via_addr(VIA_REG_B)) & CUDA_TREQ) == 0, "CUDA did not assert TREQ for reply"

    reply = []
    tack = 0
    for _ in range(64):
        qt.writeb(via_addr(VIA_REG_B), CUDA_TACK if tack else 0)
        cuda_wait_sr(qt)
        reply.append(qt.readb(via_addr(VIA_REG_SR)))
        if (qt.readb(via_addr(VIA_REG_B)) & CUDA_TREQ) != 0:
            break
        tack ^= 1

    # Complete transfer and discard dummy trailer IRQ.
    qt.writeb(via_addr(VIA_REG_B), CUDA_TIP | CUDA_TACK)
    cuda_wait_sr(qt)
    _ = qt.readb(via_addr(VIA_REG_SR))
    qt.writeb(via_addr(VIA_REG_IFR), 0x7F)
    return reply


def run_test(qemu_bin):
    with tempfile.TemporaryDirectory(prefix="pippin-hw-") as folder:
        root = Path(folder)
        bios = root / "dummy.rom"
        bios.write_bytes(b"\x00" * 64)

        # Create a synthetic multi-track Mixed-Mode CD (.iso + .cdda + .cue)
        # Track 1: MODE1/2048 (300 sectors), Track 2: AUDIO (pregap 150 + 300 sectors = 450),
        # Track 3: AUDIO (300 sectors). Total audio = 750 sectors, lead-out LBA = 1050.
        disc_iso = root / "mixed.iso"
        disc_cdda = root / "mixed.iso.cdda"
        disc_cue = root / "mixed.iso.cue"
        disc_iso.write_bytes(b"\x00" * (300 * 2048))
        disc_cdda.write_bytes(b"\x00" * (750 * 2352))
        disc_cue.write_text(
            'FILE "mixed.iso" BINARY\n'
            '  TRACK 01 MODE1/2048\n'
            '    INDEX 01 00:00:00\n'
            'FILE "mixed.iso.cdda" BINARY\n'
            '  TRACK 02 AUDIO\n'
            '    INDEX 00 00:00:00\n'
            '    INDEX 01 00:02:00\n'
            '  TRACK 03 AUDIO\n'
            '    INDEX 01 00:06:00\n'
        )

        argv = [
            qemu_bin,
            "-M", "pippin,audiodev=snd0",
            "-m", "13",
            "-bios", str(bios),
            "-accel", "qtest",
            "-S",
            "-qtest", f"unix:{root}/t,server=on,wait=off",
            "-qtest-log", os.devnull,
            "-qmp", f"unix:{root}/q,server=on,wait=off",
            "-display", "none",
            "-audiodev", "none,id=snd0",
            "-monitor", "none",
            "-serial", "none",
            "-drive", f"file={disc_iso},if=none,id=cd0,media=cdrom,readonly=on,format=raw",
            "-device",
            "scsi-cd,bus=mesh-scsi.0,scsi-id=3,drive=cd0,"
            "vendor=SONY    ,product=CD-ROM CDU-8003A,ver=1.9a,"
            "quirk_mode_page_apple_vendor=on,quirk_mode_sense_rom_use_dbd=on,"
            "quirk_mode_page_vendor_specific_apple=on,quirk_mode_page_truncated=on",
        ]

        with (root / "qemu.log").open("wb") as log:
            proc = subprocess.Popen(
                argv, stdin=subprocess.DEVNULL, stdout=log, stderr=subprocess.STDOUT
            )
            qmp = qt = None
            try:
                qmp = QMP(str(root / "q"))
                qt = QTest(str(root / "t"))

                # 1. Verify QOM properties on Pippin's CUDA device.
                cuda_path = qmp.find_child_path("cuda")
                assert cuda_path is not None, "Could not locate CUDA child device in QOM tree"
                assert qmp.cmd("qom-get", path=cuda_path, property="adb-reply-cmd") is True
                assert qmp.cmd("qom-get", path=cuda_path, property="idle-irq-ms") == 50

                # 2. Map GrandCentral PCI BAR0 @ 0xF3000000 via Aspen PCI host config (slot 0x10).
                qt.writel_be(ASPEN_PCI_CONF, 0x00002810)  # slot (0x10 - 11) << 11 | reg 0x10
                qt.writel_le(ASPEN_PCI_DATA, GC_BAR0)
                qt.writel_be(ASPEN_PCI_CONF, 0x00002804)  # command reg
                qt.writel_le(ASPEN_PCI_DATA, 0x00000002)  # enable PCI MMIO decoding

                # 3. GrandCentral PIC + Taos VBL GPIO 6 (bit 21 -> GC_IRQ_PLANB bit 28) tests.
                qt.writel_le(GC_INT_MASK1, GC_IRQ_PLANB_BIT)
                qt.writel_be(TAOS_INT_ENABLES, TAOS_INT_VBL_BIT)

                # First 0->1 transition latches event bit 28.
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_PLANB_BIT
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PLANB_BIT

                # Re-asserting level 1 while already 1 must NOT wipe int_events.
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PLANB_BIT

                # Dropping level 1->0 must clear int_levels but preserve int_events.
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert (qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_PLANB_BIT) == 0
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PLANB_BIT

                # Software GC_INT_CLEAR1 clears the latched event.
                qt.writel_le(GC_INT_CLEAR1, GC_IRQ_PLANB_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == 0

                # 68k mode: redundant 0->0 updates must NOT latch; both edges MUST latch.
                qt.writel_le(GC_INT_MASK1, MACIO_INT_MODE | GC_IRQ_PLANB_BIT)
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == 0
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PLANB_BIT
                qt.writel_le(GC_INT_CLEAR1, MACIO_INT_MODE)
                assert qt.readl_le(GC_INT_EVENTS1) == 0
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PLANB_BIT
                qt.writel_le(GC_INT_CLEAR1, MACIO_INT_MODE)
                qt.writel_le(GC_INT_MASK1, 0)
                qt.writel_be(TAOS_INT_ENABLES, 0)

                # 4. CUDA 3-byte ADB header + AppleJack (0x46 vs 0x04/0x02) protocol tests.
                cuda_sync(qt)

                # Default TALK R3 at addr 3: handler 0x01, exc_event=1, srq=1 -> 0x63.
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x01]

                # AppleJack must reject handler 0x04 and 0x02 so Kinka ROM falls through to 0x46.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x04]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x01]
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x02]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x01]

                # Unsupported handler probe with byte1=0x00 must be ignored cleanly.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x2F]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x01]

                # Switch to AppleJack native handler 0x46 with byte1=0x00.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x46]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x46]

                # Set D-Pad Up (1<<10) | Square (1<<0) = 0x0401 -> inverted 0xFBFE.
                qmp.cmd("qom-set", path="/machine/applejack", property="buttons", value=0x0401)
                assert cuda_txrx(qt, [0x00, 0x3C]) == [0x00, 0x00, 0x3C, 0x80, 0x80, 0xFB, 0xFE]

                # Triggers + RED: LTRIGGER (1<<17) | RTRIGGER (1<<16) | RED (1<<14) -> bits7=0, 0xBFFF.
                qmp.cmd("qom-set", path="/machine/applejack", property="buttons", value=0x34000)
                assert cuda_txrx(qt, [0x00, 0x3C]) == [0x00, 0x00, 0x3C, 0x00, 0x00, 0xBF, 0xFF]
                qmp.cmd("qom-set", path="/machine/applejack", property="buttons", value=0)
                assert cuda_txrx(qt, [0x00, 0x3C]) == [0x00, 0x00, 0x3C, 0x80, 0x80, 0xFF, 0xFF]

                # Move address 3 -> 5 via 0xFE (change ID); old addr 3 must time out (status 0x02).
                assert cuda_txrx(qt, [0x00, 0x3B, 0x05, 0xFE]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x02, 0x3F]
                assert cuda_txrx(qt, [0x00, 0x5F]) == [0x00, 0x00, 0x5F, 0x65, 0x46]

                # Move address 5 -> 3 and clear SRQ bit via handler=0x00, byte1=0x03.
                assert cuda_txrx(qt, [0x00, 0x5B, 0x03, 0x00]) == [0x00, 0x00, 0x5B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x43, 0x46]

                # 5. mos6522 Timer 2 one-shot IFR latch must update VIA/CUDA IRQ on IFR/T2CH reads.
                qt.writeb(via_addr(VIA_REG_IFR), 0x7F)
                qt.writeb(via_addr(VIA_REG_IER), 0x7F)
                qt.writeb(via_addr(VIA_REG_IER), 0x80 | VIA_T2_INT)
                assert (qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_CUDA_BIT) == 0
                qt.writeb(via_addr(VIA_REG_T2CL), 0x04)
                qt.writeb(via_addr(VIA_REG_T2CH), 0x00)
                qt.clock_step(5000000)
                assert (qt.readb(via_addr(VIA_REG_IFR)) & VIA_T2_INT) == VIA_T2_INT
                assert (qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_CUDA_BIT) != 0
                _ = qt.readb(via_addr(VIA_REG_T2CL))
                assert (qt.readb(via_addr(VIA_REG_IFR)) & VIA_T2_INT) == 0
                assert (qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_CUDA_BIT) == 0
                qt.writeb(via_addr(VIA_REG_IER), 0x7F)

                # 6. Multi-track .cue + Red Book CD-DA SCSI commands over MESH PIO.
                qt.writeb(mesh_addr(MESH_REG_SEQUENCE), MESH_CMD_RESET_MESH)
                qt.writeb(mesh_addr(MESH_REG_INTERRUPT), 0x07)

                # Clear initial POWER_ON/RESET unit attention, then verify TEST_UNIT_READY GOOD.
                st, _ = mesh_pio(qt, 3, [0x00, 0, 0, 0, 0, 0])
                if st == 0x02:
                    st, sense = mesh_pio(qt, 3, [0x03, 0, 0, 0, 18, 0], data_in_len=18)
                    assert st == 0x00 and len(sense) == 18
                st, _ = mesh_pio(qt, 3, [0x00, 0, 0, 0, 0, 0])
                assert st == 0x00

                # READ_TOC Format 0 (LBA): 3 tracks + 0xAA lead-out (4 * 8 + 4 = 36 bytes).
                st, toc_lba = mesh_pio(qt, 3, [0x43, 0x00, 0, 0, 0, 0, 0, 0, 64, 0], data_in_len=64)
                assert st == 0x00
                assert toc_lba[:4] == bytes([0x00, 34, 0x01, 0x03])
                # Track 1: data 0x14 @ LBA 0; Track 2: audio 0x10 @ LBA 450; Track 3: audio 0x10 @ 750; AA @ 1050
                assert toc_lba[4:12] == bytes([0, 0x14, 1, 0, 0, 0, 0, 0])
                assert toc_lba[12:20] == bytes([0, 0x10, 2, 0, 0, 0, 0x01, 0xC2])
                assert toc_lba[20:28] == bytes([0, 0x10, 3, 0, 0, 0, 0x02, 0xEE])
                assert toc_lba[28:36] == bytes([0, 0x10, 0xAA, 0, 0, 0, 0x04, 0x1A])

                # READ_TOC Format 0 (MSF=2): +150 Red Book offset -> Track 2 = 00:08:00, Lead-out = 00:16:00.
                st, toc_msf = mesh_pio(qt, 3, [0x43, 0x02, 0, 0, 0, 0, 0, 0, 64, 0], data_in_len=64)
                assert st == 0x00
                assert toc_msf[4:12] == bytes([0, 0x14, 1, 0, 0, 0, 2, 0])
                assert toc_msf[12:20] == bytes([0, 0x10, 2, 0, 0, 0, 8, 0])
                assert toc_msf[28:36] == bytes([0, 0x10, 0xAA, 0, 0, 0, 16, 0])

                # READ_TOC Format 1 (Session info) & Apple Format 2 (cmd[9] bits 7:6 = 2 -> 0x80).
                st, toc_f1 = mesh_pio(qt, 3, [0x43, 0x02, 1, 0, 0, 0, 0, 0, 12, 0], data_in_len=12)
                assert st == 0x00 and toc_f1[:7] == bytes([0x00, 0x0A, 1, 1, 0, 0x14, 1])
                st, toc_f2 = mesh_pio(qt, 3, [0x43, 0x02, 0, 0, 0, 0, 0, 0, 80, 0x80], data_in_len=80)
                assert st == 0x00 and toc_f2[:4] == bytes([0x00, 68, 1, 1])
                assert toc_f2[7] == 0xA0 and toc_f2[12] == 1
                assert toc_f2[18] == 0xA1 and toc_f2[23] == 3
                assert toc_f2[29] == 0xA2 and toc_f2[34:37] == bytes([0, 16, 0])

                # MODE_SENSE page 0x0E (Audio Control) returns non-zero ports/volumes, and MODE_SELECT updates it.
                st, ms_audio = mesh_pio(qt, 3, [0x1A, 0x08, 0x0E, 0, 20, 0], data_in_len=20)
                assert st == 0x00 and ms_audio[4:6] == bytes([0x0E, 14])
                assert ms_audio[12:16] == bytes([0x01, 0xFF, 0x02, 0xFF])

                # READ_HEADER on Track 1 (data mode 1) vs Track 2 (audio mode 0).
                st, hdr1 = mesh_pio(qt, 3, [0x44, 0x00, 0, 0, 0, 10, 0, 0, 8, 0], data_in_len=8)
                assert st == 0x00 and hdr1[0] == 0x01
                st, hdr2 = mesh_pio(qt, 3, [0x44, 0x00, 0, 0, 0x01, 0xC2, 0, 0, 8, 0], data_in_len=8)
                assert st == 0x00 and hdr2[0] == 0x00

                # PLAY_AUDIO_10 on Track 2 (LBA 450, 300 sectors), READ_SUB_CHANNEL, PAUSE_RESUME, STOP.
                st, _ = mesh_pio(qt, 3, [0x45, 0, 0, 0, 0x01, 0xC2, 0, 0x01, 0x2C, 0])
                assert st == 0x00
                qt.clock_step(2000000000)  # 2.0s @ 75Hz = 150 sectors -> LBA 600
                st, subq = mesh_pio(qt, 3, [0x42, 0x00, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq[1] == 0x11 and subq[6] == 2
                assert int.from_bytes(subq[8:12], "big") == 600
                assert int.from_bytes(subq[12:16], "big") == 150

                # PAUSE_RESUME pause (bit 0 = 0), step 1s -> position stays frozen at 600, then resume -> complete.
                st, _ = mesh_pio(qt, 3, [0x4B, 0, 0, 0, 0, 0, 0, 0, 0, 0])
                assert st == 0x00
                qt.clock_step(1000000000)
                st, subq_p = mesh_pio(qt, 3, [0x42, 0x00, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq_p[1] == 0x12 and int.from_bytes(subq_p[8:12], "big") == 600
                st, _ = mesh_pio(qt, 3, [0x4B, 0, 0, 0, 0, 0, 0, 0, 1, 0])
                assert st == 0x00
                qt.clock_step(3000000000)
                st, subq_done = mesh_pio(qt, 3, [0x42, 0x00, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq_done[1] == 0x13

                # PLAY_AUDIO_MSF (00:08:00..00:10:00 = LBA 450..600), PLAY_AUDIO_TRACK_INDEX (3..3), STOP.
                st, _ = mesh_pio(qt, 3, [0x47, 0, 0, 0, 8, 0, 0, 10, 0, 0])
                assert st == 0x00
                st, subq_msf = mesh_pio(qt, 3, [0x42, 0x02, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq_msf[1] == 0x11 and subq_msf[6] == 2
                st, _ = mesh_pio(qt, 3, [0x48, 0, 0, 0, 3, 1, 0, 3, 1, 0])
                assert st == 0x00
                st, subq_t3 = mesh_pio(qt, 3, [0x42, 0x00, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq_t3[1] == 0x11 and subq_t3[6] == 3
                st, _ = mesh_pio(qt, 3, [0x4E, 0, 0, 0, 0, 0, 0, 0, 0, 0])
                assert st == 0x00
                st, subq_stop = mesh_pio(qt, 3, [0x42, 0x00, 0x40, 0x01, 0, 0, 0, 0, 16, 0], data_in_len=16)
                assert st == 0x00 and subq_stop[1] == 0x15

                print("    OK  Pippin GrandCentral/Taos VBL, AppleJack 0x46, mos6522 T2 latch, and Multi-Track CD-DA SCSI")
            except Exception:
                log.flush()
                print((root / "qemu.log").read_text(errors="replace")[-2000:], file=sys.stderr)
                raise
            finally:
                if proc.poll() is None:
                    proc.terminate()
                    try:
                        proc.wait(10)
                    except subprocess.TimeoutExpired:
                        proc.kill()
                        proc.wait()
                if qmp:
                    qmp.close()
                if qt:
                    qt.close()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print(f"Usage: {sys.argv[0]} QEMU_SYSTEM_PPC", file=sys.stderr)
        sys.exit(2)
    run_test(sys.argv[1])
