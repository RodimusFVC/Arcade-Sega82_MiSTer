"""dsnd_turbo.py - Turbo Sound Board 834-0123 (Turbo schematics PDF sheets D-1 .. D-11) as three dsnd_engine programs.
Facts, part values and the trace: Claude/sega82_schematic_facts.md, "Turbo Sound Board 834-0123".

Sources (board, tools/dsnd_boards.py): byte 0 / 1 / 2 = 8255 #2 ports A / B / C (PA0 /CRASH.S, PA1-4 /TRIG1-4,
PA5 OSEL0, PA6 /SLIP, PA7 /CRASH.L; PB0-5 ACC0-5, PB6 /AMBU, PB7 /SPIN; PC0-1 OSEL1-2, PC2-3 BSEL0-1, PC4-7 SPEED,
not audio); byte 3 = the sound PROM IC40 (PR-1279) data at {SW4, OSEL2, OSEL1, OSEL0}, read by the board; byte 4
bit 7 = DIP SW3:4 sound system (0 cockpit, 1 upright). The engines run at the turbo clock set (39.936 MHz / TICK 1014).

Values are volts around the op-amp nodes (6 V reference). Every channel ends in a sound register; the mixer buses are
weighted sums of them (D-7 / D-11: inputs through 100K (22K / 68K where marked) into a passive node, 22K into an
LF351, 100K feedback). Output: upright = the mono M bus (CN2 9) on both sides; cockpit = left F + W + L, right
F + W + R (CN2 1 / 3 / 7 and 1 / 3 / 5; this downmix of the four cockpit speakers is ours). Each engine sends its share
of the buses; the board sums the engines.

Models reused from dsnd_zaxxon (Zaxxon 834-0214, HW-checked): 74123 one-shot, (5 + Vcap) / 2 envelope, MB4391 VCA
(gain 4.46 y / (1 + y), y = 2^(-9.42 (CON - 3.554))), 555 astable with CONT, integrator + Schmitt + switch VCO, and
the homing-missile circuit that the skid sound copies part for part. Op-amp outputs are clamped to +-4.5 V (12 V
supply). Choices from the board recordings (MAME turbo samples, reference only): alarm clock 14.6 kHz (01-04.wav
tones 456 / 913 / 1825 / 3651 Hz; the parts give 20.3 kHz), R135 = 9.1K (ambulanc.wav tone ratio 1.23; the sheet's
"9.9K" is not a standard value). Sheet gaps filled: R174's unlabeled partner = 8.2K (the low band's R180), C20 =
6800p (= C21), R198 / R199 = 1 : 1, volume pots VR1-5 at mid travel loaded by their bus resistors.

Budget: the MB4391 gains (EXP + RCP), the envelopes / panning lags behind them and the sub-audio oscillators change
slowly, so each engine computes them in rotation, one slot per sample (rr(): slot j every N-th sample, its time
constants and slopes scaled by N); the audio paths and the gain multiplies run every sample. State memory starts at 0
after reset (dsnd_engine clears it), which is a valid start for every state not given an init.
"""
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import ONE, dt, kexp, rc_to, ne555

PA, PB, PC, PROM, DIP = 0, 1, 2, 3, 4
CLOCK = 39936000                                            # turbo clock set (pll_switch set 1)
RAIL = 4.5                                                  # op-amp swing around 6 V on 12 V


def _bus(rs):
    """gains into a D-7 / D-11 bus: inputs rs into a passive node, 22K into the LF351, 100K feedback"""
    g = sum(1 / r for r in rs) + 1 / 22e3
    return [-(100e3 / 22e3) * (1 / r) / g for r in rs]


G_M = _bus([100e3] * 12)[0]                                 # M (D-7): 12 x 100K
_f = _bus([100e3, 100e3, 100e3, 22e3, 100e3, 100e3, 100e3, 22e3])   # F: CRASH.S ALARM SKID OCAR(22K) MYCAR x3 AMB(22K)
G_F, G_F22 = _f[0], _f[3]
_w = _bus([100e3] * 5 + [68e3])                            # W: CRASH.L, OCAR.W, MYCAR.W x3, SLF 68K
G_W, G_W68 = _w[0], _w[5]
_r = _bus([100e3, 100e3, 22e3])                            # R: ALARM.R, SKID.R, OCAR.R 22K
G_R, G_R22 = _r[0], _r[2]
G_L = _bus([100e3] * 3)[0]                                 # L: ALARM.L, SKID.L, OCAR.L


def pot(load):
    """200K volume pot at mid travel, wiper loaded by its bus resistors (load ohms)"""
    lo = 100e3 * load / (100e3 + load)
    return lo / (100e3 + lo)


def w123(r, c):
    """74123 pulse width (as dsnd_zaxxon: 0.28 R C (1 + 0.7 / R[k]))"""
    return 0.28 * r * c * (1 + 0.7 / (r / 1e3))


def schmitt(rh, rf):
    """thresholds of a Schmitt with Rh to 6 V and Rf from its 0 / 10.5 V output"""
    k = rh / (rh + rf)
    return 6.0 - 6.0 * k, 6.0 + 4.5 * k


def clamp(b, v=RAIL):
    b.op("MAXI", imm=q(-v))
    b.op("MINI", imm=q(v))


def gain(b, g, con):
    """MB4391 gain for CON register con -> register g (dsnd_zaxxon.mb4391's curve)"""
    b.op("LD", con)
    b.op("ADDI", imm=q(-3.554))
    b.op("MULI", imm=q(-9.42))
    b.op("MINI", imm=q(6.0))
    b.op("EXP")
    b.op("ST", "_y")
    b.op("ADDI", imm=ONE)
    b.op("RCP")
    b.op("MUL", "_y")
    b.op("MULI", imm=q(4.46))
    b.op("ST", g)


def apply(b, out, inp, g):
    """MB4391 output = input x gain, clamped; acc = out"""
    b.op("LD", inp)
    b.op("MUL", g)
    clamp(b)
    b.op("ST", out)


def oneshot(b, name, src, bit, width):
    """74123 on an active-low trigger (A input, falling edge, retriggerable): F = output active"""
    b.op("LD", name + "_p")                                 # F = previous level high and the bit now low
    b.op("CMPI", imm=q(0.5))
    b.op("FAND", 1, b.src(src, bit))
    b.op("LDI", imm=q(width))
    b.op("STF", name + "_t")
    b.op("BIT", 0, b.src(src, bit))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", name + "_p")
    b.op("LD", name + "_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", name + "_t")
    b.op("CMPI", imm=q(dt() / 2))


def osc(b, name, rise, fall, lo, hi):
    """integrator + Schmitt + switch (dsnd_zaxxon.schmitt_osc); rise / fall = register names or constants (V / step)"""
    b.op("LD", name + "_up")
    b.op("CMPI", imm=q(0.5))
    if isinstance(fall, str):
        b.op("LD", fall)
        b.op("LDF", rise)
    else:
        b.op("LDI", imm=q(fall))
        b.op("LDIF", imm=q(rise))
    b.op("ADD", name + "_v")
    b.op("ST", name + "_v")
    b.op("CMPI", imm=q(hi))
    b.op("LDI", imm=0)
    b.op("STF", name + "_up")
    b.op("LD", name + "_v")
    b.op("CMPI", imm=q(lo))
    b.op("NOT")
    b.op("LDI", imm=ONE)
    b.op("STF", name + "_up")


def vco_k(vin, ra, rb, c, steps=1):
    """integrator VCO slopes per step (V): (-) fed by Ra from vin, (+) at vin / 2, Rb to the switch transistor:
    rises at vin / 2 (1 / Rb - 1 / Ra) / C, falls at vin / (2 Ra C); returns the factors for vin = 1 V"""
    return (0.5 / rb - 0.5 / ra) / c * dt() * steps * vin, -0.5 / ra / c * dt() * steps * vin


def vco(b, name, vin, ra, rb, c, lo, hi, steps=1):
    """VCO on a register vin"""
    kr, kf = vco_k(1.0, ra, rb, c, steps)
    b.op("LD", vin)
    b.op("MULI", imm=q(kr))
    b.op("ST", name + "_rise")
    b.op("LD", vin)
    b.op("MULI", imm=q(kf))
    b.op("ST", name + "_fall")
    osc(b, name, name + "_rise", name + "_fall", lo, hi)


def rr(b, slots):
    """run slot j (a code emitter) on every N-th sample, j = the sample count mod N; worst path = the longest slot"""
    n = len(slots)
    step = 1.0 / n
    b.op("LD", "rr")
    b.op("ADDI", imm=q(step))
    b.op("CMPI", imm=q(1.0 - step / 2))
    b.op("LDIF", imm=0)
    b.op("ST", "rr")
    ends = []
    for j in range(n - 1, 0, -1):
        b.op("LD", "rr")
        b.op("CMPI", imm=q((j - 0.5) * step))
        at = b.skip_if(False)
        slots[j]()
        ends.append(b.jump())
        b.land(at)
    slots[0]()
    for e in ends:
        b.land(e)


def buses(b, terms):
    """terms = {bus: [(sound register, gain)]}: bus registers b<bus> = weighted sums (one MACI per extra term),
    clamped at the LF351's swing (each engine's share; the loud sources of a bus sit in one engine)"""
    for bus, ts in terms.items():
        if not ts:
            b.op("LDI", imm=0)
        else:
            b.op("LD", ts[0][0])
            b.op("MULI", imm=q(ts[0][1]))
            for r, g in ts[1:]:
                b.op("MACI", r, imm=q(g))
            clamp(b)
        b.op("ST", "b" + bus)


def output(b, scale_m=1 / RAIL, scale_c=1 / (2 * RAIL)):
    """upright (DIP bit 7 set): OUT = OUTR = M (full scale = the bus swing); cockpit: OUT = F + W + L, OUTR = F + W + R
    (full scale = twice the bus swing). Silent while the
    power-on mute (LS123 IC42, 220K / 33u, ~2 s) runs: it starts at reset (state memory cleared)"""
    t = w123(220e3, 33e-6)
    b.op("LD", "bF")
    b.op("ADD", "bW")
    b.op("ST", "_fw")
    b.op("ADD", "bL")
    b.op("ST", "_ol")
    b.op("LD", "_fw")
    b.op("ADD", "bR")
    b.op("ST", "_or")
    b.op("BIT", 0, b.src(DIP, 7))
    b.op("LDI", imm=q(scale_c))
    b.op("LDIF", imm=q(scale_m))
    b.op("ST", "_sc")
    b.op("LD", "bM")
    b.op("STF", "_ol")
    b.op("STF", "_or")
    b.op("LD", "pm_t")
    b.op("ADDI", imm=q(dt()))
    b.op("MINI", imm=q(t))
    b.op("ST", "pm_t")
    b.op("CMPI", imm=q(t - dt() / 2))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("MUL", "_sc")
    b.op("ST", "_sc")
    b.op("LD", "_ol")
    b.op("MUL", "_sc")
    b.op("OUT")
    b.op("LD", "_or")
    b.op("MUL", "_sc")
    b.op("OUTR")


# ------------------------------------------------------------------------------------------------ engine 0
def turbo_0():
    """engine 0: S2688 noise, CRASH S / L (D-4), SKID (D-3)"""
    b = Board("turbo_0")
    N = 4
    for n in ("cs_c", "cl_c", "sk_c"):                      # envelope caps start charged (muted)
        b.init(n, 5.0)
    b.noise(0, 6.0)                                         # IC8 S2688 (as Zaxxon's MM5837: +-6 V)
    b.op("ST", "nz")
    b.op("MULI", imm=q(-51 / 150))                          # D-4 R44 150K / R45 51K
    b.op("ST", "nc")

    # ---- CRASH S: /CRASH.S 74123 (47K, 3.3u) empties C2 1u via 470R; refill 470K + 470K (0.94 s); CON = (5 + Vc) / 2
    oneshot(b, "cs", PA, 0, w123(47e3, 3.3e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "cs_on")
    # ---- CRASH L: /CRASH.L 74123 IC55a (47K, 4.7u) empties C24 2.2u via 1K; refill 940K (2.07 s) = env 1; its Q
    # falling edge fires IC55b (47K, 4.7u): Q charges C43 6.8u (330R + diode, ~4.3 V), R130 1M bleeds it (6.8 s);
    # CON 2 = 7.74 - Vc43 (IC10 x -1 around R129 / R128: 3.87 V)
    oneshot(b, "cl", PA, 7, w123(47e3, 4.7e-6))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "cl_on")
    b.op("LD", "cl_q")                                      # IC55b trigger: cl_on went 1 -> 0
    b.op("SUB", "cl_on")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=q(w123(47e3, 4.7e-6)))
    b.op("STF", "c2_t")
    b.op("LD", "cl_on")
    b.op("ST", "cl_q")
    b.op("LD", "c2_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", "c2_t")
    b.op("CMPI", imm=q(dt() / 2))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "c2_on")
    # ---- SKID one-shot: /SLIP 74123 IC54 (47K, 3.3u) via D1 + 470R or /SPIN (7417, 470R) empty C1 1u
    oneshot(b, "sl", PA, 6, w123(47e3, 3.3e-6))
    b.op("FOR", 1, b.src(PB, 7))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "sk_on")

    def env(name, flag, v_low, tau_low, tau_high):
        b.op("LD", flag)
        b.op("CMPI", imm=q(0.5))
        rc_to(b, name + "_c", v_low, tau_low / N, 5.0, tau_high / N)
        b.op("ADDI", imm=q(5.0))
        b.op("MULI", imm=q(0.5))
        b.op("ST", name + "_con")

    def s0():
        env("cs", "cs_on", 0.7, 470 * 1e-6, 940e3 * 1e-6)
        gain(b, "cs_g", "cs_con")

    def s1():
        env("cl", "cl_on", 0.7, 1e3 * 2.2e-6, 940e3 * 2.2e-6)
        gain(b, "cla_g", "cl_con")

    def s2():
        b.op("LD", "c2_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "c43", 4.3, 330 * 6.8e-6 / N, 0.0, 1e6 * 6.8e-6 / N)
        b.op("MULI", imm=q(-1.0))
        b.op("ADDI", imm=q(7.74))
        b.op("ST", "c2_con")
        gain(b, "clb_g", "c2_con")

    def s3():
        env("sk", "sk_on", 0.5, 470 * 1e-6, 20e3 * 1e-6)
        gain(b, "sk_g", "sk_con")

    rr(b, [s0, s1, s2, s3])

    # CRASH S audio: Sallen-Key LP 10K / .01u, K 2 (1.59 kHz, Q 1) -> 1u / 33K -> MB4391 IC36a -> VR4 (F + M)
    b.filter2("csf", "nc", 1591.5, 1.0)
    b.op("MULI", imm=q(2.0))
    clamp(b)
    b.op("ST", "csf")
    apply(b, "cs_o", "csf", "cs_g")
    b.op("MULI", imm=q(pot(50e3)))
    b.op("ST", "cs_o")
    # CRASH L audio: band A MFB R96 4.7K / R97 2.7K / .01u / R98 220K (819 Hz, Q 5.66, -23.4) -> IC29a (env 1);
    # band B R95 4.7K / R94 8.2K / .047u / R93 220K (132 Hz, Q 4.29, -23.4) -> IC29b (env 2); IC33: R223 150K,
    # R224 100K, R226 680K -> VR3 (W + M)
    b.filter2("cla", "nc", 819.4, 1 / 5.66, "bp")
    b.op("MULI", imm=q(-23.4))
    clamp(b)
    b.op("ST", "cla")
    apply(b, "cla_o", "cla", "cla_g")
    b.filter2("clb", "nc", 132.1, 1 / 4.29, "bp")
    b.op("MULI", imm=q(-23.4))
    clamp(b)
    b.op("ST", "clb")
    apply(b, "clb_o", "clb", "clb_g")
    b.op("MULI", imm=q(-6.8))
    b.op("MACI", "cla_o", imm=q(-680 / 150))
    clamp(b)
    b.op("MULI", imm=q(pot(50e3)))
    b.op("ST", "cl_o")

    # ---- SKID audio (= Zaxxon's homing missile): IC1 Schmitt LFO (R2 51K, R1 100K, R43 6.8K, C9 6.8u) and the noise
    # (R41 200K) summed (R42 68K, R40 10K) through 33u into IC37 555 CONT (47K / 68K / .01u); out (R274 3.3K pull-up)
    # -> R273 12K / R267 3.3K -> 10u -> MB4391 IC18 -> VR1 (F + R + L + M)
    b.op("LD", "hl_up")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=q(10.5))
    b.op("RC", "hl_c", imm=q(kexp(6.8e3 * 6.8e-6)))
    b.op("CMPI", imm=q(7.52))
    b.op("LDI", imm=0)
    b.op("STF", "hl_up")
    b.op("LD", "hl_c")
    b.op("CMPI", imm=q(3.97))
    b.op("NOT")
    b.op("LDI", imm=ONE)
    b.op("STF", "hl_up")
    b.op("LD", "nz")
    b.op("MULI", imm=q(-0.05 / 0.147))
    b.op("ADD", "hl_c")
    b.op("MULI", imm=q(-0.147))
    b.op("SUB", "hl_hp")
    b.op("ST", "_t")
    b.op("MULI", imm=q(kexp(3.33e3 * 33e-6)))
    b.op("ADD", "hl_hp")
    b.op("ST", "hl_hp")
    b.op("LD", "_t")
    b.op("ADDI", imm=q(5.0 * 2 / 3))
    b.op("MAXI", imm=q(0.5))
    b.op("ST", "hl_cont")
    ne555(b, "u37", "hl_cont", 5.0, 115e3 * 0.01e-6, 68e3 * 0.01e-6)
    b.op("LD", "u37_s")
    b.op("ADDI", imm=q(-0.5))
    b.op("MULI", imm=q(0.216 * 3.8))
    b.op("MUL", "sk_g")
    clamp(b)
    b.op("MULI", imm=q(pot(25e3)))
    b.op("ST", "sk_o")

    buses(b, {"M": [("cs_o", G_M), ("cl_o", G_M), ("sk_o", G_M)],
              "F": [("cs_o", G_F), ("sk_o", G_F)],
              "W": [("cl_o", G_W)],
              "R": [("sk_o", G_R)],
              "L": [("sk_o", G_L)]})
    output(b)
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 1
def turbo_1():
    """engine 1: player car (D-8 VCOs, D-9 crossover / BSEL presentation)"""
    b = Board("turbo_1")
    N = 4
    lo, hi = schmitt(51e3, 100e3)
    mid = (lo + hi) / 2
    # ACC0-5 -> 7417 -> 2.2K to 12 V -> R-2R 100K / 50K -> C110 1u (50K: 50 ms) -> follower (to 10.5 V)
    b.op("LDLM", 0, b.src(PB, 0), imm=0x3F | (16 << 8))
    b.op("MULI", imm=q(12.0 / 64 * 100 / 102.2 * 256))
    b.op("MINI", imm=q(10.5))
    b.op("RC", "vacc", imm=q(kexp(50e3 * 1e-6)))
    b.op("MULI", imm=q(15 / 19.7))                          # VBUS: 4.7K / 15K
    b.op("ST", "vbus")
    # audio-rate VCOs on VBUS (Schmitts 51K / 100K): VCO4 R87 150K / R84 68K / C20 + C21, VCO5 R28 270K / R31 120K /
    # C5 4700p, VCO7 R78 220K / R76 100K / C19 + C18
    vco(b, "v4", "vbus", 150e3, 68e3, 13.6e-9, lo, hi)
    vco(b, "v5", "vbus", 270e3, 120e3, 4.7e-9, lo, hi)
    vco(b, "v7", "vbus", 220e3, 100e3, 0.09e-6, lo, hi)
    # /MYCAR OFF (BSEL = 3) opens the 4016s after IC17a / b
    b.op("BIT", 0, b.src(PC, 2))
    b.op("FAND", 0, b.src(PC, 3))
    b.op("LDI", imm=ONE)
    b.op("LDIF", imm=0)
    b.op("ST", "gate")

    def s0():                                               # sub-audio VCO0 (R14 270K / R15 120K / C7 0.1u) and
        vco(b, "v0", "vacc", 270e3, 120e3, 0.1e-6, lo, hi, N)   # VCO6 (R19 150K / R22 68K / C154 0.1u) on VACC
        vco(b, "v6", "vacc", 150e3, 68e3, 0.1e-6, lo, hi, N)
        b.op("LD", "v6_v")                                  # IC17a CON = 2.97 V - (10 / 15) VCO6 (IC5)
        b.op("ADDI", imm=q(-mid))
        b.op("MULI", imm=q(-10 / 15))
        b.op("ADDI", imm=q(12 * 2.7 / 10.9))
        b.op("ST", "_con")
        gain(b, "g17a", "_con")

    def s1():                                               # IC17b CON = V+ - VCO4 (IC7), V+ = VBUS clamped by
        b.op("LD", "vbus")                                  # D5 / D6 to 3.92 +- 0.6 V (R38 680R / R39 330R)
        b.op("MAXI", imm=q(3.92 - 0.6))
        b.op("MINI", imm=q(3.92 + 0.6))
        b.op("ADDI", imm=q(mid))
        b.op("SUB", "v4_v")
        b.op("ST", "_con")
        gain(b, "g17b", "_con")
        b.op("BIT", 1, b.src(PC, 2))                        # Y2 (BSEL 2) -> C83 (1K; refill 220K + 220K from 6 V)
        b.op("FAND", 0, b.src(PC, 3))
        rc_to(b, "c83", 0.2, 1e3 * 1e-6 / N, 6.0, 440e3 * 1e-6 / N)
        b.op("ADDI", imm=q(6.0))
        b.op("MULI", imm=q(0.5))
        b.op("ST", "_con")
        gain(b, "g28b", "_con")

    def s2():                                               # BSEL 0 / 1 -> BCONT0 / 1 (7417 + 51K, 1u, 51K to 6 V)
        b.op("BIT", 1, b.src(PC, 2))
        b.op("FAND", 1, b.src(PC, 3))
        rc_to(b, "bc0", 3.0, 25.5e3 * 1e-6 / N, 6.0, 51e3 * 1e-6 / N)
        b.op("BIT", 0, b.src(PC, 2))
        b.op("FAND", 1, b.src(PC, 3))
        rc_to(b, "bc1", 3.0, 25.5e3 * 1e-6 / N, 6.0, 51e3 * 1e-6 / N)
        # LFO: IC38 555 (5 V; R270 51K, 51K, 15u), CONT = (VBUS + 12) / 4 (R190 30K, R192 30K, R191 15K); its timing
        # cap through 1u / R166 10K (10 ms) into IC23 / IC24
        b.op("LD", "vbus")
        b.op("ADDI", imm=q(12.0))
        b.op("MULI", imm=q(0.25))
        b.op("MINI", imm=q(4.95))
        b.op("ST", "cont38")
        ne555(b, "u38", "cont38", 5.0, 102e3 * 15e-6 / N, 51e3 * 15e-6 / N)
        b.op("LD", "u38_v")
        b.op("RC", "lfo_dc", imm=q(kexp(10e3 * 1e-6 / N)))
        b.op("LD", "u38_v")
        b.op("SUB", "lfo_dc")
        b.op("ST", "lfo")
        for g, base, k in (("g19a", "bc0", -1.0), ("g19b", "bc0", 1.2)):   # IC19a (F) / IC19b (W)
            b.op("LD", "lfo")
            b.op("MULI", imm=q(k))
            b.op("ADD", base)
            b.op("ST", "_con")
            gain(b, g, "_con")

    def s3():
        for g, base, k in (("g18", "bc1", -1.0), ("g28a", "bc1", 1.2)):    # IC18 (F) / IC28a (W)
            b.op("LD", "lfo")
            b.op("MULI", imm=q(k))
            b.op("ADD", base)
            b.op("ST", "_con")
            gain(b, g, "_con")

    rr(b, [s0, s1, s2, s3])

    # SLF: VCO0 triangle (D8, R51 39K / R52 10K, 10u) -> IC17a -> 4016 -> R199 / R198 -> SLF (W, 68K)
    b.op("LD", "v0_v")
    b.op("ADDI", imm=q(-mid))
    b.op("MULI", imm=q(10 / 49))
    b.op("MUL", "g17a")
    clamp(b)
    b.op("MUL", "gate")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "slf")
    # MYCAR: VCO5 / VCO7 triangles diode-ORed (D7, D13, R79 10K) -> C76 -> IC17b -> 4016
    b.op("LD", "v7_v")
    b.op("ST", "_x")
    b.op("LD", "v5_v")
    b.op("CMP", "_x")
    b.op("STF", "_x")
    b.op("LD", "_x")
    b.op("RC", "my_dc", imm=q(kexp(0.03)))
    b.op("LD", "_x")
    b.op("SUB", "my_dc")
    b.op("MUL", "g17b")
    clamp(b)
    b.op("MUL", "gate")
    b.op("ST", "my")
    # D-9: R155 100K / R154 22K, crossover IC20b + IC21a (10K, 4700p: HP / LP 3.39 kHz), Sallen-Key HP / LP 339 Hz
    # Q 1 (K 2), IC20a / IC21a x -(1K + 8.2K) / 22K -> MYCAR0 (high) / MYCAR1 (low)
    b.op("MULI", imm=q(-0.22))
    b.op("ST", "x9")
    b.op("RC", "lp9", imm=q(kexp(10e3 * 4700e-12)))
    b.op("SUB", "x9")
    b.op("ST", "hp9")
    b.filter2("m0", "hp9", 339.0, 1.0, "hp")
    b.op("MULI", imm=q(2.0 * -9.2 / 22))
    clamp(b)
    b.op("ST", "m0")
    b.filter2("m1", "lp9", 339.0, 1.0)
    b.op("MULI", imm=q(2.0 * -9.2 / 22))
    clamp(b)
    b.op("ST", "m1")
    apply(b, "o19a", "m0", "g19a")
    apply(b, "o19b", "m0", "g19b")
    apply(b, "o18", "m1", "g18")
    apply(b, "o28a", "m1", "g28a")
    apply(b, "o28b", "my", "g28b")                          # raw MYCAR -> R219 100K / R220 12K

    buses(b, {"M": [("o28b", G_M * 12 / 112), ("o19a", G_M), ("o18", G_M)],
              "F": [("o28b", G_F * 12 / 112), ("o19a", G_F), ("o18", G_F)],
              "W": [("o28b", G_W * 12 / 112), ("o19b", G_W), ("o28a", G_W), ("slf", G_W68)],
              "R": [],
              "L": []})
    output(b)
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 2
def turbo_2():
    """engine 2: other cars (D-5 / D-6), ambulance (D-10), alarm (D-2)"""
    b = Board("turbo_2")
    N = 5
    lo33, hi33 = schmitt(33e3, 150e3)
    lo51, hi51 = schmitt(51e3, 100e3)
    lo47, hi47 = schmitt(47e3, 120e3)
    b.init("am_c", 5.0)                                     # ambulance envelope cap starts charged (muted)
    # ---- OTHER CARS: three VCOs on OTHER CAR VCO = 2.79 V (R169 33K* / R168 10K*), triangles -> 3.3K / 3.3K / 10K
    # -> R147 1K -> IC14 (R332 3.9K)
    vin = 12 * 10 / 43
    for name, ra, rb, c, lo, hi in (("o1", 220e3, 100e3, 0.022e-6, lo33, hi33), ("o2", 270e3, 100e3, 4700e-12, lo51, hi51),
                                    ("o3", 150e3, 68e3, 6800e-12, lo51, hi51)):
        kr, kf = vco_k(vin, ra, rb, c)
        osc(b, name, kr, kf, lo, hi)
    gn = 1 / 3.3e3 * 2 + 1 / 10e3 + 1 / 1e3                 # node conductance (R148, R150, R149, R147)
    g1 = g2 = -3.9e3 / 3.3e3 / (gn * 1e3)
    g3 = -3.9e3 / 10e3 / (gn * 1e3)
    b.op("LD", "o1_v")
    b.op("MULI", imm=q(g1))
    b.op("MACI", "o2_v", imm=q(g2))
    b.op("MACI", "o3_v", imm=q(g3))
    b.op("ADDI", imm=q(-(g1 * (lo33 + hi33) + (g2 + g3) * (lo51 + hi51)) / 2))   # coupling caps: the means out
    clamp(b)
    b.op("ST", "ocar")

    # panning: PROM pairs -> 10K (Qodd) / 12K (Qeven) into 5.6K to 12 V; follower -> 51K + diode into IC12 (100K ||
    # 3.4u, 0.34 s): CON -> 6 - 1.96 (V - 6.6), clipped at the rail. Bit 1 = output off. 12 V -> 0 (open), 8.18 V
    # (12K bit low) -> 2.90, 7.69 V (10K bit low) -> 3.86, 5.92 V (both low) -> 6 (muted)
    def chan(k):
        def s():
            b.op("BIT", 0, b.src(PROM, 2 * k))
            b.op("LDI", imm=q(6.0))
            b.op("LDIF", imm=q(2.90))
            b.op("ST", "_t0")
            b.op("LDI", imm=q(3.86))
            b.op("LDIF", imm=0)
            b.op("ST", "_t1")
            b.op("BIT", 0, b.src(PROM, 2 * k + 1))
            b.op("LD", "_t0")
            b.op("LDF", "_t1")
            b.op("RC", f"oc{k}_c", imm=q(kexp(100e3 * 3.4e-6 / N)))
            gain(b, f"oc{k}_g", f"oc{k}_c")
        return s

    def s_amb():                                            # /AMBU: 7417 + D10 + 820K empty C13 3.3u, 1M + 150K refill
        b.op("BIT", 1, b.src(PB, 6))                        # from 5 V; CON = the 1M / 150K tap
        rc_to(b, "am_c", 2.43, 478.7e3 * 3.3e-6 / N, 5.0, 1.15e6 * 3.3e-6 / N)
        b.op("MULI", imm=q(1 - 150 / 1150))
        b.op("ADDI", imm=q(5.0 * 150 / 1150))
        b.op("ST", "am_con")
        gain(b, "am_g", "am_con")

    rr(b, [chan(0), chan(1), chan(2), chan(3), s_amb])
    for k in range(4):
        apply(b, f"oc{k}", "ocar", f"oc{k}_g")

    # ---- AMBULANCE: IC9 555 on 12 V (6.2K + D20 up, 330K down, 1.5u) = VAMB; VCO A R134 30K / R135 9.1K / C44
    # .033u, VCO B R18 30K / R60 15K / C3 + C4 28.8n (Schmitts 47K / 120K); squares -> 82K / 68K -> 1u -> 33K ->
    # IC11 (R99 5.1K) -> IC36b -> VR5 (F 22K + M)
    ne555(b, "u9", 8.0, 11.4, 6.2e3 * 1.5e-6, 330e3 * 1.5e-6)
    vco(b, "va", "u9_v", 30e3, 9.1e3, 0.033e-6, lo47, hi47)
    vco(b, "vb", "u9_v", 30e3, 15e3, 28.8e-9, lo47, hi47)
    b.op("LD", "va_up")
    b.op("MULI", imm=q(10.5 * -5.1 / 115))
    b.op("ST", "_t")
    b.op("LD", "vb_up")
    b.op("MULI", imm=q(10.5 * -5.1 / 101))
    b.op("ADD", "_t")
    b.op("ST", "_t")
    b.op("RC", "am_dc", imm=q(kexp(0.1)))                  # C31 / C14 1u + C126: the squares' DC out
    b.op("LD", "_t")
    b.op("SUB", "am_dc")
    b.op("MUL", "am_g")
    clamp(b)
    b.op("MULI", imm=q(pot(1 / (1 / 22e3 + 1 / 100e3))))
    b.op("ST", "am")

    # ---- ALARM: 555 clock 14.6 kHz (recordings) -> LS393 taps: TRIG1 & /32, TRIG2 & /16, TRIG3 & /8, TRIG4 & /4
    # (7438 wired-OR, 1K to 5 V) -> 5.1K -> 4.7u -> follower -> IC33 x -(1K + VR2 mid 10K) / 22K (F + R + L + M)
    b.op("LD", "al_ph")
    b.op("ADDI", imm=q(14600 / 32 / dsnd.FS))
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
    for k, (bit, w) in enumerate(((1, w123(47e3, 1e-6)), (2, w123(47e3, 10e-6)), (3, w123(47e3, 33e-6)),
                                  (4, w123(47e3, 10e-6)))):
        oneshot(b, f"t{k}", PA, bit, w)                     # TRIGk+1 gates tap k
        b.op("LD", "al_x")
        b.op("ADD", f"_tb{k}")
        b.op("STF", "al_x")
    b.op("LD", "al_x")
    b.op("MINI", imm=ONE)                                   # wired OR: node low = tone
    b.op("RC", "al_dc", imm=q(kexp(10.1e3 * 4.7e-6)))
    b.op("LD", "al_x")
    b.op("MINI", imm=ONE)
    b.op("SUB", "al_dc")
    b.op("MULI", imm=q(5.0 * 5 / 10.6 * 11 / 22))          # 5 V x 5K / (5.1K + 5K + ~0.5K), x -0.5 (low = tone)
    b.op("ST", "al")

    buses(b, {"M": [("oc0", G_M), ("oc1", G_M), ("oc2", G_M), ("oc3", G_M), ("am", G_M), ("al", G_M)],
              "F": [("oc0", G_F22), ("am", G_F22), ("al", G_F)],
              "W": [("oc3", G_W)],
              "R": [("oc2", G_R22), ("al", G_R)],
              "L": [("oc1", G_L), ("al", G_L)]})
    output(b)
    return b.finish()


def turbo():
    """three engines at the turbo clock set"""
    return [turbo_0(), turbo_1(), turbo_2()]
