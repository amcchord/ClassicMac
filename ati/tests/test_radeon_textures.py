#!/usr/bin/env python3
"""Regression tests for ATI Radeon R100 3D texture cache eviction and residency.

Drives the real ati-vga,model=r100 3D engine over qtest (loopback TCP, so it
runs identically on macOS, Linux, and Windows without a guest OS or ROM):

  1. >1,024 distinct textures & vid_restart-style reuse: draws T0 (verifying
     clean-VRAM cache hit on immediate repeat), cycles 1,200 distinct textures
     via an asynchronous indirect buffer so T0 is evicted from the 1,024-slot
     GL table, then re-draws T0 both with untouched VRAM (`tracked==0`) and
     after rewriting identical T0 bytes (`tracked==1`, `vid_restart` case),
     asserting T0 renders its exact non-black color and `tex_live <= 1024`.
  2. >4,096 distinct textures: exceeds the old 4,096-entry device cache size
     (TEXC_BITS=12) and verifies both T0 and an intermediate evicted texture
     re-upload and render accurately with bounded `tex_live == 1024`.
  3. Async FIFO & multi-texture draw: queues a dual-texture draw (unit 0 +
     unit 1), 1,100 evicting draws, and post-eviction draws of both textures
     into distinct viewport strips in a single indirect buffer before syncing,
     verifying pre-eviction and post-eviction strips all match exact colors.
  4. Same-page small-texture rewrite & legacy key-bit overlap: verifies
     modifying a texture sharing a 4 KiB VRAM page with another cached texture
     is never masked by the neighbor's dirty-page clear, and distinct
     descriptors whose legacy keys collided (`swp=0, levels=1` vs
     `swp=1, levels=5`) bind independently even simultaneously in one draw.
  5. Device reset (`system_reset`): verifies GL/device texture state resets
     cleanly (`tex_live == 1` after single post-reset draw) and renders exact
     pixels.

usage: test_radeon_textures.py [--gl-optional] --qemu QEMU_PPC --support BIOS_DIR
"""
import argparse
import os
from pathlib import Path
import re
import socket
import struct
import sys

from test_qemu_ati import QMP

VRAM_BASE = 0x84000000
MMIO_BASE = 0x88000000

# R100 registers
MC_FB_LOCATION = 0x0148
CP_RB_CNTL = 0x0704
CP_IB_BASE = 0x0738
CP_IB_BUFSZ = 0x073c
SURFACE_CNTL = 0x0b00
RBBM_STATUS = 0x0e40
PP_CNTL = 0x1c38
RB3D_CNTL = 0x1c3c
RB3D_COLOROFFSET = 0x1c40
RE_WIDTH_HEIGHT = 0x1c44
RB3D_COLORPITCH = 0x1c48
SE_CNTL = 0x1c4c
SE_COORD_FMT = 0x1c50
PP_TXFILTER_0 = 0x1c54
PP_TXFORMAT_0 = 0x1c58
# PP_TXFORMAT ALPHA_IN_MAP: the map has alpha. X.org's R100 format table sets
# it for ARGB8888 and leaves it clear for x8r8g8b8; with it clear, texel alpha
# reads 1 (ati-vga,x-tex-alpha).
TXFORMAT_ALPHA_IN_MAP = 1 << 6
PP_TXOFFSET_0 = 0x1c5c
PP_TXCBLEND_0 = 0x1c60
PP_TXABLEND_0 = 0x1c64
PP_TEX_STRIDE = 0x18
SE_CNTL_STATUS = 0x2140
RE_TOP_LEFT = 0x26c0

VF_ST0 = 1 << 7
VF_ST1 = 1 << 8

# VRAM layout (inside 32 MiB VRAM, MC_FB_LOCATION maps MC 0..32 MiB 1:1)
RT_OFFSET = 0x00010000          # 64x64 ARGB8888 render target (16 KiB)
TEX_BASE = 0x00100000           # 4,200 textures at 4 KiB stride -> up to 0x1168000
TEX_STRIDE = 0x1000
SAME_PAGE_A = 0x01200000        # Two 4x4 textures sharing one 4 KiB page
SAME_PAGE_B = 0x01200100
KEY_OVERLAP_MC = 0x01210000     # Same MC with legacy swp/levels key collision
IB_OFFSET = 0x01800000          # Indirect buffer (up to 8 MiB free)

RT_W = 64
RT_H = 64


def f2u(val: float) -> int:
    return struct.unpack("<I", struct.pack("<f", val))[0]


def argb32(r: int, g: int, b: int, a: int = 0xff) -> int:
    return (a << 24) | (r << 16) | (g << 8) | b


def make_tex_4x4(r: int, g: int, b: int, a: int = 0xff) -> bytes:
    """4x4 ARGB8888 texture with 32-byte row pitch (128 bytes total)."""
    px = struct.pack("<I", argb32(r, g, b, a))
    row = px * 4 + b"\x00" * 16
    return row * 4


def pkt0(reg: int, *vals: int) -> list[int]:
    assert vals
    hdr = ((len(vals) - 1) << 16) | (reg >> 2)
    return [hdr, *vals]


def pkt3_draw_quad(x0: float, y0: float, x1: float, y1: float,
                   dual_tex: bool = False) -> list[int]:
    """Build a 3D_DRAW_IMMD (op 0x29) packet drawing a 2-triangle quad."""
    vfmt = VF_ST0 | (VF_ST1 if dual_tex else 0)
    vf = (6 << 16) | 4  # 6 vertices, triangle list
    coords = [
        (x0, y0), (x1, y0), (x1, y1),
        (x0, y0), (x1, y1), (x0, y1),
    ]
    body = [vfmt, vf]
    for x, y in coords:
        body.extend((f2u(x), f2u(y), f2u(0.5), f2u(0.5)))
        if dual_tex:
            body.extend((f2u(0.5), f2u(0.5)))
    hdr = (3 << 30) | ((len(body) - 1) << 16) | (0x29 << 8)
    return [hdr, *body]


class RadeonCard:
    def __init__(self, qemu: str, support: str):
        self.listener = socket.socket()
        self.listener.bind(("127.0.0.1", 0))
        self.listener.listen(1)
        self.listener.settimeout(30)
        port = self.listener.getsockname()[1]
        env = {k: v for k, v in os.environ.items()
               if k not in ("CLASSICMAC_ATI_3D", "RETROBOOT_ATI_3D")}
        self.qmp = QMP([
            qemu, "-M", "mac99,via=cuda,audiodev=snd0", "-audiodev", "none,id=snd0",
            "-cpu", "7400", "-m", "256", "-L", support,
            "-display", "none", "-monitor", "none", "-serial", "none",
            "-nic", "none", "-S", "-qmp", "stdio",
            "-vga", "none", "-nodefaults", "-device",
            "ati-vga,id=ati0,model=r100,vgamem_mb=32,romfile=,addr=0x11,guest_hwcursor=on",
            "-qtest", f"tcp:127.0.0.1:{port}", "-qtest-log", os.devnull,
        ], env)
        self.sock, _ = self.listener.accept()
        self.sock.settimeout(30)
        self.sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        self.stream = self.sock.makefile("rwb", buffering=0)

    def write(self, address: int, data: bytes) -> None:
        chunk = 16384
        for off in range(0, len(data), chunk):
            part = data[off:off + chunk]
            self.stream.write(
                f"write {address + off:#x} {len(part)} 0x{part.hex()}\n".encode()
            )
            answer = self.stream.readline().strip()
            assert answer == b"OK", answer

    def read(self, address: int, size: int) -> bytes:
        self.stream.write(f"read {address:#x} {size}\n".encode())
        answer = self.stream.readline().decode().strip()
        assert answer.startswith("OK 0x"), answer
        return bytes.fromhex(answer[5:])

    def word(self, address: int, value: int) -> None:
        self.write(address, struct.pack("<I", value))

    def readl(self, address: int) -> int:
        self.stream.write(f"readl {address:#x}\n".encode())
        answer = self.stream.readline().decode().strip()
        assert answer.startswith("OK "), answer
        return int(answer.split()[1], 0)

    def config(self, register: int, value: int) -> None:
        self.word(0xf2800000, 0x80000000 | (0x11 << 11) | register)
        self.word(0xf2c00000, value)

    def reg(self, register: int, value: int) -> None:
        self.word(MMIO_BASE + register, value)

    def stats(self) -> tuple[str, dict[str, str]]:
        raw = self.qmp.cmd("qom-get", path="/machine/peripheral/ati0",
                           property="x-accel-stats")
        parsed = dict(re.findall(r"(\w+)=([^\s]+)", raw))
        return raw, parsed

    def renderer(self) -> str:
        return self.qmp.cmd("qom-get", path="/machine/peripheral/ati0",
                            property="x-gl-renderer")

    def init_3d(self) -> None:
        self.config(0x10, VRAM_BASE)
        self.config(0x18, MMIO_BASE)
        self.config(0x04, 7)
        for reg, val in (
            (MC_FB_LOCATION, 0x01ff0000),
            (SURFACE_CNTL, 0),
            (CP_RB_CNTL, 0),
            (RB3D_CNTL, 6 << 10),           # ARGB8888, no Z/blend
            (RB3D_COLOROFFSET, RT_OFFSET),
            (RB3D_COLORPITCH, RT_W),
            (RE_TOP_LEFT, 0),
            (RE_WIDTH_HEIGHT, ((RT_H - 1) << 16) | (RT_W - 1)),
            (SE_CNTL, (3 << 1) | (3 << 3) | (2 << 8)),  # no cull, Gouraud
            (SE_CNTL_STATUS, 1 << 8),       # TCL bypass
            (SE_COORD_FMT, 1 | 2),          # pre-projected XY/Z, raw ST
            (PP_CNTL, (1 << 4) | (1 << 12)),
            (PP_TXFILTER_0, 0),             # NEAREST, 1 level, REPEAT
            (PP_TXFORMAT_0, 6 | TXFORMAT_ALPHA_IN_MAP | (2 << 8) | (2 << 12)),  # 4x4 ARGB8888
            (PP_TXCBLEND_0, 10 | (4 << 5)),  # T0.rgb * dif.rgb
            (PP_TXABLEND_0, 5 | (2 << 4)),   # T0.a * dif.a
            # Stage 1 pre-configured for dual-texture modulate (cur * T1)
            (PP_TXFILTER_0 + PP_TEX_STRIDE, 0),
            (PP_TXFORMAT_0 + PP_TEX_STRIDE, 6 | TXFORMAT_ALPHA_IN_MAP | (2 << 8) | (2 << 12)),
            (PP_TXCBLEND_0 + PP_TEX_STRIDE, 2 | (12 << 5)),
            (PP_TXABLEND_0 + PP_TEX_STRIDE, 1 | (6 << 4)),
        ):
            self.reg(reg, val)

    def exec_ib(self, dwords: list[int]) -> None:
        blob = struct.pack(f"<{len(dwords)}I", *dwords)
        self.write(VRAM_BASE + IB_OFFSET, blob)
        self.reg(CP_IB_BASE, IB_OFFSET)
        self.reg(CP_IB_BUFSZ, len(dwords))

    def sync(self) -> None:
        self.readl(MMIO_BASE + RBBM_STATUS)

    def clear_rt(self) -> None:
        self.write(VRAM_BASE + RT_OFFSET, b"\x00" * (RT_W * RT_H * 4))

    def pixel(self, x: int, y: int) -> tuple[int, int, int, int]:
        raw = self.read(VRAM_BASE + RT_OFFSET + (y * RT_W + x) * 4, 4)
        word = struct.unpack("<I", raw)[0]
        return (
            (word >> 16) & 0xff,
            (word >> 8) & 0xff,
            word & 0xff,
            (word >> 24) & 0xff,
        )

    def close(self) -> str:
        log = self.qmp.close()
        self.stream.close()
        self.sock.close()
        self.listener.close()
        return log


def distinct_color(idx: int) -> tuple[int, int, int, int]:
    """Deterministic bright non-black RGBA color for texture index idx."""
    r = 32 + ((idx * 53 + 17) % 200)
    g = 32 + ((idx * 97 + 41) % 200)
    b = 32 + ((idx * 131 + 73) % 200)
    return (r, g, b, 255)


def run_tests(qemu: str, support: str, gl_optional: bool) -> int:
    card = RadeonCard(qemu, support)
    try:
        raw_stats, stats = card.stats()
        renderer = card.renderer()
        print(f"    ati-vga x-gl-renderer: {renderer or '(none)'}")
        if stats.get("gl") != "on":
            if gl_optional:
                print("    WARN  no host GL on this builder (--gl-optional); skipping 3D texture test")
                return 0
            raise AssertionError(f"expected gl=on, got: {raw_stats}")

        card.init_3d()
        card.clear_rt()

        t0_color = (0xe0, 0x40, 0x20, 0xff)
        t500_color = (0x20, 0xd0, 0x90, 0xff)
        t1200_color = (0x40, 0x70, 0xf0, 0xff)

        # Populate T0..T1200 in distinct 4 KiB VRAM pages.
        card.write(VRAM_BASE + TEX_BASE, make_tex_4x4(*t0_color))
        for i in range(1, 1201):
            col = t500_color if i == 500 else (t1200_color if i == 1200 else distinct_color(i))
            card.write(VRAM_BASE + TEX_BASE + i * TEX_STRIDE, make_tex_4x4(*col))

        # ------------------------------------------------------------------
        # 1. Baseline draw of T0 + clean hit + >1,024 eviction + vid_restart
        # ------------------------------------------------------------------
        card.exec_ib(pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 64, 64))
        card.sync()
        got = card.pixel(8, 8)
        assert got == t0_color, f"initial T0 draw mismatch: got {got}, want {t0_color}"
        # Immediate repeat must hit the clean-VRAM fast path with zero upload.
        _, st_before = card.stats()
        card.exec_ib(pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 64, 64))
        card.sync()
        _, st_after = card.stats()
        assert int(st_after["tex_uploads"]) == int(st_before["tex_uploads"]), (
            f"repeat T0 should not re-upload: {st_before} -> {st_after}"
        )
        assert int(st_after["tex_clean_hits"]) == int(st_before["tex_clean_hits"]) + 1, (
            f"repeat T0 should increment tex_clean_hits: {st_before} -> {st_after}"
        )
        if "tex_live" in st_after:
            assert int(st_after["tex_live"]) == 1 and int(st_after["tex_evictions"]) == 0, st_after
        print(f"    OK  initial T0 draw + clean hit verified ({got})")

        # Cycle T1..T1200 in a single async IB (evicts T0 from 1,024-slot GL table).
        ib: list[int] = []
        for i in range(1, 1201):
            ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + i * TEX_STRIDE))
            ib.extend(pkt3_draw_quad(0, 0, 64, 64))
        card.exec_ib(ib)
        card.sync()
        got_1200 = card.pixel(8, 8)
        assert got_1200 == t1200_color, f"T1200 draw mismatch: got {got_1200}, want {t1200_color}"

        # Re-draw T0 with UNMODIFIED VRAM (`tracked==0`, identical address/key).
        card.exec_ib(pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 64, 64))
        card.sync()
        got_after_1200 = card.pixel(8, 8)
        assert got_after_1200 == t0_color, (
            f"T0 turned black/corrupt after 1,200 textures: got {got_after_1200}, want {t0_color}"
        )

        # vid_restart-style reuse: evict T0 again, then rewrite IDENTICAL bytes
        # into T0's VRAM (`tracked==1`, identical content hash), then re-draw T0.
        card.exec_ib(ib)
        card.write(VRAM_BASE + TEX_BASE, make_tex_4x4(*t0_color))
        card.exec_ib(pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 64, 64))
        card.sync()
        got_vid_restart = card.pixel(8, 8)
        assert got_vid_restart == t0_color, (
            f"T0 turned black after vid_restart identical-bytes rewrite: "
            f"got {got_vid_restart}, want {t0_color}"
        )
        _, st_1200 = card.stats()
        if "tex_live" in st_1200:
            assert int(st_1200["tex_live"]) == 1024, st_1200
            assert int(st_1200["tex_evictions"]) >= 177, st_1200
        print(f"    OK  T0 survived >1,024 eviction (clean={got_after_1200}, vid_restart={got_vid_restart})")

        # ------------------------------------------------------------------
        # 2. Exceed >4,096 distinct textures (old TEXC_N = 4096)
        # ------------------------------------------------------------------
        for i in range(1201, 4201):
            card.write(VRAM_BASE + TEX_BASE + i * TEX_STRIDE,
                       make_tex_4x4(*distinct_color(i)))
        ib = []
        for i in range(1201, 4201):
            ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + i * TEX_STRIDE))
            ib.extend(pkt3_draw_quad(0, 0, 64, 64))
        card.exec_ib(ib)
        card.sync()

        card.exec_ib(
            pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 32, 64) +
            pkt0(PP_TXOFFSET_0, TEX_BASE + 500 * TEX_STRIDE) + pkt3_draw_quad(32, 0, 64, 64)
        )
        card.sync()
        got_t0 = card.pixel(8, 8)
        got_t500 = card.pixel(40, 8)
        assert got_t0 == t0_color, f"T0 mismatch after 4,200 textures: got {got_t0}, want {t0_color}"
        assert got_t500 == t500_color, f"T500 mismatch after 4,200 textures: got {got_t500}, want {t500_color}"
        _, st_4200 = card.stats()
        if "tex_live" in st_4200:
            tex_live = int(st_4200["tex_live"])
            tex_evict = int(st_4200["tex_evictions"])
            assert tex_live == 1024 and tex_evict >= 3178, st_4200
            print(f"    OK  >4,096 textures: T0={got_t0}, T500={got_t500}, tex_live={tex_live}, tex_evictions={tex_evict}")
        else:
            print(f"    OK  >4,096 textures: T0={got_t0}, T500={got_t500}")

        # ------------------------------------------------------------------
        # 3. Single async burst: dual-texture draw BEFORE eviction, 1,100
        #    evicting draws, and re-draws AFTER eviction — no intermediate sync
        # ------------------------------------------------------------------
        t_unit0 = (255, 128, 0, 255)
        t_unit1 = (128, 255, 255, 255)
        card.write(VRAM_BASE + TEX_BASE + 1 * TEX_STRIDE, make_tex_4x4(*t_unit0))
        card.write(VRAM_BASE + TEX_BASE + 2 * TEX_STRIDE, make_tex_4x4(*t_unit1))
        ib = []
        # Strip A [0..16): dual-texture draw of unit0=T1, unit1=T2
        ib.extend(pkt0(PP_CNTL, (3 << 4) | (3 << 12)))
        ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + 1 * TEX_STRIDE))
        ib.extend(pkt0(PP_TXOFFSET_0 + PP_TEX_STRIDE, TEX_BASE + 2 * TEX_STRIDE))
        ib.extend(pkt3_draw_quad(0, 0, 16, 64, dual_tex=True))
        # Switch back to single-texture on strip D [16..32) for 1,100 evictions
        ib.extend(pkt0(PP_CNTL, (1 << 4) | (1 << 12)))
        for i in range(10, 1110):
            ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + i * TEX_STRIDE))
            ib.extend(pkt3_draw_quad(16, 0, 32, 64))
        # Strip B [32..48): re-draw T1 (evicted while burst was queued)
        ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + 1 * TEX_STRIDE))
        ib.extend(pkt3_draw_quad(32, 0, 48, 64))
        # Strip C [48..64): re-draw T2 (evicted while burst was queued)
        ib.extend(pkt0(PP_TXOFFSET_0, TEX_BASE + 2 * TEX_STRIDE))
        ib.extend(pkt3_draw_quad(48, 0, 64, 64))
        card.exec_ib(ib)
        card.sync()
        got_a = card.pixel(8, 8)
        got_b = card.pixel(40, 8)
        got_c = card.pixel(56, 8)
        want_a = (round(255 * 128 / 255), round(128 * 255 / 255), 0, 255)
        assert all(abs(got_a[k] - want_a[k]) <= 1 for k in range(4)), (
            f"async pre-eviction dual-tex strip corrupted: got {got_a}, want ~{want_a}"
        )
        assert got_b == t_unit0, f"async post-eviction T1 mismatch: got {got_b}, want {t_unit0}"
        assert got_c == t_unit1, f"async post-eviction T2 mismatch: got {got_c}, want {t_unit1}"
        print(f"    OK  async burst FIFO + dual-texture: pre={got_a}, postT1={got_b}, postT2={got_c}")

        # ------------------------------------------------------------------
        # 4. Same-page small-texture rewrite + simultaneous legacy key overlap
        # ------------------------------------------------------------------
        col_a = (0x10, 0xc0, 0x30, 0xff)
        col_b1 = (0xc0, 0x20, 0xb0, 0xff)
        col_b2 = (0x30, 0xb0, 0xe0, 0xff)
        card.write(VRAM_BASE + SAME_PAGE_A, make_tex_4x4(*col_a))
        card.write(VRAM_BASE + SAME_PAGE_B, make_tex_4x4(*col_b1))
        card.exec_ib(
            pkt0(PP_TXOFFSET_0, SAME_PAGE_A) + pkt3_draw_quad(0, 0, 32, 64) +
            pkt0(PP_TXOFFSET_0, SAME_PAGE_B) + pkt3_draw_quad(32, 0, 64, 64)
        )
        card.sync()
        assert card.pixel(8, 8) == col_a
        assert card.pixel(40, 8) == col_b1
        # Modify B on the same 4 KiB page, draw A first (clears page dirty bit),
        # then draw B and verify B still picks up the in-place modification.
        card.write(VRAM_BASE + SAME_PAGE_B, make_tex_4x4(*col_b2))
        card.exec_ib(
            pkt0(PP_TXOFFSET_0, SAME_PAGE_A) + pkt3_draw_quad(0, 0, 32, 64) +
            pkt0(PP_TXOFFSET_0, SAME_PAGE_B) + pkt3_draw_quad(32, 0, 64, 64)
        )
        card.sync()
        got_b2 = card.pixel(40, 8)
        assert got_b2 == col_b2, (
            f"same-page texture update missed after neighbor clear: got {got_b2}, want {col_b2}"
        )
        print(f"    OK  same-page small-texture rewrite detected: {got_b2}")

        # Legacy key collision check: (swp=0, levels=1) vs (swp=1, levels=5)
        # had identical legacy keys: (0<<30)^(1<<28) == (1<<30)^(5<<28) == 0x10000000.
        # Bind BOTH simultaneously on unit 0 and unit 1 in one draw!
        col_k1 = (0xf0, 0x20, 0x60, 0xff)
        px_k1 = struct.pack("<I", argb32(*col_k1))
        card.write(VRAM_BASE + KEY_OVERLAP_MC, px_k1 * (2048 // 4))
        fmt_16x16_swp0 = 6 | TXFORMAT_ALPHA_IN_MAP | (4 << 8) | (4 << 12) | (0 << 26)
        fmt_16x16_swp1 = 6 | TXFORMAT_ALPHA_IN_MAP | (4 << 8) | (4 << 12) | (1 << 26)
        filt_1lvl = 0
        filt_5lvl = 4 << 16  # maxl=4 -> levels=5
        # With 16-bit byte swap on little-endian ARGB bytes [B,G,R,A] -> [G,B,A,R]:
        # word = (R<<24)|(A<<16)|(B<<8)|G -> RGBA = (A, B, G, R)
        want_k2 = (col_k1[3], col_k1[2], col_k1[1], col_k1[0])
        want_mod = tuple(round(col_k1[k] * want_k2[k] / 255) for k in range(4))
        card.exec_ib(
            # Strip 0 [0..16): unit 0 = swp0/1lvl alone
            pkt0(PP_CNTL, (1 << 4) | (1 << 12)) +
            pkt0(PP_TXFILTER_0, filt_1lvl) +
            pkt0(PP_TXFORMAT_0, fmt_16x16_swp0) +
            pkt0(PP_TXOFFSET_0, KEY_OVERLAP_MC) +
            pkt3_draw_quad(0, 0, 16, 64) +
            # Strip 1 [16..32): unit 0 = swp1/5lvl alone
            pkt0(PP_TXFILTER_0, filt_5lvl) +
            pkt0(PP_TXFORMAT_0, fmt_16x16_swp1) +
            pkt0(PP_TXOFFSET_0, KEY_OVERLAP_MC) +
            pkt3_draw_quad(16, 0, 32, 64) +
            # Strip 2 [32..64): simultaneous unit 0 = swp0/1lvl AND unit 1 = swp1/5lvl
            pkt0(PP_CNTL, (3 << 4) | (3 << 12)) +
            pkt0(PP_TXFILTER_0, filt_1lvl) +
            pkt0(PP_TXFORMAT_0, fmt_16x16_swp0) +
            pkt0(PP_TXOFFSET_0, KEY_OVERLAP_MC) +
            pkt0(PP_TXFILTER_0 + PP_TEX_STRIDE, filt_5lvl) +
            pkt0(PP_TXFORMAT_0 + PP_TEX_STRIDE, fmt_16x16_swp1) +
            pkt0(PP_TXOFFSET_0 + PP_TEX_STRIDE, KEY_OVERLAP_MC) +
            pkt3_draw_quad(32, 0, 64, 64, dual_tex=True)
        )
        card.sync()
        got_k1 = card.pixel(8, 8)
        got_k2 = card.pixel(24, 8)
        got_mod = card.pixel(48, 8)
        assert got_k1 == col_k1, f"16x16 swp=0 mismatch: got {got_k1}, want {col_k1}"
        assert got_k2 == want_k2, f"16x16 swp=1 mismatch: got {got_k2}, want {want_k2}"
        assert all(abs(got_mod[k] - want_mod[k]) <= 1 for k in range(4)), (
            f"simultaneous legacy-key-overlap dual-tex aliased: got {got_mod}, want ~{want_mod}"
        )
        print(f"    OK  distinct swap/levels descriptors bind independently: {got_k1}, {got_k2}, mod={got_mod}")

        # ------------------------------------------------------------------
        # 5. Guest reset (`system_reset`) clears cache & GL textures cleanly
        # ------------------------------------------------------------------
        card.qmp.cmd("system_reset")
        card.init_3d()
        card.clear_rt()
        card.write(VRAM_BASE + TEX_BASE, make_tex_4x4(*t0_color))
        card.exec_ib(pkt0(PP_TXOFFSET_0, TEX_BASE) + pkt3_draw_quad(0, 0, 64, 64))
        card.sync()
        got_reset = card.pixel(8, 8)
        assert got_reset == t0_color, f"post-reset T0 draw mismatch: got {got_reset}, want {t0_color}"
        raw_stats, st_reset = card.stats()
        if "tex_live" in st_reset:
            assert int(st_reset["tex_live"]) == 1, f"expected tex_live=1 after reset+1 draw: {raw_stats}"
        print(f"    OK  post-system_reset T0 draw rendered {got_reset} (tex_live={st_reset.get('tex_live', 'n/a')})")

        print(f"    PASS all Radeon 3D texture eviction checks ({raw_stats})")
        return 0
    finally:
        card.close()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--gl-optional", action="store_true")
    parser.add_argument("--qemu", type=Path, required=True)
    parser.add_argument("--support", type=Path, required=True)
    args = parser.parse_args()
    return run_tests(str(args.qemu.resolve()), str(args.support.resolve()),
                     args.gl_optional)


if __name__ == "__main__":
    sys.exit(main())
