"""dsnd_subroc.py - Subroc-3D Sound Board 834-0246 (Subroc3D.pdf pages 2-7 = sheets 3, 4, 5, 6, 7, 2) as three
dsnd_engine programs, stereo. Facts and part values: Claude/sega82_schematic_facts.md, "Subroc-3D Sound Board 834-0246".

Sources (board): byte 0 / 1 / 2 / 3 = the 14175 latch pairs of MISSILE / TORPEDO / FIGHTER / HIT as {DIR2-0, DIS3-0}
(raw 8255 #1 PA bits latched on PB0 / PB1 / PB2 / PB3 rising; the DIS lines are the /Q outputs = NOT the bits; HIT's
byte 3 bit 7 = O/U CONT), byte 4 = 8255 #1 port C (PC0 /FIRE TRIG, PC1 FIRE SELECT, PC2 /SHIP EXP TRIG, PC3 /HIT TRIG,
PC4 /ALARM TRIG, PC5 ALARM SELECT, PC6 /PROLOGUE, PC7 /GAME START). Turbo clock set (39.936 MHz / TICK 1014).

Values are volts around the 6 V op-amp reference (logic / timing nodes: absolute volts). Positional channels (sheets
5 / 6): each source -> MB4391 whose CON is its DIS DAC (4016s pull R-2R inputs from Vhi to Vlo; linear in the DIS
lines to 0.04 V) -> gain stage -> the pan chain (100K 10K 33K 100K 100K 33K 10K 100K, the 4051 grounds tap DIR; X6 ->
left amp, X0 -> right amp, x -2.7; DIR 7 grounds nothing). The mixer (sheet 7): 8 inputs of 51K per side into a node,
10K into U23 (30K) = x -0.229 each; mono voices (MY FIRE, MY SHIP EXP, ALARM, PROLOGUE) go to both sides. GAME START
gates the 4016 output switches (U25) with the IC57 / C125 power-on mute (1M / 3.3u to 6 V, 2.3 s).

Not modelled (named): the MN3009 bucket-brigade (U12, clocked by the MN3101 U13: ~2-3 ms) that adds the delayed mono
sum to the left output inverted and to the right output (stereo widening); without it the output node sits at half
the dry mix (R137 / R145 4.7K into the echo amplifier's 6 V). Trimmers VR3 / VR4 (HIT / TORPEDO gain, values not on the
sheet): taken at the middle of 500K (gain -1.72).
Models from dsnd_buckrog / dsnd_turbo / dsnd_zaxxon (MB4391, 74123, 555, VCO, bridged-T, MFB). FIRE's swept stage =
Zaxxon CANNON (its transistor law); MISSILE's Q2 sits far outside that law's range (555 on 12 V into the 15K / 3.3K
base divider) -> the Ib / Rce model (as Buck Rogers REBOUND).
"""
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import ONE, dt, kexp, rc_to, ne555
from dsnd_turbo import w123, schmitt, clamp, gain, apply, oneshot, vco, osc, rr
from dsnd_buckrog import bt, ib_units, gq

M, T, F, H, PC = 0, 1, 2, 3, 4
CLOCK = 39936000
NOISE_B, NOISE_C, NOISE_D = -100 / 330, -10 / 100, -10 / 330  # U47 R272 / R271, U59 R319 / R317, U59 R318 / R316
GB = -3.0 * (1 / 51e3) / (8 / 51e3 + 1 / 10e3)                # sheet 7 bus: 51K x 8 into a node, 10K into U23 (30K)
SCALE = 0.5 / 1.6                                           # the output node at half the dry mix (no BBD), 1.6 V = FS
PAN_L = [0.4256, 0.4233, 0.4147, 0.3705, 0.2312, 0.0833, 0.0, 0.5]   # X6 / X0 per DIR (sr_net nodal solution)
PAN_R = PAN_L[6::-1] + [0.5]
DAC_HIT = (4.7003, [-0.1404, -0.2827, -0.5649, -1.1224])  # CON = c0 + sum w_k x DIS line k (line = NOT the bit)
DAC_TFM = (5.1127, [-0.1754, -0.3532, -0.7056, -1.4020])
G_TRIM = -1.0 / (1 / 470e3 + 1 / (22e3 + 250e3)) / 100e3   # R54 / R56 470K || (22K + VR3 / VR4 mid of 500K), 100K in


def sel8(b, out, src, values):
    """out = values[src bits 2-0] (three BIT levels)"""
    for k in range(4):
        b.op("BIT", 0, b.src(src[0], src[1]))
        b.op("LDI", imm=q(values[2 * k]))
        b.op("LDIF", imm=q(values[2 * k + 1]))
        b.op("ST", f"_s{k}")
    for k in range(2):
        b.op("BIT", 0, b.src(src[0], src[1] + 1))
        b.op("LD", f"_s{2 * k}")
        b.op("LDF", f"_s{2 * k + 1}")
        b.op("ST", f"_u{k}")
    b.op("BIT", 0, b.src(src[0], src[1] + 2))
    b.op("LD", "_u0")
    b.op("LDF", "_u1")
    b.op("ST", out)


def dis_gain(b, name, byte, dac, n):
    """DIS DAC -> CON (C104-style 1u over the ladder's ~50K, 50 ms) -> MB4391 gain register name_g"""
    c0, w = dac
    b.op("LDI", imm=q(c0))
    for k in range(4):
        b.op("BIT", 0, b.src(byte, k))                     # line k high (switch on) = bit k low; bit set: keep
        b.op("ST", "_t")
        b.op("ADDI", imm=q(w[k]))
        b.op("LDF", "_t")
    b.op("RC", name + "_con", imm=q(kexp(0.05 / n)))
    gain(b, name + "_g", name + "_con")


def pan(b, name, byte, k):
    """pan gains name_l / name_r (x the channel's pre-pan gain k, x -2.7 of the side amps)"""
    sel8(b, name + "_l", (byte, 4), [k * -2.7 * v for v in PAN_L])
    sel8(b, name + "_r", (byte, 4), [k * -2.7 * v for v in PAN_R])


def output(b, left, right):
    """this engine's share of the two buses -> OUT / OUTR; /GAME START (PC7 low) and the power-on mute gate them"""
    for side, terms, op in (("_ol", left, "OUT"), ("_or", right, "OUTR")):
        r, g = terms[0]
        b.op("LD", r)
        b.op("MULI", imm=q(g * GB * SCALE))
        for r, g in terms[1:]:
            b.op("MACI", r, imm=q(g * GB * SCALE))
        b.op("ST", side)
    t = 1e6 * 3.3e-6 * 0.693
    b.op("LD", "pm_t")
    b.op("ADDI", imm=q(dt()))
    b.op("MINI", imm=q(t))
    b.op("ST", "pm_t")
    b.op("CMPI", imm=q(t - dt() / 2))                      # F = the power-on mute is over
    b.op("FAND", 1, b.src(PC, 7))                           #   and /GAME START is low
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "_gate")
    b.op("LD", "_ol")
    b.op("MUL", "_gate")
    b.op("OUT")
    b.op("LD", "_or")
    b.op("MUL", "_gate")
    b.op("OUTR")


def env_midpoint(b, name, flag, v_low, tau_low, tau_high, n):
    """74123 /Q + diode empty the cap, the two-resistor string refills it: CON = (5 + Vc) / 2"""
    b.op("LD", flag)
    b.op("CMPI", imm=q(0.5))
    rc_to(b, name + "_c", v_low, tau_low / n, 5.0, tau_high / n)
    b.op("ADDI", imm=q(5.0))
    b.op("MULI", imm=q(0.5))
    b.op("ST", "_con")
    gain(b, name + "_g", "_con")


def flag(b, name):
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", name)


# ------------------------------------------------------------------------------------------------ engine 0
def subroc_0():
    """engine 0: noise B, MY SHIP EXP (sheet 4 top, mono), HIT (sheet 5 top, stereo)"""
    b = Board("subroc_0")
    N = 6
    for n in ("eh_c", "el_c", "ht_c"):
        b.init(n, 5.0)
    b.noise(0, 6.0)                                         # U58 MM5837
    b.op("MULI", imm=q(NOISE_B))
    b.op("ST", "nb")

    # SHIP EXP: U39a (R220 47K, C82 4.7u) /Q; its /Q falling fires U54 (R340 47K, C118 22u)
    oneshot(b, "eh", PC, 2, w123(47e3, 4.7e-6))
    flag(b, "eh_on")
    b.op("SUB", "eh_q")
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
    flag(b, "el_on")
    # HIT: U54b (R305 47K, C116 10u) /Q + D10 + R308 470R empty C117 1u; R307 1M / R306 1.2M from 5 V
    oneshot(b, "ht", PC, 3, w123(47e3, 10e-6))
    flag(b, "ht_on")

    def s0():                                               # D6 + R225 10K empty C144 .68u; R299 + R300 470K
        env_midpoint(b, "eh", "eh_on", 0.7, 10e3 * 0.68e-6, 940e3 * 0.68e-6, N)

    def s1():                                               # D9 + R303 470R empty C114 2.2u; R301 + R302 1M
        env_midpoint(b, "el", "el_on", 0.7, 470 * 2.2e-6, 2e6 * 2.2e-6, N)

    def s2():                                               # HIT CON = the R307 / R306 tap: 0.545 Vc + 2.27
        b.op("LD", "ht_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "ht_c", 0.7, 470 * 1e-6 / N, 5.0, 2.2e6 * 1e-6 / N)
        b.op("MULI", imm=q(1 - 1 / 2.2))
        b.op("ADDI", imm=q(5.0 / 2.2))
        b.op("ST", "_con")
        gain(b, "ht_g", "_con")

    def s3():
        dis_gain(b, "hd", H, DAC_HIT, N)

    def s4():
        pan(b, "hp", H, G_TRIM)

    rr(b, [s0, s1, s2, s3, s4, lambda: None])

    # SHIP EXP audio: MFB R277 4.7K / R276 2.7K / C103 C102 .01u / R274 220K (819 Hz, Q 5.66, -23.4) -> R336 10K /
    # R337 3.3K -> U61a; Sallen-Key R267 / R270 15K, C101 / C100 .039u, K 2.5 (272 Hz, Q 2) -> R334 10K / R335 3.3K ->
    # U61b; U57 (R315 150K: R339 220K / R338 100K) -> U36 x -(R211 120K / R244 100K)
    b.filter2("ehf", "nb", 819.4, 1 / 5.66, "bp")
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
    b.op("MULI", imm=q(-1.5))
    b.op("MACI", "eh_o", imm=q(-150 / 220))
    clamp(b)
    b.op("MULI", imm=q(-1.2))
    clamp(b)
    b.op("ST", "sx")

    # HIT audio: O/U CONT (byte 3 bit 7) picks (4053 U46) the Sallen-Key R194 / R193 15K, C146 / C71 .047u, K 2.5 (226
    # Hz, Q 2) or the MFB R204 5.1K / R203 12K / C74 C75 .047u / R200 100K (179 Hz, Q 2.64, -9.8) -> R201 10K / R202 100K;
    # -> R264 / R262 100K -> U44a (envelope) -> R243 68K / R242 100K -> U44b (DIS) -> U9 (VR3) -> pan
    b.filter2("hx", "nb", 1 / (6.2832 * 15e3 * 0.047e-6), 0.5)
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("ST", "hx")
    b.filter2("hy", "nb", 179.0, 1 / 2.64, "bp")
    b.op("MULI", imm=q(-9.8 * 100 / 110))
    clamp(b)
    b.op("BIT", 1, b.src(H, 7))
    b.op("LDF", "hx")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "_x")
    apply(b, "_x", "_x", "ht_g")
    b.op("MULI", imm=q(100 / 168))
    b.op("MUL", "hd_g")
    clamp(b)
    b.op("ST", "hit")
    b.op("MUL", "hp_l")
    clamp(b)                                                # side amps U34 (x -2.7) at the rail
    b.op("ST", "hit_l")
    b.op("LD", "hit")
    b.op("MUL", "hp_r")
    clamp(b)
    b.op("ST", "hit_r")

    output(b, [("sx", 1.0), ("hit_l", 1.0)], [("sx", 1.0), ("hit_r", 1.0)])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 1
def subroc_1():
    """engine 1: noise, ENEMY TORPEDO (sheet 5), ENEMY FIGHTER / MISSILE (sheet 6), stereo"""
    b = Board("subroc_1")
    N = 7
    b.noise(1, 6.0)
    b.op("ST", "na")
    # TORPEDO motor: U31 555 (5 V; R167 2.2K, R164 10K, C53 3.3u: ~20 Hz) -> C57 10u / R166 22K -> U30 x -(R165 68K / 22K)
    ne555(b, "u31", 5.0 * 2 / 3, 5.0, 12.2e3 * 3.3e-6, 10e3 * 3.3e-6)
    b.op("LD", "u31_v")
    b.op("RC", "u31_dc", imm=q(kexp(10e-6 * 22e3)))
    b.op("LD", "u31_v")
    b.op("SUB", "u31_dc")
    b.op("MULI", imm=q(-68 / 22))
    clamp(b)
    b.op("ADDI", imm=q(0.6))
    b.op("ST", "tu")                                        # D4 clamps J below U30 + 0.6 V
    # noise B -> R206 4.7K / C77 .01u -> Sallen-Key (R205 / R198 15K, C72 .033u to the output, C73 .033u, K 2.5): p =
    # C73, c = C72 (J - out); out = 2.5 p, J = out + c
    b.op("LD", "na")
    b.op("MULI", imm=q(NOISE_B))
    b.op("RC", "tn", imm=q(kexp(4.7e3 * 0.01e-6)))
    k = dt() / (15e3 * 0.033e-6)
    b.op("LD", "tp")
    b.op("MULI", imm=q(2.5))
    b.op("ST", "_o")                                        # out
    b.op("ADD", "tc")
    b.op("ST", "_j")                                        # J
    b.op("SUB", "tu")
    b.op("MAXI", imm=0)
    b.op("ST", "_x")
    b.op("LD", "_j")
    b.op("SUB", "_x")
    b.op("ST", "_j")                                        # J clamped (D4 charges C72)
    b.op("SUB", "_o")
    b.op("ST", "tc")
    b.op("LD", "_j")
    b.op("SUB", "tp")
    b.op("ST", "_d")                                        # J - p
    b.op("LD", "tn")
    b.op("SUB", "_j")
    b.op("SUB", "_d")
    b.op("MULI", imm=q(k))
    b.op("ADD", "tc")
    b.op("ST", "tc")                                        # C72: (Vs - J) / R205 - (J - p) / R198
    b.op("LD", "_d")
    b.op("MULI", imm=q(k))
    b.op("ADD", "tp")
    b.op("ST", "tp")                                        # C73: (J - p) / R198
    b.op("LD", "tp")
    b.op("MULI", imm=q(2.5))
    clamp(b)
    b.op("MULI", imm=q(10 / 110))                           # R197 100K / R196 10K -> U32 (T-DIS) -> U9 (VR4)
    b.op("MUL", "td_g")
    clamp(b)
    b.op("ST", "tor")

    # FIGHTER: U6 555 (5 V; R24 39K + D1 charge, R20 6.8K discharge, C1 2.2u: ~10 Hz saw) -> U7 follower = VCO in:
    # R23 30K / R26 3.9K / C4 .039u, Schmitt R31 47K / R30 120K -> C3 -> MFB R25 120K / R27 100K / C6 C7 .01u / R32 47K
    # (314 Hz, Q 0.46, -0.196) -> U20a (F-DIS) -> U9 x -(R47 200K / R43 100K)
    ne555(b, "u6", 5.0 * 2 / 3, 4.3, 39e3 * 2.2e-6, 6.8e3 * 2.2e-6)
    lo, hi = schmitt(47e3, 120e3)
    vco(b, "fv", "u6_v", 30e3, 3.9e3, 0.039e-6, lo, hi)
    b.filter2("ff", "fv_v", 314.0, 2.17, "bp")
    b.op("MULI", imm=q(-0.196))
    b.op("MUL", "fd_g")
    clamp(b)
    b.op("ST", "fig")

    # MISSILE: U19 555 (12 V; R97 4.7K + D3 charge, R93 1.2K discharge, C23 10u: ~22 Hz) -> U18 -> R94 15K / R95 3.3K ->
    # Q2 (R98 100R + R96 1.5K || Q2 at the C70 / C69 .022u junction); noise C -> R266 100K -> U35 bridged-T (R195 47K)
    # -> R343 47K / C145 .01u -> U20b (M-DIS) -> U9 x -(R51 330K / R50 100K)
    ne555(b, "u19", 8.0, 11.3, 4.7e3 * 10e-6, 1.2e3 * 10e-6)
    b.op("LD", "na")
    b.op("MULI", imm=q(NOISE_C))
    b.op("ST", "nc")
    bt(b, "mt", "nc", 100e3, 47e3, 0.022e-6, "mt_kg")
    clamp(b)
    b.op("RC", "mtl", imm=q(kexp(47e3 * 0.01e-6)))
    b.op("MUL", "md_g")
    clamp(b)
    b.op("ST", "mis")

    def s_mkg():                                            # Q2: R2 = 0.1 + 0.39 / (1.5 u + 0.26) kOhm (Rce = 26 mV / Ib)
        ib_units(b, "u19_v", 3.3 / 18.3, 15e3 * 3.3e3 / 18.3e3)
        b.op("MULI", imm=q(1.5))
        b.op("ADDI", imm=q(0.26))
        b.op("RCP")
        b.op("MULI", imm=q(0.39))
        b.op("ADDI", imm=q(0.1))
        b.op("RCP")
        b.op("MULI", imm=q(dt() / (0.022e-6 * 1e3)))
        b.op("ST", "mt_kg")

    rr(b, [lambda: dis_gain(b, "td", T, DAC_TFM, N), lambda: dis_gain(b, "fd", F, DAC_TFM, N),
           lambda: dis_gain(b, "md", M, DAC_TFM, N), lambda: pan(b, "tp_", T, G_TRIM),
           lambda: pan(b, "fp", F, -2.0), lambda: pan(b, "mp", M, -3.3), s_mkg])

    for v, p in (("tor", "tp_"), ("fig", "fp"), ("mis", "mp")):
        b.op("LD", v)
        b.op("MUL", p + "_l")
        clamp(b)                                            # side amps U34 / U22 (x -2.7) at the rail
        b.op("ST", v + "_l")
        b.op("LD", v)
        b.op("MUL", p + "_r")
        clamp(b)
        b.op("ST", v + "_r")
    output(b, [("tor_l", 1.0), ("fig_l", 1.0), ("mis_l", 1.0)], [("tor_r", 1.0), ("fig_r", 1.0), ("mis_r", 1.0)])
    return b.finish()


# ------------------------------------------------------------------------------------------------ engine 2
def subroc_2():
    """engine 2: noise D, MY FIRE (sheet 3 top), ALARM (sheet 4 bottom), PROLOGUE (sheet 3 bottom); mono"""
    b = Board("subroc_2")
    N = 3
    b.noise(2, 6.0)
    b.op("ST", "na")
    b.op("MULI", imm=q(NOISE_D))
    b.op("ST", "nd")

    # FIRE: U38a (R217 47K, C81 2.2u; cleared while FIRE SELECT is low) and /FIRE TRIG itself (7417) fire U38b (R218
    # 47K, C80 1u) at the trigger and again at U38a's end; U38b Q + R219 330R + D8 charge C135 6.8u, R332 100K bleeds it
    oneshot(b, "fa", PC, 0, w123(47e3, 2.2e-6))
    b.op("FAND", 0, b.src(PC, 1))
    flag(b, "fa_on")
    b.op("BIT", 1, b.src(PC, 1))
    b.op("LDI", imm=0)
    b.op("STF", "fa_t")
    b.op("LD", "fa_q")                                      # U38a end: fa_on 1 -> 0
    b.op("SUB", "fa_on")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=q(w123(47e3, 1e-6)))
    b.op("STF", "fb_t")
    b.op("LD", "fa_on")
    b.op("ST", "fa_q")
    oneshot(b, "fb", PC, 0, w123(47e3, 1e-6))
    flag(b, "fb_on")
    # ALARM: /ALARM TRIG U39b (R223 47K, C83 3.3u) -> 7417 -> the 4016 U48 output gate
    oneshot(b, "al", PC, 4, w123(47e3, 3.3e-6))
    flag(b, "al_on")

    def s0():                                               # FIRE envelope + Q4 (R326 15K / R329 3.3K = Zaxxon CANNON)
        b.op("LD", "fb_on")
        b.op("CMPI", imm=q(0.5))
        rc_to(b, "fe", 4.3, 330 * 6.8e-6 / N, 0.0, 100e3 * 6.8e-6 / N)
        gq(b, "fe", 1.0)                                    # R2 = 0.1 + 1.5 / (1 + 1.5 Gq) kOhm
        b.op("MULI", imm=q(1.5))
        b.op("ADDI", imm=ONE)
        b.op("RCP")
        b.op("MULI", imm=q(1.5))
        b.op("ADDI", imm=q(0.1))
        b.op("RCP")
        b.op("MULI", imm=q(dt() / (6800e-12 * 1e3)))
        b.op("ST", "f2_kg")

    def s1():                                               # CON = 2.7 V (R328 33K / R331 27K) x 1.839 - (R333 47K /
        b.op("LD", "fe")                                    # R330 56K) Venv
        b.op("MULI", imm=q(-47 / 56))
        b.op("ADDI", imm=q(6 * 27 / 60 * (1 + 47 / 56)))
        b.op("ST", "_con")
        gain(b, "fi_g", "_con")

    def s2():                                               # PROLOGUE: IC50 555 (12 V; R295 10K, R296 5.1K, C109 10u: 7 Hz)
        ne555(b, "u50", 8.0, 12.0, 20.2e3 * 10e-6 / N, 5.1e3 * 10e-6 / N)
        b.op("LD", "u50_s")                                 # output rising -> C110 / R278 pulse -> 4016s sample noise A
        b.op("SUB", "u50_p")                                # (x -1, U47) onto C106 .068u through R284 10K (8.5 % per
        b.op("CMPI", imm=q(0.5))                            # pulse)
        b.op("LD", "na")
        b.op("MULI", imm=-ONE)
        b.op("SUB", "ph")
        b.op("MULI", imm=q(0.085))
        b.op("ADD", "ph")
        b.op("STF", "ph")
        b.op("LD", "u50_s")
        b.op("ST", "u50_p")
        b.op("LD", "ph")
        b.op("ADDI", imm=q(6.0))
        b.op("MAXI", imm=q(0.5))
        b.op("MINI", imm=q(10.5))
        b.op("ST", "pv_in")

    rr(b, [s0, s1, s2])

    # FIRE audio: noise D -> FIRE SELECT high: U59d bridged-T (R320 10K, R322 220K, C131 / C132 .047u, R324 100R: 722 Hz
    # Q 23), low: U59c bridged-T (R321 10K, R323 47K, C133 / C134 6800p, R325 100R + R327 1.5K || Q4) -> 4053 U46 ->
    # R259 200K / R258 100K -> U32 (CON) -> U36 x -(R209 82K / R345 100K)
    b.op("LDI", imm=q(dt() / (100 * 0.047e-6)))
    b.op("ST", "f1_kg")
    bt(b, "f1", "nd", 10e3, 220e3, 0.047e-6, "f1_kg")
    clamp(b)
    b.op("ST", "f1o")
    bt(b, "f2", "nd", 10e3, 47e3, 6800e-12, "f2_kg")
    clamp(b)
    b.op("BIT", 0, b.src(PC, 1))
    b.op("LDF", "f1o")
    b.op("MULI", imm=q(1 / 3))
    b.op("MUL", "fi_g")
    clamp(b)
    b.op("MULI", imm=q(-0.82))
    b.op("ST", "fire")

    # ALARM audio: U56 555 (5 V; R311 470R + D12 charge, R313 680R discharge, C120 .68u) / U55 (R310 820R + D11, R312
    # 1K, C119 .68u) timing caps -> U57 followers -> ALARM SELECT (4053 U46: high = U56) -> 4016 gate -> U36 x -(R212
    # 68K / R215 100K)
    ne555(b, "u56", 5.0 * 2 / 3, 4.3, 470 * 0.68e-6, 680 * 0.68e-6)
    ne555(b, "u55", 5.0 * 2 / 3, 4.3, 820 * 0.68e-6, 1e3 * 0.68e-6)
    b.op("BIT", 0, b.src(PC, 5))
    b.op("LD", "u55_v")
    b.op("LDF", "u56_v")
    b.op("ADDI", imm=q(-2.5))
    b.op("MUL", "al_on")
    b.op("MULI", imm=q(-0.68))
    b.op("ST", "alarm")

    # PROLOGUE audio: VCO U49 (R286 150K / R291 68K / C111 6800p, Schmitt R297 51K / R293 100K) on the held level ->
    # U49b x -(R287 10K / R289 33K) -> 4016 (on while /PROLOGUE is low) -> U36 x -(R341 68K / R216 100K)
    lo, hi = schmitt(51e3, 100e3)
    vco(b, "pv", "pv_in", 150e3, 68e3, 6800e-12, lo, hi)
    b.op("LD", "pv_v")
    b.op("RC", "pv_dc", imm=q(kexp(2.2e-6 * 33e3)))
    b.op("LD", "pv_v")
    b.op("SUB", "pv_dc")
    b.op("MULI", imm=q(-10 / 33 * -0.68))
    b.op("ST", "prol")
    b.op("BIT", 0, b.src(PC, 6))
    b.op("LDI", imm=0)
    b.op("STF", "prol")

    output(b, [("fire", 1.0), ("alarm", 1.0), ("prol", 1.0)], [("fire", 1.0), ("alarm", 1.0), ("prol", 1.0)])
    return b.finish()


def subroc():
    """three engines at the turbo clock set"""
    return [subroc_0(), subroc_1(), subroc_2()]
