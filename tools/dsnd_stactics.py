"""dsnd_stactics.py - Space Tactics Sound Board 116-0009 (spacetactics.pdf pages 55-59 = sheets J, K, L, M, N) as three
dsnd_engine programs, mono. Facts and part values: Claude/sega82_schematic_facts.md, "Space Tactics" (sound sections).

Sources (board): byte 0 = the sound board's latch lines (LS259 IC58 6010-6017 through the logic board's 7416s: line =
NOT the latch bit, low = active): bit 0 /MUTE, 1 /INV DISTANCE A, 2 /INV DISTANCE B, 3 /UFO, 4 /INVADER, 5 /EMERGENCY,
6 /ROCKET, 7 /SOUND ON. Byte 1 = the 74154 IC43 write strobes (low for the write; the dispatcher stretches them): bit
0 /BOMB (60A0), 1 /EXPLOSION (60B0), 2 /UFO HIT (60C0), 3 /INV HIT (60D0), 4 /CHARACTER SOUND (60E0), 5 /PLAYER SHOT
SOUND (level, sheet I: low while the beam ROM's D7 is set in the beam's first half, motor on). Clock set 2 (46.40544
MHz / TICK 1014 = 45765 Hz).

Engine 0 = noise voices (EXPLOSION, ROCKET, BOMB) -> OUT; engine 1 = WARNING (EMERGENCY), CHARACTER, UFO HIT -> OUT;
engine 2 = the BBD MIX AMP voices (INVADER, UFO, INV HIT, MY SHOT) + the MN3005 input filters (IC4) -> OUTR = the BBD
send. The board (stactics_board.sv) runs the bucket-brigade delay (feedback, output filter) and the MUTE / SOUND ON
shunts, and adds the echo to the front sum. OUT = (UPPER + LOWER speaker) / 2 (mono).

Values are volts around the 6 V op-amp reference (logic / timing nodes: absolute volts).
Assumptions (named, see the facts note): C88 (555 IC26) = 1u, C100 (74123 IC29b) = 1u, C43 = C45 (.068u); C79 =
4.7u ("4u"), C80 = 1.5u (".5u": with .5u the TR13 pulse cannot open TR15); the mix trimmers VR1-VR13 set for balance (TRIM below, not measured); the two VCO + trimmers (R172, the UFO HIT
VCO's) at 51K (symmetric triangle: below ~34K the VCOs stop); the 94560 noise = +-6 V (as Subroc's MM5837); the 6 / 9 / 5 front inputs (WARNING / BOMB /
CHARACTER, which is which not drawn) all at 22K + the same trimmer. SN76477 IC13 as the measured formulas of the pool's
sn76477 (SLF 365 Hz at R85 12K / C54 6800p); its VCO (R87 47K, C55 1000p, pin 16 at 0.4-1.9 V) runs at 16-72 kHz, so
its AND with the SLF reaches the speaker (C103 / IC4 filters) as its 50 % duty: INVADER = the SLF square at half
level, and the INV DISTANCE LFOs (IC14 / IC15 220u / 2.2u VCOs, IC10) that move pin 16 are not audible (not built).
"""
import math
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import ONE, dt, kexp, rc_to, ne555
from dsnd_turbo import w123, schmitt, clamp, gain, apply, oneshot, vco, vco_k, osc, rr
from dsnd_subroc import env_midpoint, flag

L, S = 0, 1
CLOCK = 46405440
NOISE_V = 6.0                                               # 94560 IC12 (assumed, as Subroc's MM5837)
NOISE_A = -51 / 330                                         # IC9a: R63 51K / R61 330K (|| C101 1000p: 3.1 kHz)
# Mix trimmers (factory-set, positions not recorded): chosen for balance, not measured. All at mid travel (100K) left
# the BBD voices (heard only through the echo, x 0.1 at VR13 mid) 20-30 dB under EXPLOSION and the 3.4 kHz shot
# inaudible. Ohms of the 200K (VR12: 500K) trimmer in series with each input; edit after listening (VR13 = the board's
# ECHO_G, stactics_board.sv: 0.96 x 22K / (5.1K + VR13) x 0.5 x SCALE / SEND_SCALE in Q15).
TRIM = dict(VR4=100e3, VR1=100e3,                           # EXPLOSION front / left back (+ 5.1K into 22K)
            VR3=20e3,                                       # UFO HIT front (+ 5.1K)
            VR_FRONT22=20e3,                                # WARNING / BOMB / CHARACTER (inputs 6 / 9 / 5, + 22K)
            VR10=50e3,                                      # ROCKET left back (+ 5.1K)
            VR6=0.0, VR9=0.0, VR11=100e3, VR7=150e3,        # BBD mix: MY SHOT, INV HIT, UFO, INVADER (+ 22K into 100K)
            VR13=20e3)                                      # BBD return into the front mix (+ 5.1K): RTL ECHO_G
G_X_F = -22e3 / (5.1e3 + TRIM["VR4"])
G_X_B = -22e3 / (5.1e3 + TRIM["VR1"])
G_UH = -22e3 / (5.1e3 + TRIM["VR3"])
G_F22 = -22e3 / (22e3 + TRIM["VR_FRONT22"])
G_RK = -22e3 / (5.1e3 + TRIM["VR10"])
G_MS, G_IH, G_UF, G_IV = (-100e3 / (22e3 + TRIM[k]) for k in ("VR6", "VR9", "VR11", "VR7"))
SCALE = 1 / 2.5                                             # volts at the speaker outputs -> full scale
SEND_SCALE = 1 / 8                                          # BBD input (OUTR): headroom for the IC4 filters' peaking
C88 = 1e-6                                                  # assumed (not printed)
C100 = 1e-6                                                 # assumed (not printed)
LO, HI = schmitt(51e3, 100e3)                               # every VCO's Schmitt: 51K from 6 V, 100K feedback


def cs555(b, name, rate, con, tau_dis):
    """556 half whose timing cap charges from a transistor current source (rate = register, V / sample) through Ra /
    DIS / Rb and empties through Rb (tau_dis); thresholds CON / 2 .. CON (con = register). name_s = output high (state);
    name_o = the part of this sample the output was high (edge time interpolated: the 3-7 kHz pulse trains with 1-2
    sample low pulses otherwise fold their harmonics into the audio band)"""
    b.op("LD", name + "_v")
    b.op("ST", "_vo")
    b.op("MULI", imm=q(1.0 - kexp(tau_dis)))
    b.op("ST", "_d")
    b.op("LD", name + "_v")
    b.op("ADD", rate)
    b.op("ST", "_c")
    b.op("LD", name + "_s")
    b.op("CMPI", imm=q(0.5))
    b.op("LD", "_d")
    b.op("LDF", "_c")
    b.op("ST", name + "_v")
    # high part: charging (CON - Vold) / rate, discharging (CON / 2 - Vnew) / (Vold - Vnew), clamped to 0 .. 1
    b.op("LD", con)
    b.op("MULI", imm=q(0.5))
    b.op("SUB", name + "_v")
    b.op("ST", "_n0")
    b.op("LD", "_vo")
    b.op("SUB", name + "_v")
    b.op("ST", "_e0")
    b.op("LD", con)
    b.op("SUB", "_vo")
    b.op("ST", "_n1")
    b.op("LD", name + "_s")
    b.op("CMPI", imm=q(0.5))
    b.op("LD", "_e0")
    b.op("LDF", rate)
    b.op("MAXI", imm=q(1e-4))
    b.op("RCP")
    b.op("ST", "_e0")
    b.op("LD", "_n0")
    b.op("LDF", "_n1")
    b.op("MUL", "_e0")
    b.op("MAXI", imm=0)
    b.op("MINI", imm=ONE)
    b.op("ST", name + "_o")
    b.op("LD", name + "_v")
    b.op("SUB", con)
    b.op("CMPI", imm=0)
    b.op("LDI", imm=0)
    b.op("STF", name + "_s")
    b.op("LD", con)
    b.op("MULI", imm=q(0.5))
    b.op("SUB", name + "_v")
    b.op("CMPI", imm=0)
    b.op("LDI", imm=ONE)
    b.op("STF", name + "_s")


def tr_rate(b, out, vb_reg, r_top, r_base, r_e, cap, extra=0.0):
    """PNP current source (A844): base = r_top (1K) from 12 V / r_base from an op-amp output vb_reg; emitter r_e from 12
    V: I = ((12 - Vb_drive) r_top / (r_top + r_base) - 0.6) / r_e, >= 0 (+ extra amps) -> out = I dt / cap"""
    k = r_top / (r_top + r_base)
    b.op("LD", vb_reg)
    b.op("MULI", imm=q(-k))
    b.op("ADDI", imm=q(12.0 * k - 0.6))
    b.op("MAXI", imm=0)
    b.op("MULI", imm=q(dt() / (r_e * cap)))
    if extra:
        b.op("ADDI", imm=q(extra * dt() / cap))
    b.op("ST", out)


def hp(b, out, inp, tau):
    """coupling cap: out = inp - its tau low-pass"""
    b.op("LD", inp)
    b.op("RC", out + "_dc", imm=q(kexp(tau)))
    b.op("LD", inp)
    b.op("SUB", out + "_dc")
    b.op("ST", out)


def gate(b, reg, byte, bit):
    """4016 output switch on while the line is low: reg = 0 while it is high"""
    b.op("BIT", 0, b.src(byte, bit))
    b.op("LDI", imm=0)
    b.op("STF", reg)


def noise_a(b, n):
    b.noise(n, NOISE_V)
    b.op("RC", "na_f", imm=q(kexp(51e3 * 1e-9)))
    b.op("MULI", imm=q(NOISE_A))
    b.op("ST", "na")


# ------------------------------------------------------------------------------------------------ engine 0
def stactics_0():
    """engine 0: NOISE A, EXPLOSION (sheet N, both mixes), ROCKET (sheet N, left back), BOMB (sheet L, front)"""
    b = Board("stactics_0")
    N = 3
    for n in ("x1_c", "x2_c", "bm_c"):
        b.init(n, 5.0)
    noise_a(b, 0)

    # EXPLOSION: 74123 IC29a (R21x 47K, C87 2.2u) Q -> 7416 IC30 -> D2 + R60 470R empty C34 2.2u (R59 / R58 1M from 5 V,
    # CON = the tap) and D1 + R57 470R empty C33 2.2u (R56 / R55 560K)
    oneshot(b, "xo", S, 1, w123(47e3, 2.2e-6))
    flag(b, "xo_on")
    # BOMB: 74123 IC29b (R267 47K, C100) /Q + R226 1K + D13 + R66 470R empty C47 2.2u (R80 / R79 220K)
    oneshot(b, "bo", S, 0, w123(47e3, C100))
    flag(b, "bo_on")
    rr(b, [lambda: env_midpoint(b, "x1", "xo_on", 0.7, 470 * 2.2e-6, 2e6 * 2.2e-6, N),
           lambda: env_midpoint(b, "x2", "xo_on", 0.7, 470 * 2.2e-6, 1.12e6 * 2.2e-6, N),
           lambda: env_midpoint(b, "bm", "bo_on", 0.7, 470 * 2.2e-6, 440e3 * 2.2e-6, N)])

    # band 1: Sallen-Key R62 / R51 15K, C31 / C3x 0.1u, K 2.5 (R50 150K / R49 100K: 106 Hz, Q 2) -> IC2a -> C5 -> IC1a
    # x -(R9 100K / R11 10K); band 2: Sallen-Key 15K / 15K, C40 / C3x .01u, K 1.51 (R65 51K / R66 100K: 1.06 kHz, Q
    # 0.67) -> IC2b -> C7 -> IC1a x -(R9 / R10 51K)
    b.filter2("x1f", "na", 1 / (2 * math.pi * 15e3 * 0.1e-6), 0.5)
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("ST", "x1f")
    apply(b, "x1o", "x1f", "x1_g")
    b.filter2("x2f", "na", 1 / (2 * math.pi * 15e3 * 0.01e-6), 3 - 1.51)
    b.op("MULI", imm=q(1.51))
    clamp(b)
    b.op("ST", "x2f")
    apply(b, "x2o", "x2f", "x2_g")
    b.op("MULI", imm=q(-100 / 51))
    b.op("MACI", "x1o", imm=q(-10.0))
    clamp(b)
    b.op("ST", "xm")                                        # -> C102 front (VR4), C4 left back (VR1)

    # ROCKET: NOISE A -> C32 -> R52 13K / C37 0.1u -> R53 100K -> IC8 x -(R54 1M) -> 4016 IC17 (/ROCKET) -> R154 / R153
    # 22K -> C67 -> left back (VR10)
    b.op("LD", "na")
    b.op("RC", "rk_f", imm=q(kexp(13e3 * 100e3 / 113e3 * 0.1e-6)))
    b.op("MULI", imm=q(-10 * 100 / 113))
    clamp(b)
    b.op("MULI", imm=q(0.5))
    b.op("ST", "rk")
    gate(b, "rk", L, 6)

    # BOMB audio: NOISE A ("Y") -> Sallen-Key R70 / R72 15K, C43 / C45 .068u, K 2.5 (R71 150K / R67 100K: 156 Hz, Q 2)
    # -> C42 -> IC3 -> C9 -> front
    b.filter2("bmf", "na", 1 / (2 * math.pi * 15e3 * 0.068e-6), 0.5)
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("ST", "bmf")
    apply(b, "bmo", "bmf", "bm_g")

    # UPPER = xm (VR4) + BOMB; LOWER = xm (VR1) + ROCKET (VR10); mono = (UPPER + LOWER) / 2
    b.op("LD", "xm")
    b.op("MULI", imm=q((G_X_F + G_X_B) * 0.5 * SCALE))
    b.op("MACI", "bmo", imm=q(G_F22 * 0.5 * SCALE))
    b.op("MACI", "rk", imm=q(G_RK * 0.5 * SCALE))
    b.op("OUT")
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 1
def stactics_1():
    """engine 1: WARNING (EMERGENCY, sheet L), CHARACTER (sheet N), UFO HIT (sheet J); all front"""
    b = Board("stactics_1")
    N = 4
    for n, v in (("w22", 6.0), ("uh_c", 5.0), ("c61", 10.5)):
        b.init(n, v)

    oneshot(b, "uh", S, 2, w123(47e3, 6.8e-6))              # UFO HIT: 74123 IC24a (R217 47K, C81 6.8u)
    flag(b, "uh_on")
    oneshot(b, "ch", S, 4, 1.1 * 22e3 * 1e-6)               # CHARACTER: 556 IC25a one-shot (R244 22K, C82 1u)
    flag(b, "ch_on")

    def s0():
        # 555 IC26 (5 V; R229 1M + R230 100K, C88) -> 7416 IC30: its output low (7416 off) turns TR12 on = IC22a reset
        ne555(b, "u26", 5.0 * 2 / 3, 5.0, 1.1e6 * C88 / N, 100e3 * C88 / N)
        # IC22a: R211 470K from 12 V into 6 V, C77 2.2u: falls 5.8 V / s; TR12 + R201 15K return it to 6 V
        b.op("LD", "w22")
        b.op("ADDI", imm=q(-6.0 / 470e3 / 2.2e-6 * dt() * N))
        b.op("MAXI", imm=q(0.05))
        b.op("ST", "_r")
        b.op("LD", "w22")
        b.op("MULI", imm=q(1 - kexp(15e3 * 2.2e-6 / N)))
        b.op("ADDI", imm=q(6.0 * kexp(15e3 * 2.2e-6 / N)))
        b.op("ST", "_x")
        b.op("LD", "u26_s")
        b.op("CMPI", imm=q(0.5))
        b.op("LD", "_x")
        b.op("LDF", "_r")
        b.op("ST", "w22")
        # IC22b: x -(R203 8.2K / R204 22K) around the + divider (51K / 10K twice: 1.97 V) = the IC20 VCO input
        b.op("MULI", imm=q(-8.2 / 22))
        b.op("ADDI", imm=q(1.97 * (1 + 8.2 / 22)))
        b.op("MAXI", imm=0)
        b.op("ST", "w_in")

    def s1():                                               # UFO HIT envelope: TR7 + R152 2.7K empty C68 3.3u; R68 + R69
        env_midpoint(b, "uh", "uh_on", 0.1, 2.7e3 * 3.3e-6, 940e3 * 3.3e-6, N)   # 470K refill from 5 V

    def s2():                                               # TR4: MA150 + R131 470R pull C61 4.7u to 4.44 V; R120 220K
        b.op("LD", "uh_on")                                 # refills it from 12 V (IC15b follower, 10.5 V top)
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "c61", 4.44, 1.5e3 * 4.7e-6 / N, 12.0, 220e3 * 4.7e-6 / N)
        b.op("MINI", imm=q(10.5))
        b.op("ST", "v61")
        # LFO IC14: 12 V into R104 1M / R105 R106 51K / R107 470K, C58 0.1u (9 Hz triangle)
        r, f = vco_k(12.0, 1e6, 470e3, 0.1e-6, N)
        osc(b, "lf", r, f, LO, HI)
        # IC15a: 6 V - R117 51K x ((LFO - 6) / R118 100K + (C61 - 6) / R119 51K)
        b.op("LD", "lf_v")
        b.op("MULI", imm=q(-0.51))
        b.op("MACI", "v61", imm=q(-1.0))
        b.op("ADDI", imm=q(6.0 + 0.51 * 6.0 + 6.0))
        b.op("MAXI", imm=0)
        b.op("MINI", imm=q(10.5))
        b.op("ST", "u_in")

    rr(b, [s0, s1, s2, lambda: None])

    # WARNING: VCO IC21 (6 V; R185 30K, R186 / R187 51K, R184 15K, C75 6800p: 2.1 kHz) -> R170 820K into the IC20 VCO's
    # integrator (R171 30K, R173 51K / R172 51K, R1x0 15K, C71 4700p: 500 Hz / V) -> C73 -> 4016 IC17 (/EMERGENCY)
    r, f = vco_k(6.0, 30e3, 15e3, 6800e-12)
    osc(b, "w21", r, f, LO, HI)
    kr, kf = vco_k(1.0, 30e3, 15e3, 4700e-12)
    kfm = dt() / (820e3 * 4700e-12)
    b.op("LD", "w_in")                                      # FM current (V21 - Vin / 2) / R170: both slopes down
    b.op("MULI", imm=q(-0.5))
    b.op("ADD", "w21_v")
    b.op("MULI", imm=q(kfm))
    b.op("ST", "_fm")
    b.op("LD", "w_in")
    b.op("MULI", imm=q(kr))
    b.op("SUB", "_fm")
    b.op("ST", "wv_rise")
    b.op("LD", "w_in")
    b.op("MULI", imm=q(kf))
    b.op("SUB", "_fm")
    b.op("ST", "wv_fall")
    osc(b, "wv", "wv_rise", "wv_fall", LO, HI)
    hp(b, "wo", "wv_v", 2.2e-6 * 5e3)
    gate(b, "wo", L, 5)

    # CHARACTER: 556 IC25b (5 V; R222 47K, R223 22K, C95 .01u: 1.58 kHz) -> C93 -> 4016 IC18 (on during IC25a's 24 ms)
    ne555(b, "u25", 5.0 * 2 / 3, 5.0, 69e3 * 0.01e-6, 22e3 * 0.01e-6)
    b.op("LD", "u25_s")
    b.op("ADDI", imm=q(-0.759))
    b.op("MULI", imm=q(4.3))
    b.op("MUL", "ch_on")
    b.op("ST", "cho")

    # UFO HIT audio: VCO (R134 30K, R135 51K / 51K, R14x 15K, C63 6800p: 345 Hz / V) on IC15a -> R140 10K / R145 5.1K ->
    # C64 -> MB4391 IC11 -> C48 -> front "1" (VR3)
    vco(b, "uv", "u_in", 30e3, 15e3, 6800e-12, LO, HI)
    b.op("LD", "uv_v")
    b.op("ADDI", imm=q(-(LO + HI) / 2))
    b.op("MULI", imm=q(5.1 / 15.1))
    b.op("ST", "_x")
    apply(b, "uho", "_x", "uh_g")

    b.op("LD", "uho")
    b.op("MULI", imm=q(G_UH * 0.5 * SCALE))
    b.op("MACI", "wo", imm=q(G_F22 * 0.5 * SCALE))
    b.op("MACI", "cho", imm=q(G_F22 * 0.5 * SCALE))
    b.op("OUT")
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 2
R_SEL = (82e3, 120e3, 180e3, 270e3)                         # 74145 IC23 / IC27 outputs 0-3 (R212-R215 / R251-R254)


def sel4_k(b, out, tau_of):
    """k = kexp(tau_of(R)) for the 74145 output selected by {/INV DISTANCE B, /INV DISTANCE A} (B / A inputs)"""
    ks = [q(kexp(tau_of(r))) for r in R_SEL]
    for j, (k0, k1) in enumerate(((ks[0], ks[1]), (ks[2], ks[3]))):
        b.op("BIT", 0, b.src(L, 1))
        b.op("LDI", imm=k0)
        b.op("LDIF", imm=k1)
        b.op("ST", f"_s{j}")
    b.op("BIT", 0, b.src(L, 2))
    b.op("LD", "_s0")
    b.op("LDF", "_s1")
    b.op("ST", out)


def stactics_2():
    """engine 2: INVADER (sheet J), UFO (K), INV HIT (K), MY SHOT (K) -> BBD MIX AMP -> IC4 filters -> OUTR"""
    b = Board("stactics_2")
    N = 5
    for n, v in (("v16", 6.0), ("c92", 10.5), ("u32_v", 4.0), ("ms_con", 8.0)):
        b.init(n, v)
    noise_a(b, 2)

    oneshot(b, "ihg", S, 3, w123(47e3, 4.7e-6))             # INV HIT: 74123 IC24b (R220 47K, C79) -> TR8 -> IC17 gate
    flag(b, "ihg_on")
    oneshot(b, "ihd", S, 3, w123(47e3, 1.5e-6))             # 74123 IC28a (R216 47K, C80) -> TR13 empties C92
    flag(b, "ihd_on")
    # MY SHOT: 74123 IC28b (R262 47K, C98 1.5u), retriggered while /PLAYER SHOT SOUND is low (the beam ROM's D7 toggles
    # with the LED scan): Q + R263 330R + D12 / D14 fill C78 / C76
    b.op("BIT", 1, b.src(S, 5))
    b.op("LDI", imm=q(w123(47e3, 1.5e-6)))
    b.op("STF", "ms_t")
    b.op("LD", "ms_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", "ms_t")
    b.op("CMPI", imm=q(dt() / 2))
    flag(b, "ms_on")

    def s0():
        # INVADER CON: IC16a integrator (R143 470K from 12 V, 6 V ref, C62 22u: 0.58 V / s down) held at 6 V by TR6 (R132
        # 100R) while /INVADER is high -> R129 51K / R126 18K + the 4.7K / 2.2K pairs (3.83 V) -> IC16b follower
        b.op("LD", "v16")
        b.op("ADDI", imm=q(-6.0 / 470e3 / 22e-6 * dt() * N))
        b.op("MAXI", imm=q(0.02))
        b.op("ST", "_r")
        b.op("BIT", 0, b.src(L, 4))
        b.op("LDI", imm=q(6.0))
        b.op("STF", "_r")
        b.op("LD", "_r")
        b.op("ST", "v16")
        b.op("MULI", imm=q(0.269))
        b.op("ADDI", imm=q(2.80))
        b.op("ST", "_con")
        gain(b, "iv_g", "_con")

    def s1():
        # UFO LFO: 556 IC32a (12 V; R241 10K + R242 51K, C94 2.2u: 5.8 Hz) -> IC33 followers = IC32b / IC31b CON
        ne555(b, "u32", 8.0, 12.0, 61e3 * 2.2e-6 / N, 51e3 * 2.2e-6 / N)
        # C96 (47u x 2 + 22u): R248 470K from 12 V, D5 to the R250 1K / R204 470R tap (4.44 V); 7416 IC34 + R249 470R
        # empty it while /UFO is high -> IC33a follower -> R247 12K / R246 1K -> TR14 (R245 470R) -> C93 .022u
        b.op("BIT", 0, b.src(L, 3))
        rc_to(b, "c96", 0.0, 470 * 116e-6 / N, 12.0, 470e3 * 116e-6 / N)
        b.op("MINI", imm=q(4.44))
        b.op("ST", "c96")
        tr_rate(b, "uf_rate", "c96", 1e3, 12e3, 470, 0.022e-6)

    def s2():
        # INV HIT: C92 15u (R179 22K from 12 V, TR13 + R183 470R) -> IC20 follower -> R178 15K / R234 1K -> TR15 (R235
        # 470R) -> C90 .022u
        b.op("LD", "ihd_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "c92", 0.1, 470 * 15e-6 / N, 12.0, 22e3 * 15e-6 / N)
        b.op("MINI", imm=q(10.5))
        b.op("ST", "v92")
        tr_rate(b, "ih_rate", "v92", 1e3, 15e3, 470, 0.022e-6)

    def s3():
        # MY SHOT pitch: C76 2.2u (D14 fill, 74145 IC27 resistor empties) -> IC21b follower -> IC21a 12 - 3 V (R193 30K /
        # R197 10K, + = 3 V) -> R194 10K / R181 1K -> TR10 (R182 470R) || R229 27K -> C87 .047u
        sel4_k(b, "_kd", lambda r: r * 2.2e-6 / N)
        b.op("LD", "ms_on")
        b.op("CMPI", imm=q(0.5))
        b.op("LD", "_kd")
        b.op("LDIF", imm=q(kexp(330 * 2.2e-6 / N)))
        b.op("ST", "_k")
        b.op("LDI", imm=0)
        b.op("LDIF", imm=q(4.4))
        b.op("RCM", "c76", b.r("_k"))
        b.op("MULI", imm=q(-3.0))
        b.op("ADDI", imm=q(12.0))
        b.op("MAXI", imm=0)
        b.op("MINI", imm=q(10.5))
        b.op("ST", "_vo")
        tr_rate(b, "ms_rate", "_vo", 1e3, 10e3, 470, 0.047e-6, extra=(12.0 - 6.0) / 27.47e3)

    def s4():
        # MY SHOT volume: C78 10u (D12 fill, 74145 IC23 resistor empties) -> IC22a -> IC22b 6 - V (R205 / R207 33K, + =
        # 3 V) = MB4391 IC11 CON
        sel4_k(b, "_kd", lambda r: r * 10e-6 / N)
        b.op("LD", "ms_on")
        b.op("CMPI", imm=q(0.5))
        b.op("LD", "_kd")
        b.op("LDIF", imm=q(kexp(330 * 10e-6 / N)))
        b.op("ST", "_k")
        b.op("LDI", imm=0)
        b.op("LDIF", imm=q(4.4))
        b.op("RCM", "c78", b.r("_k"))
        b.op("MULI", imm=q(-1.0))
        b.op("ADDI", imm=q(6.0))
        b.op("ST", "_con")
        gain(b, "ms_g", "_con")

    rr(b, [s0, s1, s2, s3, s4])

    # INVADER audio: SN76477 IC13 SLF (R85 12K, C54 6800p) AND VCO (>= 16 kHz: its 50 % duty) at pin 13 (R90 / R41 47K:
    # 0.715 / 3.51 V) -> R88 1K / R89 3.3K / C103 .047u -> C56 -> MB4391 IC3 -> C11
    rng = 2.37 - 0.33
    up = rng / (0.5885 * 12e3 * 6800e-12 + 0.001300) * dt()
    dn = rng / (0.5413 * 12e3 * 6800e-12 + 0.001343) * dt()
    osc(b, "slf", up, -dn, 0.33, 2.37)
    pk = (3.51 - 0.715) / 4 * 3.3 / 4.3                     # half the swing (VCO duty 0.5), half of that = AC peak
    b.op("LD", "slf_up")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=q(pk))                                  # SLF flip-flop high = discharging = the AND can be high
    b.op("LDIF", imm=q(-pk))
    b.op("RC", "ivf", imm=q(kexp(1e3 * 3.3e3 / 4.3e3 * 0.047e-6)))
    b.op("ST", "_x")
    apply(b, "ivo", "_x", "iv_g")

    # UFO audio: 556 IC32b (TR14 current, R240 2.2K / C93 .022u discharge) OUT -> IC33d -> C95 -> 4016 IC17 (/UFO) ->
    # R161 / R160 22K -> C69
    cs555(b, "uf", "uf_rate", "u32_v", 2.2e3 * 0.022e-6)
    b.op("LD", "uf_o")
    b.op("MULI", imm=q(10.5))
    b.op("ST", "_x")
    hp(b, "ufo", "_x", 2.2e-6 * 11e3)
    gate(b, "ufo", L, 3)

    # INV HIT audio: 556 IC31b (TR15 current, R233 2.2K / C90 .022u, CON = the UFO LFO) cap -> IC20 follower -> C74 ->
    # 4016 IC17 (IC24b's 63 ms) -> R148 22K / R149 / R150 10K -> C66
    cs555(b, "ih", "ih_rate", "u32_v", 2.2e3 * 0.022e-6)
    hp(b, "iho", "ih_v", 2.2e-6 * 10.5e3)
    b.op("MUL", "ihg_on")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "iho")

    # MY SHOT audio: NOISE A -> R74 330K -> IC10 x -0.303 -> C45 10u -> 556 IC31a CON (8 V); TR10 current, R232 2.7K /
    # C87 .047u; OUT -> R237 22K / R238 1K -> C91 -> MB4391 IC11 -> C50
    b.op("LD", "na")
    b.op("MULI", imm=q(-100 / 330))
    b.op("ADDI", imm=q(8.0))
    b.op("ST", "ms_con")
    cs555(b, "ms", "ms_rate", "ms_con", 2.7e3 * 0.047e-6)
    b.op("LD", "ms_o")
    b.op("MULI", imm=q(10.5 * 1 / 23))
    b.op("ST", "_x")
    hp(b, "_x", "_x", 2.2e-6 * 1e3 * 10)
    apply(b, "mso", "_x", "ms_g")

    # BBD MIX AMP IC1 (R12 100K; VR6 / VR9 / VR11 / VR7 + 22K) -> C3 -> IC4a MFB (R21 / R22 120K, R23 43K, C15 3300p, C14
    # 220p: 2.6 kHz, Q 1.35, x -1) -> R27 56K / C18 3300p -> IC4b MFB (R28 56K, R29 120K, R30 33K, C19 3300p, C16 220p:
    # 3.0 kHz, Q 1.29, x -1.07) -> MN3005 IC6 input = OUTR (the board's delay line)
    b.op("LD", "ivo")
    b.op("MULI", imm=q(G_IV))
    for r, g in (("ufo", G_UF), ("iho", G_IH), ("mso", G_MS)):
        b.op("MACI", r, imm=q(g))
    clamp(b)
    b.op("ST", "bbd")
    b.filter2("f4a", "bbd", 2600.0, 1 / 1.35)
    b.filter2("f4b", "f4a", 2968.0, 1 / 1.29)
    b.op("RC", "f4c", imm=q(kexp(28e3 * 3300e-12)))
    b.op("MULI", imm=q(1.07))
    clamp(b)
    b.op("MULI", imm=q(SEND_SCALE))
    b.op("OUTR")
    return b.finish()


def stactics():
    """three engines at clock set 2"""
    return [stactics_0(), stactics_1(), stactics_2()]
