"""dsnd_boards.py - Sega82 discrete sound boards as dsnd_engine programs (rtl/rodimus/dsnd_engine, MRA index 5).

BOARDS maps a MAME machine config name to a function returning a finished dsnd.Board, or a list of up to three (a
board too big for one engine's 410-unit budget, split across dsnd_0 / dsnd_1 / dsnd_2; each sums its share into the output).
gen_mra.py emits the programs through the master dsnd_program() hook as MRA index 5 (sent after index 1): engine n's
program at n x 8 KB. Assembler = master tools/dsnd.py.
Engines: dsnd_0 / dsnd_1 / dsnd_2, TICK 1014, 410 budget units. FS = the machine's clock set / 1014 (CLOCK: zaxxon
48.66 MHz = 47988.2 Hz, turbo / buckrog / subroc3d 39.936 MHz = 39384.6 Hz, stactics 46.40544 MHz = 45764.7 Hz); set before each machine's programs are built. Zaxxon / congo
use OUT only (mono); turbo uses OUT / OUTR (cockpit stereo).
Sources (zaxxon board): byte 0 / 1 / 2 = Zaxxon sound 8255 ports A / B / C; congo: byte 0 / 1 = the sound 8255 ports
B / C; turbo board: byte 0 / 1 / 2 = 8255 #2 ports A / B / C, byte 3 = sound PROM PR-1279 data, byte 4 bit 7 = DIP
SW3:4 (dsnd_turbo.py); buckrog board: byte 0 / 1 = 8255 #1 ports A / B, byte 2 = the 14175 latches {HIT DIS0-2,
ACC0-3} (dsnd_buckrog.py); subroc3d board: bytes 0-3 = the MISSILE / TORPEDO / FIGHTER / HIT latch pairs, byte 4 = 8255
#1 port C (dsnd_subroc.py); stactics board: byte 0 = the sound latch lines, byte 1 = the 60A0-60E0 strobes + /PLAYER SHOT
SOUND (dsnd_stactics.py); monacogp board: byte 0 = {MUTE, MY CAR ON, GAME, SHIFT, S-ACCE D-A}, byte 1 = {-, -, HISCORE_n,
F-SOUND_n, EX.CP, S-ACCI_n, NON ROAD & POOL SLIP, SLIP ZONE} (dsnd_monacogp.py). Bytes 5-7 = 0 (the master's OSD volume / Game Audio sources are not wired).
"""
import sys
from pathlib import Path

sys.path.insert(0, "/Work/Projects/RodimusCoresMaster_MiSTer/tools")
import dsnd                                                 # noqa: E402

dsnd.set_fs(48660000 / 1014)                                # before any board module imports dsnd
sys.path.insert(0, str(Path(__file__).resolve().parent))
import dsnd_zaxxon                                          # noqa: E402
import dsnd_congo                                           # noqa: E402
import dsnd_turbo                                           # noqa: E402
import dsnd_buckrog                                         # noqa: E402
import dsnd_subroc                                          # noqa: E402
import dsnd_stactics                                        # noqa: E402
import dsnd_monacogp                                        # noqa: E402

BOARDS = {
    # Zaxxon sound (834-0214 IC Board A sheets 11-12): Zaxxon, Zaxxon (Japan) / Jackson, Super Zaxxon, Future Spy
    "zaxxon": dsnd_zaxxon.zaxxon,
    "szaxxon": dsnd_zaxxon.zaxxon,
    "szaxxone": dsnd_zaxxon.zaxxon,
    "futspye": dsnd_zaxxon.zaxxon,
    # Congo Bongo Sound Board 834-5168 sheet 2 drums: Congo Bongo (both stacks), Tip Top
    "congo": dsnd_congo.congo,
    # Turbo Sound Board 834-0123 (D-1 .. D-11): Turbo (all sets)
    "turbo": dsnd_turbo.turbo,
    # Buck Rogers Sound Board 834-5122 (Buck Rogers PDF pages 195-197): Buck Rogers / Zoom 909 (all sets)
    "buckroge": dsnd_buckrog.buckrog,
    "buckrogu": dsnd_buckrog.buckrog,
    # Subroc-3D Sound Board 834-0246 (Subroc3D.pdf pages 2-7): Subroc-3D
    "subroc3d": dsnd_subroc.subroc,
    # Space Tactics Sound Board 116-0009 (spacetactics.pdf pages 55-59)
    "stactics": dsnd_stactics.stactics,
    # Monaco GP Sound Board 96598-P (MonacoGP.pdf p15-21): Monaco GP (both sets)
    "monacogp": dsnd_monacogp.monacogp,
}
CLOCK = {"turbo": dsnd_turbo.CLOCK, "buckroge": dsnd_buckrog.CLOCK, "buckrogu": dsnd_buckrog.CLOCK, "subroc3d": dsnd_subroc.CLOCK,
         "stactics": dsnd_stactics.CLOCK, "monacogp": dsnd_monacogp.CLOCK}                         # clock set per machine (default zaxxon 48.66 MHz)
TICK = 1014


SLOT = 8192                                                 # bytes per engine program (13-bit prog_addr)
ENGINES = 3


def programs(machine):
    """the machine's finished Boards (one per engine), or []"""
    f = BOARDS.get(machine)
    if not f:
        return []
    dsnd.set_fs(CLOCK.get(machine, 48660000) / TICK)
    p = f()
    p = p if isinstance(p, list) else [p]
    assert len(p) <= ENGINES, f"{machine}: {len(p)} programs, {ENGINES} engines"
    return p


def program(machine):
    """MRA index 5 bytes for a machine (engine n's program at n x SLOT), or None"""
    out = b""
    for i, b in enumerate(programs(machine)):
        out += bytes(i * SLOT - len(out)) + b.binary()
    return out or None


if __name__ == "__main__":                                  # dsnd_boards.py [machine out_prefix]: engine n -> <prefix>_<n>.bin
    if len(sys.argv) > 2:
        for i, b in enumerate(programs(sys.argv[1])):
            Path(f"{sys.argv[2]}_{i}.bin").write_bytes(b.binary())
    for m in BOARDS:
        for i, b in enumerate(programs(m)):
            print(f"{m:10s} engine {i}  words {len(b.code):4d}  worst units {b.worst_path():3d}  registers {len(b.regs):3d}")
