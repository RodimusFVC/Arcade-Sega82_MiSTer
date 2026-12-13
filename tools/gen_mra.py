#!/usr/bin/env python3
"""Generate MRAs for the Sega82 core straight from MAME source. Engine: RodimusCoresMaster_MiSTer/tools/mra_lib.py
(its docstring has the release layout, the ioctl index map and the game-ID block).

Usage:
    gen_mra.py <releases_dir> [set ...]      (no sets: every supported set)
    gen_mra.py --check                       every GAME() in DRIVERS accounted for, every ROM_START parsed

Boards (variant byte): 1 zaxxon (zaxxon.cpp), 2 turbo (turbo.cpp), 3 stactics (stactics.cpp), 4 monacogp (monacogp.cpp),
5 buckrog (turbo.cpp buckroge / buckrogu), 6 subroc3d (turbo.cpp).
Index 0 = the dispatcher's Shared ROM blocks: 4 banks of power-of-two chunks (one dpram_dc each), sized to the largest
set (congo); a board reads a bank through two ports, so no bank holds more than two parallel readers in any set.
    bank 0 0x00000 52K  sprites gfx 0x00000, char gfx 0x0C000 (turbo: subcpu / unkproms 0x00000, fgtiles 0x0C000)
    bank 1 0x10000 48K  main CPU 0x10000; zaxxon-like bg gfx 0x16000, congo tilemap 0x18000, turbo road 0x16000,
                        buckrog bgcolor 0x18000
    bank 2 0x20000 32K  zaxxon-like tilemap; congo bg gfx 0x20000 + sound CPU 0x26000; turbo / stactics PROMs
    bank 3 0x28000  1K  zaxxon / congo colour PROM
    bank 4 0x29000  4K  razmataz / ixion USB 8035 program (ROM_PARALLEL: read by the 8035 next to the video's ports)
    DDR3   0x40000      turbo family sprites (ROM_OFFCHIP, master ddr_rom)
Turbo / stactics placements are provisional until their boards. monacogp: every PROM in its own 1K slot of bank 0
(slot = the monacogp ROM_LOAD order, MGP_SLOT); monacogpa's two 1K PROMs are split onto the slots of the parts they
replace, so both sets load the same layout. MAME has no INPUT_PORTS for monacogp (driver stub): MGP_PORTS stands in.
"""
import sys
from pathlib import Path
sys.path.insert(0, "/Work/Projects/RodimusCoresMaster_MiSTer/tools")
sys.path.insert(0, str(Path(__file__).resolve().parent))   # dsnd_boards
import mra_lib

V_ZAXXON, V_TURBO, V_STACTICS, V_MONACOGP, V_BUCKROG, V_SUBROC = 1, 2, 3, 4, 5, 6

# buckrog sprite levels are 0x8000 apart with at most 0x6000 loaded each: packed back to back from 0x40000 (DDR3)
_BR_LEVELS = [(0x00000, 0x2000), (0x08000, 0x2000), (0x10000, 0x4000), (0x18000, 0x4000),
              (0x20000, 0x4000), (0x28000, 0x6000), (0x30000, 0x6000), (0x38000, 0x6000)]
_BR_SPLIT, _a = [], 0x40000
for _lo, _ln in _BR_LEVELS:
    _BR_SPLIT.append((_lo, _ln, _a))
    _a += _ln


class Core(mra_lib.Core):
    RBF = "Sega82"
    DRIVERS = ["zaxxon.cpp", "turbo.cpp", "stactics.cpp", "monacogp.cpp"]
    PER_DRIVER = True
    # <series> / <category> per parent (was the mra_lib default "Maze" on all but Monaco GP)
    SERIES_BY_PARENT = {"monacogp": ("Monaco GP", "Driving"), "zaxxon": ("Zaxxon", "Shooter"),
                        "szaxxon": ("Super Zaxxon", "Shooter"), "futspy": ("Future Spy", "Shooter"),
                        "congo": ("Congo Bongo", "Platform"), "razmataz": ("Razzmatazz", "Shooter"),
                        "ixion": ("Ixion", "Shooter"), "turbo": ("Turbo", "Driving"),
                        "subroc3d": ("Subroc-3D", "Shooter"), "buckrog": ("Buck Rogers", "Shooter"),
                        "stactics": ("Space Tactics", "Shooter")}
    MACRO_HEADERS = []
    CLK_HZ, FRAME_HZ = 48_660_000, 48_660_000 / 8 / (384 * 264)   # zaxxon clock set; per board: HS_CLOCK / hiscore_xml
    ART_NATIVE = (256, 224)
    ART_INDEX = 6                   # index 5 = discrete sound program (dsnd_0)
    ART_NATIVE_BY = {"monacogp": (360, 240)}

    REGIONS = {
        "gfx_spr":     (0x00000, 0xC000),
        "subcpu":      (0x00000, 0x2000),
        "unkproms":    (0x00000, 0x0100),
        "roms":        (0x00000, 0x8000),
        "gfx_tx":      (0x0C000, 0x1000),
        "fgtiles":     (0x0C000, 0x1000),
        "beam":        (0x0C000, 0x1000),
        "maincpu":     (0x10000, 0x8000),
        "gfx_bg":      (0x16000, 0x6000),         # after a full 24K maincpu (razmataz u29 is 8K)
        "road":        (0x16000, 0x5000),
        "bgcolor":     (0x18000, 0x2000),
        "tilemap_dat": (0x20000, 0x8000),
        "audiocpu":    (0x26000, 0x2000),
        "proms":       (0x28000, 0x0200),
        "usbcpu":      (0x29000, 0x1000),
        "sprites":     (0x40000, 0x40000),
    }
    IGNORED_REGIONS = {"plds"}
    REGION_OVERRIDE = {
        "congo": {"gfx_bg": (0, 0x20000, 0x6000), "tilemap_dat": (0, 0x18000, 0x4000)},
        **{m: {"proms": (0, 0x20000, 0x2000)} for m in ("turbo", "subroc3d", "stactics")},
        **{m: {"proms": (0, 0x20000, 0x2000), "sprites": "split"} for m in ("buckroge", "buckrogu")},
    }
    REGION_SPLIT = {m: {"sprites": _BR_SPLIT} for m in ("buckroge", "buckrogu")}
    ROM_PARALLEL = {"usbcpu": "razmataz / ixion USB 8035 program: fetched by the 8035 while the video uses both ports of "
                              "every other bank (zaxxon board, ROM bank 4)"}
    ROM_OFFCHIP = {"sprites": "turbo family sprite levels in DDR3 (master ddr_rom row port, turbo board line prefetch)"}

    SUPPORTED = {
        ("zaxxon.cpp", "zaxxon", "empty_init"): V_ZAXXON,
        ("zaxxon.cpp", "szaxxon", "init_zaxxonj"): V_ZAXXON,
        ("zaxxon.cpp", "szaxxone", "empty_init"): V_ZAXXON,
        ("zaxxon.cpp", "futspye", "empty_init"): V_ZAXXON,
        ("zaxxon.cpp", "razmataze", "empty_init"): V_ZAXXON,
        ("zaxxon.cpp", "ixion", "empty_init"): V_ZAXXON,
        ("zaxxon.cpp", "congo", "empty_init"): V_ZAXXON,
        ("turbo.cpp", "turbo", "empty_init"): V_TURBO,
        ("turbo.cpp", "turbo", "init_turbo_enc"): V_TURBO,
        ("turbo.cpp", "subroc3d", "empty_init"): V_SUBROC,
        ("turbo.cpp", "buckroge", "empty_init"): V_BUCKROG,
        ("turbo.cpp", "buckrogu", "empty_init"): V_BUCKROG,
        ("stactics.cpp", "stactics", "empty_init"): V_STACTICS,
        ("monacogp.cpp", "monacogp", "empty_init"): V_MONACOGP,
    }
    WORKING_HERE = {"monacogp", "monacogpa"}
    DECODE = {"init_zaxxonj": (0x01, 0),   # core byte [0]: zaxxonj / zaxxonb ROM tables (decoded on read in the board)
              "init_turbo_enc": (0x02, 0)}  # core byte [1]: turboa-e ROM XOR (decoded on read in the turbo board)
    # zaxxon board flags2 (game-ID byte 3) by machine: [0] 128 sprites, [2:1] flip-X bit (0 code b6, 1 code b7,
    # 2 colour b7), [3] congo, [4] no bg skew, [6:5] CPU encryption (1 315-5013, 2 315-5061, 3 315-5098), [7] Universal
    # Sound Board (razmataz / ixion; the board tells them apart by the encryption field)
    ZAX_FLAGS2 = {"szaxxone": 0x20, "futspye": 0x43, "razmataze": 0xF0, "ixion": 0xB0, "congo": 0x0D}

    PORTS = [("SW00", "IN0"), ("SW01", "IN1", "DSW1"), ("SW100", "DSW2"), ("COIN", "DSW3"), ("DSW02",), ("DSW03",)]
    PORTS_BY_MACHINE = {
        "razmataze": [("SW04",), ("SW0C",), ("SW100",), ("COIN",), ("DSW02",), ("DSW03",)],
        "turbo": [("IN0",), ("DSW1",), ("DSW2",), ("DSW3",), ("NONE",), ("NONE2",)],
        "buckroge": [("IN0",), ("IN1",), ("DSW1",), ("DSW2",), ("NONE",), ("NONE2",)],
        "buckrogu": [("IN0",), ("IN1",), ("DSW1",), ("DSW2",), ("NONE",), ("NONE2",)],
        "subroc3d": [("IN0",), ("IN1",), ("DSW1",), ("DSW2",), ("DSW3",), ("NONE",)],
        "monacogp": [("IN0",), ("DSW",), ("NONE",), ("NONE2",), ("NONE3",), ("NONE4",)],
        "stactics": [("IN0",), ("IN1",), ("IN2",), ("IN3",), ("FAKE",), ("NONE",)],
    }
    CTL_BY_MACHINE = {"stactics": {("BUTTON7", 1): 36}}
    BUTTONS_BY_MACHINE = {"turbo": {1: "Accelerate", 2: "-", 3: "Gear Shift"},
                          "monacogp": {1: "Accelerate", 2: "Gear Shift"}}   # pedal = button 1 (ctl_pedal in the top)   # 7 buttons: the 7th on the Rack Test slot (joystick bit 14)
    MAX_DIP_PORTS = 4               # congo / tiptop: factory test DIPs on SW00 / SW01 (default off) = a 4th DIP byte
    SKIP = {}
    # hiscore: START_WAIT = the layout's last boot-time write to its hiscore.dat ranges + 2 frames, measured in the core
    # (verilator board_tb +hw taps, frames from reset); monacogp has no CPU / no hiscore.dat entry
    HISCORE_INIT_FRAME = {"zaxxon": 4, "congo": 7, "futspy": 2, "razmataz": 2, "ixion": 6, "turbo": 6, "buckrog": 8,
                          "zoom909": 69, "subroc3d": 168, "stactics": 50}   # 2026-12-02 (subroc3d: the end byte B049 is
                          # an attract countdown, so the restore lands when it reads F6, frame ~227)
    HISCORE_FROM = {"turboe": "turbo"}      # encrypted Turbo: the same program / RAM layout, no hiscore.dat entry
    # per board: (CLK_SYS, clocks per frame) -- the hiscore module counts START_WAIT in its own clock, set per board
    HS_CLOCK = {V_ZAXXON: (48_660_000, 8 * 384 * 264), V_TURBO: (39_936_000, 8 * 320 * 264),
                V_BUCKROG: (39_936_000, 8 * 320 * 264), V_SUBROC: (39_936_000, 8 * 320 * 264),
                V_STACTICS: (46_405_440, 9 * 328 * 262), V_MONACOGP: (42_954_540, 1)}

    def hiscore_xml(self, g):
        clk, per = self.HS_CLOCK[self.variant_byte(self.variant(g))]
        self.CLK_HZ, self.FRAME_HZ = clk, clk / per
        return super().hiscore_xml(g)

    def dsnd_program(self, g):
        import dsnd_boards
        return dsnd_boards.program(g["machine"])

    BR_FLAGS2 = {"buckroge": 0x01}  # buckrog board flags2: [0] 315-5014 main CPU (sega_decrypt chip 26)

    def flags2(self, g):
        vb = self.variant_byte(self.variant(g))
        if vb == V_ZAXXON:
            return self.ZAX_FLAGS2.get(g["machine"], 0)
        return self.BR_FLAGS2.get(g["machine"], 0) if vb == V_BUCKROG else 0

    # monacogp PROM slots (1K each in bank 0) by board position; the board reads each PROM at slot x 0x400
    MGP_SLOT = {"ic59": 0, "ic65": 1, "ic71": 2, "ic77": 3, "ic84": 4, "ic91": 5, "ic98": 6, "ic111": 7, "ic105": 8,
                "ic115": 9, "ic12": 10, "ic17": 11, "ic30": 12, "ic51": 13, "ic64": 14, "ic99": 15, "ic106": 16,
                "ic113": 17, "ic120": 18, "ic21": 19}
    # monacogpa 1K parts: (source offset, slot) per 512-byte half. prb-16 = PRa141 + PRa140 (CRC-combined from the
    # two dumps); prb-14 = PRa130 + "half of PRa129" per the driver notes: second half on PRa129's slot (unverified)
    MGP_SPLIT = {"ic98": [(0x000, 6), (0x200, 5)], "ic17": [(0x000, 11), (0x200, 10)]}
    # cabinet controls (Monaco GP 96577-P sheets A / F): coin, test (free credit), accelerator, shift lever, tilt, credit
    # button (second play on 1 coin 2 plays); SW1
    # play-per-coin and the game time (VR1 on the 555, 0.889-1.215 s per count, 90 counts)
    MGP_PORTS = {
        "IN0": [dict(mask=0x01, kind="input", default=0x01, type="COIN1", player=1, name=None, settings=[], fourway=False),
                dict(mask=0x02, kind="input", default=0x02, type="SERVICE1", player=1, name=None, settings=[], fourway=False),
                dict(mask=0x04, kind="input", default=0x04, type="BUTTON1", player=1, name="Accelerate", settings=[], fourway=False),
                dict(mask=0x08, kind="input", default=0x08, type="BUTTON2", player=1, name="Gear Shift", settings=[], fourway=False),
                dict(mask=0x10, kind="input", default=0x10, type="TILT", player=1, name=None, settings=[], fourway=False),
                dict(mask=0x20, kind="input", default=0x20, type="START1", player=1, name=None, settings=[], fourway=False)],
        "DSW": [dict(mask=0x01, kind="dip", default=0x01, name="Coinage", settings=[(0x01, "1 Coin 1 Play"), (0x00, "1 Coin 2 Plays")]),
                dict(mask=0x06, kind="dip", default=0x02, name="Game Time",
                     settings=[(0x00, "80 s"), (0x02, "90 s"), (0x04, "100 s"), (0x06, "109 s")])],
    }
    MGP_ROT = "ROT90"       # monitor mounted vertically: the raster H counter runs down the screen (sheet B)

    def games(self):
        games = super().games()
        for n in ("monacogp", "monacogpa"):
            if n in games:
                games[n]["rot"] = self.MGP_ROT
        return games

    def ports(self, g):
        if g["machine"] == "monacogp":
            return {k: [dict(f) for f in v] for k, v in self.MGP_PORTS.items()}
        return super().ports(g)

    def pre_place(self, segs, g, variant):
        """monacogp: every PROM is loaded at offset 0 of "roms" in the driver; here each gets its own 1K slot."""
        if variant != V_MONACOGP:
            return segs
        out = []
        for s in segs:
            if s["region"] != "roms":
                out.append(s)
                continue
            ic = s["name"].rsplit(".", 1)[-1]
            if ic not in self.MGP_SLOT:
                raise SystemExit(f'{g["name"]}: no PROM slot for {s["name"]}')
            if s["len"] > 0x200:
                for so, slot in self.MGP_SPLIT[ic]:
                    out.append(dict(s, src=so, len=0x200, dst=slot * 0x400))
            else:
                out.append(dict(s, dst=self.MGP_SLOT[ic] * 0x400))
        return out


if __name__ == "__main__":
    Core().main(sys.argv)
