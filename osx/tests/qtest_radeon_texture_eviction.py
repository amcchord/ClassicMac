#!/usr/bin/env python3
"""Regression test for ATI Radeon R100 texture cache eviction (Issue #55) on QEMU 10 OS X.

Drives the emulated ati-vga (model=r100) 3D engine over QMP + loopback TCP qtest
without requiring a guest OS or private ROM:
  1. Verifies initial textured draw and clean-VRAM fast-path hit (`tex_clean_hits`).
  2. Cycles >1,024 distinct textures asynchronously, verifies bounded `tex_live <= 1024`
     and non-zero `tex_evictions`, then re-draws T0 (clean VRAM) and verifies exact
     non-black pixels.
  3. Re-evicts T0, simulates `vid_restart` (rewriting identical bytes to T0 VRAM),
     and verifies T0 re-uploads and renders non-black.
  4. Cycles >4,096 distinct textures (4,500), verifies `tex_live == 1024`, and checks
     evicted earlier textures still render accurately.
  5. Exercises simultaneous dual-texture draws (units 0 + 1) after eviction.
  6. Exercises same-4KiB-page sibling invalidation and in-place VRAM updates.
  7. Exercises NPOT pitch disambiguation and `SURFACE_CNTL` invalidation.
  8. Exercises `system_reset` (`ati_vga_reset` -> `ati_3d_tex_reset`), confirming
     `tex_live == 0` after reset and clean re-upload afterward.

Usage:
  qtest_radeon_texture_eviction.py [--gl-optional] [--texture-sampling] --qemu PATH --bios DIR
"""
import argparse
import json
import os
from pathlib import Path
import re
import socket
import struct
import subprocess
import sys


class QMP:
    def __init__(self, argv, env=None):
        self.proc = subprocess.Popen(
            argv,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            env=env,
        )
        greeting = self._read()
        if "QMP" not in greeting:
            raise RuntimeError(f"no QMP greeting: {greeting}")
        self.cmd("qmp_capabilities")

    def _read(self):
        while True:
            line = self.proc.stdout.readline()
            if not line:
                err = self.proc.stderr.read()
                raise RuntimeError(f"QEMU exited: {err.strip()}")
            msg = json.loads(line)
            if "event" not in msg:
                return msg

    def cmd(self, name, **args):
        self.proc.stdin.write(json.dumps({"execute": name, "arguments": args}) + "\n")
        self.proc.stdin.flush()
        reply = self._read()
        if "error" in reply:
            raise RuntimeError(f"{name}: {reply['error']}")
        return reply.get("return")

    def close(self):
        try:
            self.cmd("quit")
        except Exception:
            pass
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.wait()
        return self.proc.stderr.read()


class RadeonCard:
    BAR0 = 0x84000000
    BAR2 = 0x88000000

    # VRAM layout (MC == VRAM offset):
    #   0x000000..0x003fff: 64x64x32 scanout area (non-overlapping with textures)
    #   0x010000..0x013fff: 64x64x32 3D color render target
    #   0x020000..0x03ffff: PM4 indirect buffer area
    #   0x100000..        : 1x1 ARGB8888 textures at 64-byte stride
    SCANOUT_MC = 0x000000
    FB_MC = 0x010000
    IB_MC = 0x020000
    TEX_BASE = 0x100000

    TRI_1TEX = [(0.0, 0.0, 0.5, 0.5), (64.0, 0.0, 0.5, 0.5), (0.0, 64.0, 0.5, 0.5)]
    TRI_2TEX = [
        (0.0, 0.0, 0.5, 0.5, 0.5, 0.5),
        (64.0, 0.0, 0.5, 0.5, 0.5, 0.5),
        (0.0, 64.0, 0.5, 0.5, 0.5, 0.5),
    ]

    def __init__(self, qemu, bios, texture_sampling=False):
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(1)
        self.listener.settimeout(20)
        port = self.listener.getsockname()[1]
        env = {k: v for k, v in os.environ.items() if k != "RETROBOOT_ATI_3D"}
        dev = "ati-vga,id=ati0,model=r100,vgamem_mb=32,romfile=,addr=0x11"
        if texture_sampling:
            dev += ",x-texture-sampling=on"
        self.qmp = QMP(
            [
                str(qemu),
                "-M", "mac99,via=pmu,audiodev=snd0",
                "-audiodev", "none,id=snd0",
                "-cpu", "7400",
                "-m", "256",
                "-L", str(bios),
                "-display", "none",
                "-monitor", "none",
                "-serial", "none",
                "-nic", "none",
                "-S",
                "-qmp", "stdio",
                "-vga", "none",
                "-nodefaults",
                "-device", dev,
                "-qtest", f"tcp:127.0.0.1:{port}",
                "-qtest-log", os.devnull,
            ],
            env=env,
        )
        self.sock, _ = self.listener.accept()
        self.sock.settimeout(30)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.stream = self.sock.makefile("rwb", buffering=0)

    def write(self, addr, data):
        self.stream.write(f"write {addr:#x} {len(data)} 0x{data.hex()}\n".encode())
        ans = self.stream.readline().strip()
        assert ans == b"OK", ans

    def read(self, addr, n):
        self.stream.write(f"read {addr:#x} {n}\n".encode())
        ans = self.stream.readline().strip().decode()
        assert ans.startswith("OK 0x"), ans
        return bytes.fromhex(ans[5:])

    def word(self, addr, val):
        self.write(addr, struct.pack("<I", val))

    def rword(self, addr):
        self.stream.write(f"readl {addr:#x}\n".encode())
        ans = self.stream.readline().strip().decode()
        assert ans.startswith("OK "), ans
        return int(ans[3:], 16)

    def config(self, reg, val):
        self.word(0xF2800000, 0x80000000 | (0x11 << 11) | reg)
        self.word(0xF2C00000, val)

    def reg(self, r, v):
        self.word(self.BAR2 + r, v)

    def rreg(self, r):
        return self.rword(self.BAR2 + r)

    def stats_raw(self):
        return self.qmp.cmd(
            "qom-get", path="/machine/peripheral/ati0", property="x-accel-stats"
        )

    def stats(self):
        raw = self.stats_raw()
        out = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)", raw)}
        out["gl"] = "on" if " gl=on" in raw else "off"
        return out

    def init_card(self):
        self.config(0x10, self.BAR0)
        self.config(0x18, self.BAR2)
        self.config(0x04, 7)

        # Configure MC_FB_LOCATION = 0..32 MiB and a non-overlapping 64x64x32
        # extended CRTC mode at offset 0 so tex_vram_dirty() tracks VRAM pages.
        self.reg(0x0148, 0x01FF0000)  # MC_FB_LOCATION
        self.reg(0x0B00, 0)           # SURFACE_CNTL
        self.reg(0x0200, (7 << 16) | 39)      # CRTC_H_TOTAL_DISP (64 px)
        self.reg(0x0208, (63 << 16) | 108)    # CRTC_V_TOTAL_DISP (64 px)
        self.reg(0x0224, self.SCANOUT_MC)     # CRTC_OFFSET
        self.reg(0x0228, 0)                   # CRTC_OFFSET_CNTL
        self.reg(0x022C, 8)                   # CRTC_PITCH (8 * 8 = 64 px)
        self.reg(0x0050, 0x03000000 | (6 << 8))  # CRTC_GEN_CNTL: EXT_MODE 32bpp

        # Configure R100 3D pipeline for 64x64 ARGB8888 render target.
        self.reg(0x1C3C, 6 << 10)             # RB3D_CNTL: ARGB8888
        self.reg(0x1C40, self.FB_MC)          # RB3D_COLOROFFSET
        self.reg(0x1C48, 64)                  # RB3D_COLORPITCH (64 px, swap=0)
        self.reg(0x26C0, 0)                   # RE_TOP_LEFT
        self.reg(0x1C44, (63 << 16) | 63)     # RE_WIDTH_HEIGHT
        self.reg(0x1C4C, (3 << 1) | (3 << 3) | (2 << 8))  # SE_CNTL: no cull, gouraud
        self.reg(0x2140, 1 << 8)              # SE_CNTL_STATUS: TCL bypass, LE
        self.reg(0x1C50, 1)                   # SE_COORD_FMT: XY pre-projected
        self.set_single_tex_mode()

    def set_single_tex_mode(self):
        self.reg(0x1C38, (1 << 4) | (1 << 12))  # PP_CNTL: tex0 + stage0
        self.reg(0x1C54, 0)                     # PP_TXFILTER_0: NEAREST
        self.reg(0x1C58, 6)                     # PP_TXFORMAT_0: ARGB8888 1x1
        self.reg(0x1C60, 10 << 10)              # PP_TXCBLEND_0: C = T[0].rgb
        self.reg(0x1C64, 5 << 8)                # PP_TXABLEND_0: C = T[0].a

    def set_dual_tex_mode(self):
        self.reg(0x1C38, (3 << 4) | (3 << 12))  # PP_CNTL: tex0+tex1, stage0+stage1
        self.reg(0x1C54, 0)                     # PP_TXFILTER_0
        self.reg(0x1C58, 6)                     # PP_TXFORMAT_0: ARGB8888 1x1
        self.reg(0x1C60, 10 << 10)              # PP_TXCBLEND_0: cur = T[0].rgb
        self.reg(0x1C64, 5 << 8)                # PP_TXABLEND_0: cur.a = T[0].a
        self.reg(0x1C54 + 0x18, 0)              # PP_TXFILTER_1
        self.reg(0x1C58 + 0x18, 6)              # PP_TXFORMAT_1: ARGB8888 1x1
        # Stage 1: (1.0 * cur) + T[1].rgb (argA=0 with comp bit0=1, argB=2 cur, argC=12 T[1])
        self.reg(0x1C60 + 0x18, (2 << 5) | (12 << 10) | (1 << 15))
        self.reg(0x1C64 + 0x18, 5 << 8)

    def tex_mc(self, idx):
        return self.TEX_BASE + idx * 64

    def set_tex_argb(self, idx, argb):
        self.write(self.BAR0 + self.tex_mc(idx), struct.pack("<I", argb) + bytes(28))

    def exec_ib(self, dwords):
        data = struct.pack(f"<{len(dwords)}I", *dwords)
        self.write(self.BAR0 + self.IB_MC, data)
        self.reg(0x0738, self.IB_MC)
        self.reg(0x073C, len(dwords))

    @staticmethod
    def _f2u(val):
        return struct.unpack("<I", struct.pack("<f", val))[0]

    @classmethod
    def pkt0(cls, reg, vals):
        return [((len(vals) - 1) << 16) | (reg >> 2)] + list(vals)

    @classmethod
    def pkt3_draw_immd(cls, vfmt, prim, verts):
        payload = [vfmt, (len(verts) << 16) | prim]
        for v in verts:
            payload.extend(cls._f2u(x) for x in v)
        hdr = (3 << 30) | ((len(payload) - 1) << 16) | (0x29 << 8)
        return [hdr] + payload

    def sync_and_sample(self):
        self.rreg(0x0E40)  # RBBM_STATUS -> ati_3d_sync
        raw = self.read(self.BAR0 + self.FB_MC + (8 * 64 + 8) * 4, 4)
        return struct.unpack("<I", raw)[0]

    def draw_one(self, idx, sync=True):
        dws = self.pkt0(0x1C5C, [self.tex_mc(idx)]) + self.pkt3_draw_immd(
            1 << 7, 4, self.TRI_1TEX
        )
        self.exec_ib(dws)
        return self.sync_and_sample() if sync else None

    def draw_dual(self, idx0, idx1):
        dws = (
            self.pkt0(0x1C5C, [self.tex_mc(idx0)])
            + self.pkt0(0x1C5C + 0x18, [self.tex_mc(idx1)])
            + self.pkt3_draw_immd((1 << 7) | (1 << 8), 4, self.TRI_2TEX)
        )
        self.exec_ib(dws)
        return self.sync_and_sample()

    def populate_and_cycle(self, start, count):
        blob = bytearray()
        for i in range(start, start + count):
            col = tex_color(i)
            blob += struct.pack("<I", col) + bytes(60)
        # Write textures in 64 KiB chunks to keep qtest line lengths bounded.
        base = self.BAR0 + self.tex_mc(start)
        chunk = 65536
        for off in range(0, len(blob), chunk):
            self.write(base + off, bytes(blob[off : off + chunk]))

        # Submit batches of 100 draws without intermediate syncs (async FIFO).
        for batch in range(start, start + count, 100):
            dws = []
            for i in range(batch, min(batch + 100, start + count)):
                dws += self.pkt0(0x1C5C, [self.tex_mc(i)])
                dws += self.pkt3_draw_immd(1 << 7, 4, self.TRI_1TEX)
            self.exec_ib(dws)

    def close(self):
        log = self.qmp.close()
        self.stream.close()
        self.sock.close()
        self.listener.close()
        return log


def tex_color(idx):
    r = ((idx * 37 + 17) & 0xFF) | 0x20
    g = ((idx * 73 + 53) & 0xFF) | 0x20
    b = ((idx * 19 + 97) & 0xFF) | 0x20
    return 0xFF000000 | (r << 16) | (g << 8) | b


def run(qemu, bios, gl_optional, texture_sampling=False):
    card = RadeonCard(qemu, bios, texture_sampling=texture_sampling)
    try:
        st0 = card.stats()
        if st0["gl"] != "on":
            if gl_optional:
                print("SKIP  host GL unavailable on this builder (--gl-optional)")
                return 0
            raise AssertionError(f"expected gl=on, got: {card.stats_raw()}")

        card.init_card()

        # 1. Initial draw + clean-VRAM fast-path hit.
        t0_col = 0xFF22CC55
        card.set_tex_argb(0, t0_col)
        px = card.draw_one(0)
        assert px == t0_col, f"initial T0 draw mismatch: 0x{px:08x} != 0x{t0_col:08x}"
        st_a = card.stats()
        px = card.draw_one(0)
        assert px == t0_col, f"clean-hit T0 draw mismatch: 0x{px:08x}"
        st_b = card.stats()
        assert st_b["tex_clean_hits"] > st_a["tex_clean_hits"], (
            f"expected clean VRAM hit: {st_a} -> {st_b}"
        )
        assert st_b["tex_uploads"] == st_a["tex_uploads"], (
            f"unexpected re-upload on clean hit: {st_a} -> {st_b}"
        )
        print("PASS  initial draw and clean-VRAM fast-path hit")

        # 2. Cycle >1,024 distinct textures asynchronously, verify eviction + re-upload.
        card.populate_and_cycle(1, 1200)
        st_mid = card.stats()
        assert st_mid["tex_live"] == 1024, f"expected tex_live==1024, got {st_mid}"
        assert st_mid["tex_evictions"] >= 177, f"expected >=177 evictions, got {st_mid}"
        px = card.draw_one(0)
        assert px == t0_col, (
            f"T0 turned black/wrong after 1,200 textures: 0x{px:08x} != 0x{t0_col:08x}"
        )
        st_after_1200 = card.stats()
        assert st_after_1200["tex_live"] == 1024
        assert st_after_1200["tex_uploads"] == st_mid["tex_uploads"] + 1
        print(
            f"PASS  >1,024 textures (1,200 cycled): T0=0x{px:08x}, "
            f"tex_live={st_after_1200['tex_live']}, evictions={st_after_1200['tex_evictions']}"
        )

        # 3. vid_restart simulation: evict T0 again, rewrite identical bytes, redraw T0.
        card.populate_and_cycle(1201, 1100)
        card.set_tex_argb(0, t0_col)
        px = card.draw_one(0)
        assert px == t0_col, (
            f"T0 failed after vid_restart identical-bytes rewrite: 0x{px:08x}"
        )
        print(f"PASS  vid_restart identical-bytes rewrite after eviction: T0=0x{px:08x}")

        # 4. >4,096 distinct textures (4,500 total cycled), verify bounded slots & recovery.
        card.populate_and_cycle(1, 4500)
        st_4500 = card.stats()
        assert st_4500["tex_live"] == 1024, f"tex_live exceeded cap: {st_4500}"
        px_t0 = card.draw_one(0)
        assert px_t0 == t0_col, f"T0 wrong after 4,500 textures: 0x{px_t0:08x}"
        px_t500 = card.draw_one(500)
        assert px_t500 == tex_color(500), (
            f"T500 wrong after 4,500 textures: 0x{px_t500:08x} != 0x{tex_color(500):08x}"
        )
        print(
            f"PASS  >4,096 textures (4,500 cycled): T0=0x{px_t0:08x}, "
            f"T500=0x{px_t500:08x}, tex_live={st_4500['tex_live']}"
        )

        # 5. Dual-texture draw (units 0 + 1) after eviction.
        red = 0xFFFF0000
        green = 0xFF00FF00
        card.set_tex_argb(0, red)
        card.set_tex_argb(1, green)
        card.populate_and_cycle(2, 1100)
        card.set_dual_tex_mode()
        px_dual = card.draw_dual(0, 1)
        assert px_dual == 0xFFFFFF00, (
            f"dual-texture draw mismatch after eviction: 0x{px_dual:08x} != 0xffffff00"
        )
        card.set_single_tex_mode()
        print(f"PASS  dual-texture unit 0+1 draw after eviction: 0x{px_dual:08x}")

        # 6. Same-4KiB-page sibling dirty-bit invalidation + in-place VRAM modification.
        # Indices 0 (0x100000) and 1 (0x100040) share the exact same 4 KiB page.
        card.set_tex_argb(0, 0xFFFF0000)
        card.set_tex_argb(1, 0xFF0000FF)
        assert card.draw_one(0) == 0xFFFF0000
        assert card.draw_one(1) == 0xFF0000FF
        # Overwrite T0 on the shared page, draw T1 first (clears page dirty bit),
        # then draw T0 and verify T0 re-reads VRAM and uploads the new color.
        card.set_tex_argb(0, 0xFFFF00FF)
        assert card.draw_one(1) == 0xFF0000FF
        px_mod = card.draw_one(0)
        assert px_mod == 0xFFFF00FF, (
            f"in-place same-page update missed: 0x{px_mod:08x} != 0xffff00ff"
        )
        print(f"PASS  same-page sibling invalidation & in-place update: 0x{px_mod:08x}")

        # 7. NPOT pitch disambiguation (same mc/w/h/fmt, different PP_TEX_PITCH_0)
        #    and SURFACE_CNTL invalidation (`ati_3d_texture_vram_invalidate(s, 0, 0)`).
        npot_mc = 0x080000
        # Row 0 (offset 0) = black, row 1 at pitch=32 (offset 32) = CYAN,
        # row 1 at pitch=64 (offset 64) = ORANGE.
        npot_buf = bytearray(128)
        struct.pack_into("<II", npot_buf, 0, 0xFF000000, 0xFF000000)
        struct.pack_into("<II", npot_buf, 32, 0xFF00FFFF, 0xFF00FFFF)
        struct.pack_into("<II", npot_buf, 64, 0xFFFF8800, 0xFFFF8800)
        card.write(card.BAR0 + npot_mc, bytes(npot_buf))
        card.reg(0x1C58, 6 | (1 << 7))        # ARGB8888 + NON_POWER2
        card.reg(0x1D04, (1 << 16) | 1)       # PP_TEX_SIZE_0: 2x2
        card.reg(0x1D08, 0)                   # PP_TEX_PITCH_0: 0 + 32 = 32 bytes
        # Sample row 1 (NPOT texture coords are pixel-space in decode -> t=1.5 -> row 1).
        tri_row1 = [(0.0, 0.0, 0.5, 1.5), (64.0, 0.0, 0.5, 1.5), (0.0, 64.0, 0.5, 1.5)]
        card.exec_ib(card.pkt0(0x1C5C, [npot_mc]) + card.pkt3_draw_immd(1 << 7, 4, tri_row1))
        px_p32 = card.sync_and_sample()
        assert px_p32 == 0xFF00FFFF, f"NPOT pitch=32 mismatch: 0x{px_p32:08x}"
        card.reg(0x1D08, 32)                  # PP_TEX_PITCH_0: 32 + 32 = 64 bytes
        card.exec_ib(card.pkt0(0x1C5C, [npot_mc]) + card.pkt3_draw_immd(1 << 7, 4, tri_row1))
        px_p64 = card.sync_and_sample()
        assert px_p64 == 0xFFFF8800, f"NPOT pitch=64 mismatch: 0x{px_p64:08x}"
        card.set_single_tex_mode()
        # Toggle SURFACE_CNTL to trigger ati_3d_texture_vram_invalidate(s, 0, 0),
        # then restore 0 and verify unchanged T0 still renders without re-uploading.
        card.set_tex_argb(0, t0_col)
        assert card.draw_one(0) == t0_col
        st_pre_inv = card.stats()
        card.reg(0x0B00, 1)
        card.reg(0x0B00, 0)
        assert card.draw_one(0) == t0_col
        st_post_inv = card.stats()
        assert st_post_inv["tex_uploads"] == st_pre_inv["tex_uploads"], (
            f"unexpected re-upload for unchanged texture after invalidate: {st_pre_inv} -> {st_post_inv}"
        )
        print(
            f"PASS  NPOT pitch disambiguation (0x{px_p32:08x} vs 0x{px_p64:08x}) "
            "and SURFACE_CNTL invalidation"
        )

        # 8. VM system_reset resets device + GL texture table cleanly (`tex_live == 0`).
        card.qmp.cmd("system_reset")
        st_rst = card.stats()
        assert st_rst["tex_live"] == 0, f"expected tex_live==0 after reset, got {st_rst}"
        card.init_card()
        card.set_tex_argb(0, t0_col)
        px_post = card.draw_one(0)
        assert px_post == t0_col, f"post-reset draw mismatch: 0x{px_post:08x}"
        st_post = card.stats()
        assert st_post["tex_live"] == 1, f"expected tex_live==1 post-reset, got {st_post}"
        print(
            f"PASS  system_reset clears GL texture slots (tex_live=0 -> 1) and redraws 0x{px_post:08x}"
        )
        print(f"RESULT ok: {card.stats_raw()}")
        return 0
    finally:
        card.close()


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--qemu", type=Path, required=True)
    ap.add_argument("--bios", type=Path, required=True)
    ap.add_argument("--gl-optional", action="store_true")
    ap.add_argument("--texture-sampling", action="store_true")
    args = ap.parse_args()
    return run(
        args.qemu.resolve(),
        args.bios.resolve(),
        args.gl_optional,
        texture_sampling=args.texture_sampling,
    )


if __name__ == "__main__":
    sys.exit(main())
