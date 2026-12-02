"""dsnd_buckrog.py - Buck Rogers Sound Board 834-5122 (Buck Rogers PDF pages 195-197, sheets 1-3) as three dsnd_engine
programs. Facts, part values and the trace: Claude/sega82_schematic_facts.md, "Buck Rogers Sound Board 834-5122".

Sources (board, tools/dsnd_boards.py): byte 0 / 1 = 8255 #1 ports A / B (PA0-3 data, PA4 HIT DIS clock, PA5 ACC clock,
PA6 /ALARM0, PA7 /ALARM1; PB0 /ALARM2, PB1 /ALARM3, PB2 /FIRE, PB3 /EXP, PB4 /HIT, PB5 /REBOUND, PB6 SHIP ON, PB7
GAME ON); byte 2 = the two 14175 latches (IC6 ACC0-3 = bits 0-3, IC2 HIT DIS0-2 = bits 4-6), clocked by the board on
the PA5 / PA4 rising edges. The engines run at the turbo clock set (39.936 MHz / TICK 1014).

Values are volts around the 6 V op-amp reference (logic-level nodes: absolute volts). Every channel ends in its MIX
line; the mixer (sheet 1) is a passive node of 10K inputs (HIT 5.1K) into R138 200K / IC28 100K: each engine sends
its share of that mix, the board sums the engines. GAME ON low (7417 IC5 on the LA4460) mutes; the IC26 / C58 power-on
mute (470K / 4.7u to 6 V, 1.53 s) starts at reset (state memory cleared).

Models from dsnd_turbo / dsnd_zaxxon (Zaxxon HW-checked): 74123 one-shot, (5 + Vcap) / 2 envelope, MB4391 VCA, 555
astable with CONT, integrator + Schmitt + switch VCO, MFB / Sallen-Key filters, the LS393 alarm taps. New here: the
filters whose shunt arm is a transistor: REBOUND's MFB band-pass (Tr3; mfb()) and FIRE's bridged-T feedback (C32 /
C33 with Tr1 at their junction, R35 across, R33 into the - input: a resonant low-pass, gain 4.7 at DC; bt()), both
integrated per sample (symplectic Euler). FIRE's stage is part for part Zaxxon's CANNON (R35 47K / .01u / R31 100R / R32
1.5K, base R77 15K / R76 3.3K): its transistor law from dsnd_zaxxon, Gq = 7.4 mS x 2^(3.75 (Venv - 3.68)) (identified
there from the board's cannon recording). Tr3's base swings far outside that law's identified range (the 555 cap
through R37 12K / R36 4.7K): Ib = (Vth - 0.55 V) / Rth, Rce = 26 mV / Ib (the law there gave a 25 Hz thump the
recording doesn't have). Choices from the board recordings (MAME buckrog samples, reference only):
alarm clock 15.08 kHz (alarm0-3.wav tones 471 / 942 / 1885 / 3770 Hz = /32 / /16 / /8 / /4; the parts, 470R / 270R /
.01u, give 143 kHz, i.e. C15 = 0.1u), HIT filter caps C49 / C50 = .033u (hit.wav: a 2nd-order low-pass at ~320 Hz;
the sheet's .0033u puts it at 3.2 kHz). The recordings name ALARM1 / ALARM2 the other way round (942 / 1885 Hz); the
sheet's taps are kept (ALARM1 = 1QD, ALARM2 = 1QC).

Budget: envelopes, gains of the slow channels and the transistor arms run in rotation (rr(), one slot per sample,
time constants scaled by N); the ship's MB4391 gain follows VCO C at audio rate, so it runs every sample.
"""
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import ONE, dt, kexp, rc_to, ne555
from dsnd_turbo import RAIL, w123, schmitt, clamp, gain, apply, oneshot, vco, rr

PA, PB, LAT = 0, 1, 2
CLOCK = 39936000                                            # turbo clock set (pll_switch set 1)

# sheet 1 mixer: 10K inputs (HIT 5.1K) into a node, R138 200K into IC28 (R126 100K): gain -0.5 x Gi / Gnode
_GN = 5 / 10e3 + 1 / 5.1e3 + 1 / 200e3
G10 = -0.5 * (1 / 10e3) / _GN
G51 = -0.5 * (1 / 5.1e3) / _GN
SCALE = 1 / 1.6                                             # one channel at full swing (4.5 V via 10K) -> 0.2 FS;
# HIT + EXP + SHIP together (the in-game peak, sim 2026-12-01) -> ~0.8 FS
NOISE_A, NOISE_B = -10 / 100, -100 / 330                    # IC29: R139 10K / R140 100K, R143 100K / R144 330K


def output(b, terms):
    """this engine's share of the mix -> OUT = OUTR (mono); GAME ON (PB7) and the power-on mute gate it"""
    r, g = terms[0]
    b.op("LD", r)
    b.op("MULI", imm=q(g * SCALE))
    for r, g in terms[1:]:
        b.op("MACI", r, imm=q(g * SCALE))
    b.op("ST", "_o")
    t = 470e3 * 4.7e-6 * 0.693
    b.op("LD", "pm_t")
    b.op("ADDI", imm=q(dt()))
    b.op("MINI", imm=q(t))
    b.op("ST", "pm_t")
    b.op("CMPI", imm=q(t - dt() / 2))
    b.op("FAND", 0, b.src(PB, 7))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("MUL", "_o")
    b.op("OUT")
    b.op("OUTR")


def mfb(b, name, vin, r1, r3, c, kg):
    """MFB band-pass (R1 in, C1 = C2 = c, R3 feedback) with a shunt arm of conductance G2 at the C1 / C2 node, as
    kg = dt G2 / c (register): v1 = C1 (= node), v2 = C2; symplectic Euler (stable to w0 dt < 2). acc = output"""
    b.op("LD", name + "_v2")
    b.op("SUB", name + "_v1")
    b.op("ST", "_d")
    b.op("MULI", imm=q(dt() / (r3 * c)))
    b.op("ADD", name + "_v1")
    b.op("ST", name + "_v1")
    b.op("MUL", kg)
    b.op("ST", "_g")
    b.op("LD", name + "_v1")
    b.op("MULI", imm=q(-dt() / (r1 * c)))
    b.op("MACI", vin, imm=q(dt() / (r1 * c)))
    b.op("SUB", "_g")
    b.op("MACI", "_d", imm=q(-dt() / (r3 * c)))
    b.op("ADD", name + "_v2")
    b.op("ST", name + "_v2")
    b.op("LD", name + "_v1")
    b.op("SUB", name + "_v2")


def bt(b, name, vin, rin, rf, c, kg):
    """inverting stage, Rin into the - node, feedback R rf in parallel with the T C - J - C whose junction J is shunted
    by G2 (kg = dt G2 / c, register): a = C(- to J) voltage, b = C(J to out); out = a - b. acc = output"""
    b.op("LD", name + "_a")
    b.op("SUB", name + "_b")
    b.op("MULI", imm=q(-dt() / (rf * c)))
    b.op("MACI", vin, imm=q(-dt() / (rin * c)))
    b.op("ST", "_d")
    b.op("ADD", name + "_a")
    b.op("ST", name + "_a")
    b.op("MUL", kg)
    b.op("ADD", "_d")
    b.op("ST", "_g")
    b.op("LD", name + "_b")
    b.op("SUB", "_g")
    b.op("ST", name + "_b")
    b.op("LD", name + "_a")
    b.op("SUB", name + "_b")


def ib_units(b, v, k_div, r_th):
    """base current of a transistor fed from register v through a divider (ratio k_div, Thevenin r_th), in 100 uA"""
    b.op("LD", v)
    b.op("MULI", imm=q(k_div))
    b.op("ADDI", imm=q(-0.55))
    b.op("MAXI", imm=0)
    b.op("MULI", imm=q(1e4 / r_th))


def gq(b, v, k):
    """collector-emitter conductance (mS) of the Zaxxon CANNON transistor law at Venv = k x register v"""
    b.op("LD", v)
    b.op("MULI", imm=q(3.75 * k))
    b.op("ADDI", imm=q(-3.75 * 3.68))
    b.op("MINI", imm=q(6.0))
    b.op("EXP")
    b.op("MULI", imm=q(7.4))


# ------------------------------------------------------------------------------------------------ engine 0
def buckrog_0():
    """engine 0: MM5837 noise B, HIT (sheet 2 top), EXP (sheet 2 middle)"""
    b = Board("buckrog_0")
    N = 4
    for n in ("ht_c", "eh_c", "el_c"):                      # envelope caps start charged (muted)
        b.init(n, 5.0)
    b.noise(0, 6.0)                                         # IC33 MM5837 (+-6 V)
    b.op("MULI", imm=q(NOISE_B))
    b.op("ST", "nb")

    oneshot(b, "ht", PB, 4, w123(47e3, 4.7e-6))             # /HIT 74123 IC13a (47K, C42 4.7u)
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "ht_on")
    oneshot(b, "eh", PB, 3, w123(47e3, 4.7e-6))             # /EXP 74123 IC8a (R16 47K, C7 4.7u)
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "eh_on")
    b.op("SUB", "eh_q")                                     # IC8b (R17 47K, C8 22u) fires on IC8a's /Q falling
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=q(w123(47e3, 22e-6)))
    b.op("STF", "el_t")
    b.op("LD", "eh_on")
    b.op("ST", "eh_q")
    b.op("LD", "el_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", "el_t")
    b.op("CMPI", imm=q(dt() / 2))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "el_on")

    def env(name, v_low, tau_low, tau_high):                # /Q + diode empties the cap; refill from 5 V through the
        b.op("LD", name + "_on")                            # two-resistor string; CON = its midpoint (5 + Vc) / 2
        b.op("CMPI", imm=q(0.5))
        rc_to(b, name + "_c", v_low, tau_low / N, 5.0, tau_high / N)
        b.op("ADDI", imm=q(5.0))
        b.op("MULI", imm=q(0.5))
        b.op("ST", "_con")
        gain(b, name + "_g", "_con")

    def s0():                                               # HIT: D3 + R91 470R empty C48 .68u; R90 1M + R96 1M refill
        env("ht", 0.7, 470 * 0.68e-6, 2e6 * 0.68e-6)

    def s1():                                               # EXP high: D6 + R11 10K empty C88 1u; R10 + R9 470K refill
        env("eh", 0.7, 10e3 * 1e-6, 940e3 * 1e-6)

    def s2():                                               # EXP low: D7 + R151 470R empty C89 2.2u; R150 + R149 1M
        env("el", 0.7, 470 * 2.2e-6, 2e6 * 2.2e-6)

    def s3():                                               # HIT DIS0-2 (4066 IC10): R25 100K / R26 22K / R27 10K into
        b.op("LDI", imm=q(2.0))                             # the node (R28 100K, R135 100K, C9 .01u); conductances in
        for bit, gk in ((4, 1.0), (5, 100 / 22), (6, 10.0)):  # 10 uS: node gain Gs / Gt, pole Gt / C9
            b.op("BIT", 1, b.src(LAT, bit))                 # F = bit clear: keep the old sum
            b.op("ST", "_t")
            b.op("ADDI", imm=q(gk))
            b.op("LDF", "_t")
        b.op("ST", "_gt")
        b.op("ADDI", imm=q(-2.0))
        b.op("ST", "_gs")
        b.op("LD", "_gt")
        b.op("RCP")
        b.op("MUL", "_gs")
        b.op("ST", "hd_g")
        b.op("LD", "_gt")
        b.op("MULI", imm=q(-1e-5 * dt() / 0.01e-6 / 0.693147))
        b.op("EXP")
        b.op("MULI", imm=-ONE)
        b.op("ADDI", imm=ONE)
        b.op("ST", "hd_k")

    rr(b, [s0, s1, s2, s3])

    # HIT audio: Sallen-Key LP R84 / R88 15K, C49 / C50 (.033u, see the docstring), K = 1 + R85 150K / R86 100K
    # (321 Hz, Q 2) -> R80 33K / R81 10K -> MB4391 IC24b -> HIT DIS network -> IC28 x -(R134 680K / R135 100K)
    b.filter2("htf", "nb", 1 / (6.2832 * 15e3 * 0.033e-6), 0.5)
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("MULI", imm=q(10 / 43))
    b.op("ST", "htf")
    apply(b, "ht_o", "htf", "ht_g")
    b.op("MUL", "hd_g")
    b.op("RCM", "hd_n", b.r("hd_k"))
    b.op("MULI", imm=q(-6.8))
    clamp(b)
    b.op("ST", "hit")
    # EXP high: MFB R94 4.7K / R95 2.7K / C53 C54 .0068u / R98 220K (1205 Hz, Q 5.66, -23.4) -> R99 10K / R100 3.3K
    # -> MB4391 IC19a -> R71 220K; EXP low: Sallen-Key R87 / R89 15K, C51 / C52 .039u, K 2.5 (272 Hz, Q 2) -> R73 10K /
    # R72 3.3K -> MB4391 IC19b -> R70 100K; IC25 R141 470K
    b.filter2("ehf", "nb", 1205.0, 1 / 5.66, "bp")
    b.op("MULI", imm=q(-23.4))
    clamp(b)
    b.op("MULI", imm=q(3.3 / 13.3))
    b.op("ST", "ehf")
    apply(b, "eh_o", "ehf", "eh_g")
    b.filter2("elf", "nb", 1 / (6.2832 * 15e3 * 0.039e-6), 0.5)
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("MULI", imm=q(3.3 / 13.3))
    b.op("ST", "elf")
    apply(b, "el_o", "elf", "el_g")
    b.op("MULI", imm=q(-4.7))
    b.op("MACI", "eh_o", imm=q(-470 / 220))
    clamp(b)
    b.op("ST", "exp")

    output(b, [("hit", G51), ("exp", G10)])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 1
def buckrog_1():
    """engine 1: MY SHIP (sheet 1): IC14 555 LFO, VCO A / B (warble), VCO C (ACC) on the MB4391 IC24a CON"""
    b = Board("buckrog_1")
    N = 2
    lo, hi = schmitt(51e3, 100e3)                           # all three Schmitts: 51K to 6 V, 100K feedback
    # LFO: IC14 555 on 12 V, R24 6.8K + D1 charge (to 11.3 V), R23 200K discharge, C12 1u (~7 Hz saw), IC17a follower
    ne555(b, "u14", 8.0, 11.3, 6.8e3 * 1e-6, 200e3 * 1e-6)
    b.op("LD", "u14_v")
    b.op("MULI", imm=-ONE)
    b.op("ADDI", imm=q(12.0))
    b.op("ST", "lfo_i")                                     # IC17b: 12 - LFO (R50 / R51 10K around 6 V)
    vco(b, "va", "lfo_i", 150e3, 68e3, 0.01e-6, lo, hi)     # VCO A: R59 150K / R58 68K / C22 .01u (205-410 Hz)
    vco(b, "vb", "u14_v", 150e3, 56e3, 0.033e-6, lo, hi)    # VCO B: R116 150K / R111 56K / C66 .033u (71-143 Hz)

    def s0():                                               # ACC0-3 (4066 IC9): 12 V through R20 82K / R21 30K / R18
        b.op("LDI", imm=0)                                  # 16K / R19 2K onto R22 10K + C11 33u; conductances in mS
        for bit, gk in ((0, 1 / 82), (1, 1 / 30), (2, 1 / 16), (3, 1 / 2)):
            b.op("BIT", 1, b.src(LAT, bit))                 # F = bit clear: keep the old sum
            b.op("ST", "_t")
            b.op("ADDI", imm=q(gk))
            b.op("LDF", "_t")
        b.op("ST", "_gs")
        b.op("ADDI", imm=q(0.1))
        b.op("ST", "_gt")
        b.op("MULI", imm=q(-1e-3 * N * dt() / 33e-6 / 0.693147))
        b.op("EXP")
        b.op("MULI", imm=-ONE)
        b.op("ADDI", imm=ONE)
        b.op("ST", "cv_k")
        b.op("LD", "_gt")
        b.op("RCP")
        b.op("MUL", "_gs")
        b.op("MULI", imm=q(12.0))
        b.op("RCM", "cv_c", b.r("cv_k"))
        b.op("MINI", imm=q(10.5))                           # IC22a follower swing
        b.op("ST", "cv")

    rr(b, [s0, lambda: None])
    vco(b, "vc", "cv", 100e3, 51e3, 0.0022e-6, lo, hi)      # VCO C: R112 100K / R114 51K / C64 .0022u (314 Hz / V)
    # CON = 2.98 V (R106 100K / R104 33K) - (R103 51K / R102 100K) x VCO C through C56 2.2u (0.22 s)
    b.op("LD", "vc_v")
    b.op("RC", "vc_dc", imm=q(kexp(2.2e-6 * 100e3)))
    b.op("LD", "vc_v")
    b.op("SUB", "vc_dc")
    b.op("MULI", imm=q(-51 / 100))
    b.op("ADDI", imm=q(12 * 33 / 133))
    b.op("ST", "_con")
    gain(b, "sh_g", "_con")
    # VCO A / B triangles through C65 / C59 2.2u (0.48 s) -> R118 / R120 220K -> IC26 (R119 30K) -> MB4391 IC24a ->
    # 4066 IC10 (SHIP ON) -> IC28 x -(R125 220K / R124 100K) -> SHIP MIX
    b.op("LD", "va_v")
    b.op("RC", "va_dc", imm=q(kexp(2.2e-6 * 220e3)))
    b.op("LD", "vb_v")
    b.op("RC", "vb_dc", imm=q(kexp(2.2e-6 * 220e3)))
    b.op("LD", "va_v")
    b.op("SUB", "va_dc")
    b.op("ADD", "vb_v")
    b.op("SUB", "vb_dc")
    b.op("MULI", imm=q(-30 / 220))
    clamp(b)
    b.op("ST", "sh_x")
    apply(b, "sh_o", "sh_x", "sh_g")
    b.op("MULI", imm=q(-2.2))
    clamp(b)
    b.op("ST", "ship")
    b.op("BIT", 1, b.src(PB, 6))
    b.op("LDI", imm=0)
    b.op("STF", "ship")

    output(b, [("ship", G10)])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 2
def buckrog_2():
    """engine 2: noise A, FIRE (sheet 3 top), REBOUND (sheet 2 bottom), ALARM (sheet 3)"""
    b = Board("buckrog_2")
    N = 4
    b.init("rb_c", 5.0)                                     # REBOUND envelope cap starts charged (muted)
    b.init("u15_v", 5.0)
    b.noise(1, 6.0)
    b.op("MULI", imm=q(NOISE_A))
    b.op("ST", "na")

    # FIRE: /FIRE 74123 IC4a (R7 47K, C4 1u): Q + R6 330R + D8 charge C3 6.8u (to 4.3 V), R4 150K bleeds it (1.02 s)
    oneshot(b, "fi", PB, 2, w123(47e3, 1e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "fi_on")
    # REBOUND: /REBOUND 74123 IC13b (R47 47K, C44 1u): /Q + D2 + R44 470R empty C43 2.2u; R43 330K + R42 470K refill
    oneshot(b, "rb", PB, 5, w123(47e3, 1e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "rb_on")

    def s0():                                               # FIRE envelope and Tr1 (R77 15K / R76 3.3K): shunt arm
        b.op("LD", "fi_on")                                 # R31 100R + (R32 1.5K || Tr1), in kOhm
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "fi_c", 4.3, 330 * 6.8e-6 / N, 0.0, 150e3 * 6.8e-6 / N)
        gq(b, "fi_c", 1.0)                                  # R2 = 0.1 + 1.5 / (1 + 1.5 Gq) kOhm
        b.op("MULI", imm=q(1.5))
        b.op("ADDI", imm=ONE)
        b.op("RCP")
        b.op("MULI", imm=q(1.5))
        b.op("ADDI", imm=q(0.1))
        b.op("RCP")
        b.op("MULI", imm=q(dt() / (0.01e-6 * 1e3)))
        b.op("ST", "fi_kg")

    def s1():                                               # FIRE CON: IC20d 2.98 V (R74 100K / R75 33K) - (R79 47K /
        b.op("LD", "fi_c")                                  # R78 56K) (V - 2.98)
        b.op("MULI", imm=q(-47 / 56))
        b.op("ADDI", imm=q(12 * 33 / 133 * (1 + 47 / 56)))
        b.op("ST", "_con")
        gain(b, "fi_g", "_con")

    def s2():                                               # REBOUND envelope: V = R43 / R42 tap -> IC12a = 555 CONT
        b.op("LD", "rb_on")                                 # and MB4391 IC18b CON; IC15b 555 on 5 V (R65 10K, R64 33K,
        b.op("CMPI", imm=q(0.5))                            # C31 1u): its cap -> IC12d -> R37 12K / R36 4.7K -> Tr3
        rc_to(b, "rb_c", 0.7, 470 * 2.2e-6 / N, 5.0, 800e3 * 2.2e-6 / N)
        b.op("MULI", imm=q(1 - 330 / 800))
        b.op("ADDI", imm=q(5.0 * 330 / 800))
        b.op("ST", "rb_v")
        ne555(b, "u15", "rb_v", 5.0, 43e3 * 1e-6 / N, 33e3 * 1e-6 / N)
        ib_units(b, "u15_v", 4.7 / 16.7, 12e3 * 4.7e3 / 16.7e3)
        b.op("ST", "_u")                                    # shunt arm R40 100R + Rce (0.26 / u kOhm): G = u / (0.1 u
        b.op("MULI", imm=q(0.1))                            # + 0.26) mS
        b.op("ADDI", imm=q(0.26))
        b.op("RCP")
        b.op("MUL", "_u")
        b.op("MULI", imm=q(dt() / (0.022e-6 * 1e3)))
        b.op("ST", "rb_kg")

    def s3():
        gain(b, "rb_g", "rb_v")

    rr(b, [s0, s1, s2, s3])

    # FIRE audio: noise A -> C30 / R33 10K -> IC12c, bridged-T C32 / C33 .01u + R35 47K (x -4.7 below the peak; peak
    # 1.8 kHz Q 2.7, Tr1 on -> 3.9 kHz Q 5.7) -> R67 30K / R68 3.3K -> MB4391 IC18a -> IC25 x -(R142 220K / R69 100K)
    bt(b, "fm", "na", 10e3, 47e3, 0.01e-6, "fi_kg")
    clamp(b)
    b.op("MULI", imm=q(3.3 / 33.3))
    b.op("ST", "fm")
    apply(b, "fi_o", "fm", "fi_g")
    b.op("MULI", imm=q(-2.2))
    clamp(b)
    b.op("ST", "fire")
    # REBOUND audio: noise A -> C41 / R39 10K -> MFB IC12b (C51 / C40 .022u, R38 51K; 320 Hz, Tr3 on -> ~2.3 kHz) -> R82
    # 3.3K / R83 10K -> MB4391 IC18b -> IC22 x -(R128 330K / R62 100K) -> REBOUND MIX
    mfb(b, "rm", "na", 10e3, 51e3, 0.022e-6, "rb_kg")
    clamp(b)
    b.op("MULI", imm=q(10 / 13.3))
    b.op("ST", "rm")
    apply(b, "rb_o", "rm", "rb_g")
    b.op("MULI", imm=q(-3.3))
    clamp(b)
    b.op("ST", "reb")

    # ALARM: IC15a 555 clock 15.08 kHz (recordings) -> LS393 IC16: /ALARM0 & 2QA (/32), /ALARM1 & 1QD (/16), /ALARM2 &
    # 1QC (/8), /ALARM3 & 1QB (/4) (7438 IC11 wired-OR, R153 1K to 5 V) -> R154 5.1K -> C88 4.7u -> IC29b (R155 / R156
    # 10K to 6 V) -> IC25 x -(R129 200K / R127 100K) -> ALARM MIX
    b.op("LD", "al_ph")
    b.op("ADDI", imm=q(15080 / 32 / dsnd.FS))
    b.op("CMPI", imm=ONE)
    b.op("ADDI", imm=-ONE)
    b.op("STF", "al_ph")
    b.op("ADDI", imm=ONE)
    b.op("STNF", "al_ph")
    prev = "al_ph"                                          # 2QA = ph >= 1/2; each lower bit = the next doubling
    for k in range(4):
        if k:
            b.op("LD", prev)
            b.op("ADD", prev)
            b.op("CMPI", imm=ONE)
            b.op("ADDI", imm=-ONE)
            b.op("STF", f"_d{k}")
            b.op("ADDI", imm=ONE)
            b.op("STNF", f"_d{k}")
            prev = f"_d{k}"
        b.op("LD", prev)
        b.op("CMPI", imm=q(0.5))
        b.op("LDI", imm=0)
        b.op("LDIF", imm=ONE)
        b.op("ST", f"_tb{k}")                               # _tb0 /32, _tb1 /16, _tb2 /8, _tb3 /4
    b.op("LDI", imm=0)
    b.op("ST", "al_x")
    for k, (src, bit, c) in enumerate(((PA, 6, 6.8e-6), (PA, 7, 6.8e-6), (PB, 0, 6.8e-6), (PB, 1, 10e-6))):
        oneshot(b, f"al{k}", src, bit, w123(47e3, c))       # 74123 IC3a / IC3b / IC7a / IC7b (47K; C1 / C2 / C5 6.8u,
        b.op("LD", "al_x")                                  # C6 10u)
        b.op("ADD", f"_tb{k}")
        b.op("STF", "al_x")
    b.op("LD", "al_x")
    b.op("MINI", imm=ONE)                                   # wired OR: node low = tone
    b.op("RC", "al_dc", imm=q(kexp(10.1e3 * 4.7e-6)))
    b.op("LD", "al_x")
    b.op("MINI", imm=ONE)
    b.op("SUB", "al_dc")
    b.op("MULI", imm=q(5.0 * 5 / 11.1 * 2))                 # 5 V x 5K / (1K + 5.1K + 5K), x -2 (low = tone)
    b.op("ST", "alarm")

    output(b, [("fire", G10), ("reb", G10), ("alarm", G10)])
    return b.finish()


def buckrog():
    """three engines at the turbo clock set"""
    return [buckrog_0(), buckrog_1(), buckrog_2()]
