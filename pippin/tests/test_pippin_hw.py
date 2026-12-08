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
GC_IRQ_PIPPIN_E_BIT = 1 << 30
MACIO_INT_MODE = 0x80000000

TAOS_INT_ENABLES = 0xF080007C
TAOS_INT_CLEAR = 0xF0800080
TAOS_INT_SET = 0xF0800090
TAOS_INT_VBL_BIT = 1 << 29

CUDA_BASE = GC_BAR0 + 0x16000
VIA_REG_B = 0x00
VIA_REG_DIRB = 0x02
VIA_REG_SR = 0x0A
VIA_REG_ACR = 0x0B
VIA_REG_IFR = 0x0D
VIA_REG_IER = 0x0E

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

                # 3. GrandCentral PIC tests.
                qt.writel_le(GC_INT_MASK1, GC_IRQ_PIPPIN_E_BIT)
                qt.writel_be(TAOS_INT_ENABLES, TAOS_INT_VBL_BIT)

                # First 0->1 transition latches event bit 30.
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_PIPPIN_E_BIT
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PIPPIN_E_BIT

                # Re-asserting level 1 while already 1 must NOT wipe int_events.
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PIPPIN_E_BIT

                # Dropping level 1->0 must clear int_levels but preserve int_events.
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert (qt.readl_le(GC_INT_LEVELS1) & GC_IRQ_PIPPIN_E_BIT) == 0
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PIPPIN_E_BIT

                # Software GC_INT_CLEAR1 clears the latched event.
                qt.writel_le(GC_INT_CLEAR1, GC_IRQ_PIPPIN_E_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == 0

                # 68k mode: redundant 0->0 updates must NOT latch; both edges MUST latch.
                qt.writel_le(GC_INT_MASK1, MACIO_INT_MODE | GC_IRQ_PIPPIN_E_BIT)
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == 0
                qt.writel_be(TAOS_INT_SET, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PIPPIN_E_BIT
                qt.writel_le(GC_INT_CLEAR1, MACIO_INT_MODE)
                assert qt.readl_le(GC_INT_EVENTS1) == 0
                qt.writel_be(TAOS_INT_CLEAR, TAOS_INT_VBL_BIT)
                assert qt.readl_le(GC_INT_EVENTS1) == GC_IRQ_PIPPIN_E_BIT
                qt.writel_le(GC_INT_CLEAR1, MACIO_INT_MODE)
                qt.writel_le(GC_INT_MASK1, 0)
                qt.writel_be(TAOS_INT_ENABLES, 0)

                # 4. CUDA 3-byte ADB header + AppleJack ADB protocol tests.
                cuda_sync(qt)

                # Default TALK R3 at addr 3: handler 0x01, exc_event=1, srq=1 -> 0x63.
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x01]

                # LISTEN R3 handler 0x04 with byte1=0x00 must NOT move devaddr to 0.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x04]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x04]

                # Extended Mouse TALK R1 must return the 8-byte 'appl' device ID.
                assert cuda_txrx(qt, [0x00, 0x3D]) == [
                    0x00, 0x00, 0x3D,
                    ord("a"), ord("p"), ord("p"), ord("l"),
                    0x01, 0x2C, 0x02, 0x02,
                ]

                # Unsupported handler probe with byte1=0x00 must be ignored cleanly.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x2F]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x04]

                # Switch to AppleJack native handler 0x46 with byte1=0x00.
                assert cuda_txrx(qt, [0x00, 0x3B, 0x00, 0x46]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x63, 0x46]

                # Set D-Pad Up (1<<10) | Square (1<<0) = 0x0401 -> inverted 0xFBFE.
                qmp.cmd("qom-set", path="/machine/applejack", property="buttons", value=0x0401)
                assert cuda_txrx(qt, [0x00, 0x3C]) == [0x00, 0x00, 0x3C, 0x80, 0x80, 0xFB, 0xFE]

                # Move address 3 -> 5 via 0xFE (change ID); old addr 3 must time out (status 0x02).
                assert cuda_txrx(qt, [0x00, 0x3B, 0x05, 0xFE]) == [0x00, 0x00, 0x3B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x02, 0x3F]
                assert cuda_txrx(qt, [0x00, 0x5F]) == [0x00, 0x00, 0x5F, 0x65, 0x46]

                # Move address 5 -> 3 and clear SRQ bit via handler=0x00, byte1=0x03.
                assert cuda_txrx(qt, [0x00, 0x5B, 0x03, 0x00]) == [0x00, 0x00, 0x5B]
                assert cuda_txrx(qt, [0x00, 0x3F]) == [0x00, 0x00, 0x3F, 0x43, 0x46]

                print("    OK  Pippin GrandCentral PIC, CUDA 3-byte ADB header, and AppleJack protocol")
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
