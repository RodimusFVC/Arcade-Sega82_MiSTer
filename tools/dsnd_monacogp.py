"""dsnd_monacogp.py - Monaco GP Sound Board 96598-P ("oscillator", MonacoGP.pdf p15-21 = sheets D-1 .. D-7) as three
dsnd_engine programs. Trace, part values and every assumption: Claude/sega82_schematic_facts.md, "Monaco GP Sound Board
96598-P". MAME has no sound for this game (MACHINE_NO_SOUND): there is no reference render.

Sources (rtl/boards/monacogp/monacogp_board.sv, all made by the board from its own logic):
  byte 0: bits 0-3 S-ACCE A-D (speed 0-15), 4 SHIFT (high gear), 5 GAME, 6 MY CAR SOUND ON (game and not in a crash),
          7 MUTE (tilt / power-up one-shot)
  byte 1: bit 0 SLIP ZONE, 1 NON ROAD & POOL SLIP, 2 S-ACCI_n (crash, active low), 3 EX.CP (the logic board's extend
          beep: V2 tone AND Vs/16 AND EX.SIGNAL, an audio square), 4 F-SOUND_n (an other car is being drawn, active low),
          5 HISCORE_n (fanfare start, not used: the tune PROM is not dumped)
The engines run at the Monaco GP clock set (42.95454 MHz / TICK 1014 = 42361.5 Hz).

Voices: engine 0 = S2688 noise, slip zone (D-1), crash / explosion (D-4, two noise band-passes through MC3340s on two
74123 envelopes), gravel (D-4 555 crunch with noise on CONT), extend beep (EX.CP into the mixer); engine 1 = my car
(D-3: speed DAC, lag, three integrator VCOs, diode OR); engine 2 = the other cars (D-6 two VCO banks, D-7 control).
Each engine sends its share of the final mixer (D-4 op66b, R414 22K feedback) through OUT; the board sums the engines.

Models reused from Turbo / Zaxxon (dsnd_turbo / dsnd_zaxxon, HW-checked): integrator + Schmitt + switch VCO (Monaco's
D-3 / D-6 VCOs are the same topology), 74123 one-shot, envelope caps, 555 astable.
Named simplifications (owner to hear): (1) MC3340 gain = 2^(-8.3 (CON - 3.5)) capped at unity (#unverified curve:
~50 dB / V above 3.5 V); (2) D-7's LM339 window network is reduced to a ramp per bank that restarts while F-SOUND
fires (car on screen) and, once the car is gone, lowers the bank's pitch and level (a pass-by); its slope follows the
player's speed (74145 on ACCE B-D); (3) the slip-zone LFO's TRA is taken as a crossfade between the two band-pass
settings (TRA off: 154 Hz, Q 2.35; TRA on: 1.55 kHz, Q 23.6); (4) the speed DAC is linear, ACCE 0 -> 1.5 V,
15 -> 10 V (#unverified: the resistor ladder's weights are partly unreadable); (5) left out: the fanfare / hi-score tune
(74S288 PROM not dumped) and the rescue-car siren (the rescue car is not built on our board), the rear speaker is mixed
into the mono output (DIP SW2).
"""
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import ONE, dt, kexp, rc_to, ne555
from dsnd_turbo import schmitt, clamp, oneshot, vco, rr, w123

S0, S1 = 0, 1
CLOCK = 42954540                                            # monacogp clock set (pll_switch set 3)
RAIL = 4.5                                                  # op-amp swing around 6 V on 12 V
G_MIX = 22e3                                                # final mixer op66b feedback


def mix_w(r):
    """final mixer gain of an input resistor (inverting; the engines send their shares, sign kept)"""
    return -G_MIX / r


def mc3340(b, g, con):
    """MC3340 gain for CON register con -> register g: 2^(-8.3 (CON - 3.5)), capped at unity (named simplification 1)"""
    b.op("LD", con)
    b.op("ADDI", imm=q(-3.5))
    b.op("MULI", imm=q(-8.3))
    b.op("MINI", imm=0)
    b.op("MAXI", imm=q(-20.0))
    b.op("EXP")
    b.op("ST", g)


def out_share(b, terms):
    """OUT = sum of (sound register, mixer weight), muted by byte 0 bit 7, full scale = the mixer's swing"""
    b.op("LD", terms[0][0])
    b.op("MULI", imm=q(terms[0][1]))
    for r, w in terms[1:]:
        b.op("MACI", r, imm=q(w))
    clamp(b)
    dc_block(b, "_o", "out_dc", 0.11)                       # C103 10u output coupling (R413 1K + R406 100R + the amp)
    b.op("BIT", 0, b.src(S0, 7))
    b.op("LDI", imm=0)
    b.op("STF", "_o")
    b.op("LD", "_o")
    b.op("MULI", imm=q(1 / RAIL))
    b.op("OUT")


def tri_or(b, out, names):
    """diode OR of integrator outputs (the highest wins); acc = out"""
    b.op("LD", names[0] + "_v")
    b.op("ST", out)
    for n in names[1:]:
        b.op("LD", n + "_v")
        b.op("CMP", out)
        b.op("STF", out)
    b.op("LD", out)


def dc_block(b, out, reg, tau):
    """series cap into the next stage: acc (input) minus its slow average; acc = out"""
    b.op("ST", "_x")
    b.op("RC", reg, imm=q(kexp(tau)))
    b.op("LD", "_x")
    b.op("SUB", reg)
    b.op("ST", out)


# ------------------------------------------------------------------------------------------------ engine 0
def monacogp_0():
    """engine 0: S2688 noise, slip zone (D-1), crash / explosion + gravel + extend beep (D-4)"""
    b = Board("monacogp_0")
    N = 2
    for n in ("ea_c", "eb_c"):
        b.init(n, 0.0)                                      # envelope caps empty (gates closed)
    b.noise(0, 6.0)                                         # S2688 (as the Zaxxon / Turbo boards)
    b.op("ST", "nz")
    b.op("MULI", imm=q(-51 / 150))                          # op63: R362 51K / R361 150K
    b.op("ST", "nc")

    # ---- crash: S-ACCI_n -> 74123 #61a (R380 47K, C76 4.7u) / #61b (R374 47K, C77 4.7u); Q through 330R + MA150 fills
    # a 10u cap to ~4.3 V, R372 330K / R375 1M bleed it (3.3 s / 10 s); CON = 7.8 - Vcap (op66b / op69, + = 3.9 V)
    oneshot(b, "cr", S1, 2, w123(47e3, 4.7e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "cr_on")
    # ---- gravel: NON ROAD & POOL SLIP -> 74123 #69 (R373 47K, 4.7u) enables the 555
    b.op("BIT", 0, b.src(S1, 1))                            # active high here: retrigger while the bit is set
    b.op("LDI", imm=q(w123(47e3, 4.7e-6)))
    b.op("STF", "gv_t")
    b.op("LD", "gv_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", "gv_t")
    b.op("CMPI", imm=q(dt() / 2))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "gv_on")

    def s0():
        b.op("LD", "cr_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "ea_c", 4.3, 330 * 10e-6 / N, 0.0, 330e3 * 10e-6 / N)
        b.op("MULI", imm=q(-1.0))
        b.op("ADDI", imm=q(7.8))
        b.op("ST", "ea_con")
        mc3340(b, "ea_g", "ea_con")
        # slip-zone LFO (op53c R307 100K / C63 22u relaxation, ~4.8 s): a triangle 0..1 drives TRA
        b.op("LD", "lf_up")
        b.op("CMPI", imm=q(0.5))
        b.op("LDI", imm=q(-2.0 * N / (4.8 * dsnd.FS)))
        b.op("LDIF", imm=q(2.0 * N / (4.8 * dsnd.FS)))
        b.op("ADD", "lf")
        b.op("ST", "lf")
        b.op("CMPI", imm=ONE)
        b.op("LDI", imm=0)
        b.op("STF", "lf_up")
        b.op("LD", "lf")
        b.op("CMPI", imm=0)
        b.op("NOT")
        b.op("LDI", imm=ONE)
        b.op("STF", "lf_up")

    def s1():
        b.op("LD", "cr_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "eb_c", 4.3, 330 * 10e-6 / N, 0.0, 1e6 * 10e-6 / N)
        b.op("MULI", imm=q(-1.0))
        b.op("ADDI", imm=q(7.8))
        b.op("ST", "eb_con")
        mc3340(b, "eb_g", "eb_con")

    rr(b, [s0, s1])

    # ---- explosion audio: (a) MFB R395 4.7K / R396 2.7K / C 0.01u + 0.1u / R391 220K (259 Hz, Q 3.26, -4.3) -> MC3340
    # #65 (env b, 10 s); (b) MFB R388 4.7K / R389 3.2K / 0.047u x 2 / R387 220K (166 Hz, Q 5.4, -23.4) -> MC3340 #71
    # (env a, 3.3 s); op66a: R365 150K / R397 100K into R400 1M
    b.filter2("xa", "nc", 259.0, 1 / 3.26, "bp")
    b.op("MULI", imm=q(-4.3))
    clamp(b)
    b.op("MUL", "eb_g")
    b.op("ST", "xa")
    b.filter2("xb", "nc", 166.0, 1 / 5.4, "bp")
    b.op("MULI", imm=q(-23.4))
    clamp(b)
    b.op("MUL", "ea_g")
    b.op("MULI", imm=q(-1e6 / 100e3))
    b.op("MACI", "xa", imm=q(-1e6 / 150e3))
    clamp(b)
    b.op("ST", "xo")

    # ---- slip zone (D-1): noise -> R345 10K / C65 0.1u -> MFB (TRA off 154 Hz Q 2.35 / TRA on 1.55 kHz Q 23.6, -11)
    # crossfaded by the LFO -> op53b x -3.03 -> 4016 (SLIP ZONE)
    b.op("LD", "nz")
    b.rcfilter("sl_lp", "nz", 10e3, 0.1e-6)
    b.filter2("sla", "sl_lp", 154.0, 1 / 2.35, "bp")
    b.op("ST", "sla")
    b.filter2("slb", "sl_lp", 1550.0, 1 / 23.6, "bp")
    b.op("SUB", "sla")
    b.op("MUL", "lf")
    b.op("ADD", "sla")
    b.op("MULI", imm=q(-11.0 * -3.03))
    clamp(b)
    b.op("ST", "sl")
    b.op("BIT", 1, b.src(S1, 0))
    b.op("LDI", imm=0)
    b.op("STF", "sl")

    # ---- gravel: 555 (5 V; R383 47K, R354 47K, C89 4700p, ~2.2 kHz) with the noise on CONT (C81 33u, op63 R386 10K /
    # R390 68K), reset by 74123 #69; out R405 / R404 10K -> C101 10u
    b.op("LD", "nc")
    b.op("MULI", imm=q(0.15))
    b.op("ADDI", imm=q(5.0 * 2 / 3))
    b.op("MAXI", imm=q(0.5))
    b.op("ST", "gv_cont")
    ne555(b, "u555", "gv_cont", 5.0, 94e3 * 4.7e-9, 47e3 * 4.7e-9)
    b.op("LD", "u555_s")
    b.op("ADDI", imm=q(-0.5))
    b.op("MULI", imm=q(2.5))
    b.op("MUL", "gv_on")
    b.op("ST", "gv")

    # ---- extend beep: EX.CP (7417 open collector, 470R to 5 V) into R402 220K, AC
    b.op("BIT", 0, b.src(S1, 3))
    b.op("LDI", imm=q(-2.5))
    b.op("LDIF", imm=q(2.5))
    b.op("ST", "ex")

    out_share(b, [("xo", mix_w(220e3)), ("sl", mix_w(51e3)), ("gv", mix_w(220e3)), ("ex", mix_w(220e3))])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 1
def monacogp_1():
    """engine 1: my car (D-3)"""
    b = Board("monacogp_1")
    lo, hi = schmitt(51e3, 100e3)
    # speed DAC (named simplification 4) -> lag: R299 33K + MA150 up (1.55 s), R300 150K down (7.05 s) on C62 47u
    b.op("LDLM", 0, b.src(S0, 0), imm=0x0F | (20 << 8))      # ACCE / 16 V
    b.op("MULI", imm=q(16 * 8.5 / 15))
    b.op("ADDI", imm=q(1.5))
    b.op("ST", "_tgt")
    b.op("SUB", "vcv")
    b.op("CMPI", imm=0)
    b.op("LDI", imm=q(kexp(150e3 * 47e-6)))
    b.op("LDIF", imm=q(kexp(33e3 * 47e-6)))
    b.op("ST", "_k")
    b.op("LD", "_tgt")
    b.op("RCM", "vcv", b.r("_k"))
    # VCOs (Schmitt 51K / 100K): (1) R334 150K / R343 68K / C67 6800p + C113 470p, (2) R327 270K / R326 120K / C65
    # 4760p, (3) R318 220K / R317 100K / C61 0.022u
    vco(b, "m1", "vcv", 150e3, 68e3, 7270e-12, lo, hi)
    vco(b, "m2", "vcv", 270e3, 120e3, 4760e-12, lo, hi)
    vco(b, "m3", "vcv", 220e3, 100e3, 0.022e-6, lo, hi)
    tri_or(b, "my_or", ["m1", "m2", "m3"])
    dc_block(b, "my", "my_dc", 22e-6 * 10e3)                # C66 22u into op51 (R308 10K, x -1)
    b.op("MULI", imm=q(-1.0))
    clamp(b)
    b.op("ST", "my")
    b.op("BIT", 1, b.src(S0, 6))                            # 4016 #54: MY CAR SOUND ON
    b.op("LDI", imm=0)
    b.op("STF", "my")
    out_share(b, [("my", mix_w(100e3))])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 2
def monacogp_2():
    """engine 2: other cars (D-6 VCO banks, D-7 control: named simplification 2)"""
    b = Board("monacogp_2")
    lo, hi = schmitt(51e3, 100e3)
    N = 4
    b.init("ramp", 4.5)                                     # no car yet: the ramp has run out
    # F-SOUND_n -> 7400 #55 -> 74123 #59a / #59b (R229 / R331 10K, C75 / C85 2.2u): retriggered while a car is drawn
    oneshot(b, "fs", S1, 4, w123(10e3, 2.2e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "fs_on")

    def s0():
        # ramp (TL081 op12: R126 33K, C28 + C29 22u x 2 = 11u), held at 0 by TR12 while fs_on; slope = player speed
        # (74145 taps on ACCE B-D: 1 / 8 .. 8 / 8 of 2 V across 33K)
        b.op("LDLM", 0, b.src(S0, 1), imm=0x07 | (16 << 8))
        b.op("MULI", imm=q(256 * 2.0 / 8 * N / (33e3 * 11e-6 * dsnd.FS)))
        b.op("ADDI", imm=q(2.0 / 8 * N / (33e3 * 11e-6 * dsnd.FS)))
        b.op("ADD", "ramp")
        b.op("MINI", imm=q(4.5))
        b.op("ST", "ramp")
        b.op("LD", "fs_on")
        b.op("CMPI", imm=q(0.5))
        b.op("LDI", imm=0)
        b.op("STF", "ramp")
        # CAR CON NO1 / NO2: 6 V while the car is near, falling 30 % / 40 % over the ramp (pass-by)
        b.op("LD", "ramp")
        b.op("MULI", imm=q(-6.0 * 0.30 / 4.5))
        b.op("ADDI", imm=q(6.0))
        b.op("ST", "cc1")
        b.op("LD", "ramp")
        b.op("MULI", imm=q(-5.4 * 0.40 / 4.5))
        b.op("ADDI", imm=q(5.4))
        b.op("ST", "cc2")
        # front level: MC3340 #20 / #36 CON rising with the ramp (fade out over ~ the ramp)
        b.op("LD", "ramp")
        b.op("MULI", imm=q(1.0 / 4.5 * 1.2))
        b.op("ADDI", imm=q(3.5))
        b.op("ST", "lv_con")
        mc3340(b, "lv", "lv_con")

    def s1():
        pass

    rr(b, [s0, s1, s1, s1])
    # bank NO1: R103 150K / 68K / C21 6800p + 470p, R95 270K / 120K / C19 4700p, R87 220K / 100K / C17 0.022u
    vco(b, "a1", "cc1", 150e3, 68e3, 7270e-12, lo, hi)
    vco(b, "a2", "cc1", 270e3, 120e3, 4700e-12, lo, hi)
    vco(b, "a3", "cc1", 220e3, 100e3, 0.022e-6, lo, hi)
    tri_or(b, "o1", ["a1", "a2", "a3"])
    dc_block(b, "o1", "o1_dc", 22e-6 * 10e3)
    # bank NO2: R75 150K / C20 6800p, R67 270K / C18 4700p, R59 220K / C16 0.022u
    vco(b, "b1", "cc2", 150e3, 68e3, 7270e-12, lo, hi)
    vco(b, "b2", "cc2", 270e3, 120e3, 4700e-12, lo, hi)
    vco(b, "b3", "cc2", 220e3, 100e3, 0.022e-6, lo, hi)
    tri_or(b, "o2", ["b1", "b2", "b3"])
    dc_block(b, "o2", "o2_dc", 22e-6 * 10e3)
    b.op("ADD", "o1")
    b.op("MUL", "lv")
    b.op("MULI", imm=q(33e3 / 10e3 * 0.5))                  # op32: R226 33K / R207 10K, the two banks into one node
    clamp(b)
    b.op("ST", "oc")
    out_share(b, [("oc", mix_w(82e3))])
    return b.finish()


def monacogp():
    """three engines at the Monaco GP clock set"""
    return [monacogp_0(), monacogp_1(), monacogp_2()]
