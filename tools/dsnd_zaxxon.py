"""dsnd_zaxxon.py - Zaxxon sound (834-0214 IC Board A sheets 11 / 12 = Zaxxon manual PDF pages 123 / 124) as a
dsnd_engine program. Facts and part values: Claude/sega82_schematic_facts.md (Zaxxon, "Sound traced").

Sources (board): byte 0 = 8255 port A, byte 1 = port B, byte 2 = port C; every trigger is active low.
Supplies +5 / +12 V, op-amps on +12 V with a 6 V reference; values are volts around the op-amp nodes.

  NOISE: MM5837 (white, +-6 V) -> path A: x -0.1, Sallen-Key low-pass (15K / 15K, .033u / .033u, K 2.5: 321.5 Hz,
    Q 2) -> MB4391 U15 (S-EXP). Path B: x -0.3, Sallen-Key (15K / 15K, .047u / .047u, K 2.5: 225.8 Hz, Q 2) ->
    R123 / R124 33K into the MB4391 input -> U13 (M-EXP).
  S-EXP / M-EXP: retriggerable 74123 (36K / 1u: 10.3 ms; 47K / 3.3u: 44 ms); /Q empties the envelope cap through a
    diode (to ~0.8 V: 1K x 2.2u; 470R x 1u); it refills from 5 V through 940K (x 2.2u) / 2M (x 1u). CON = (5 + Vcap)
    / 2 (U20 followers).
  MB4391: gain = 4.46 / (1 + 2^(9.42 (Vcon - 3.554))): shape from MAME's MC3340 netlist (same pin functions), knee and
    slope identified from the board's S-EXP recording (11.wav); 4.46 = the MC3340's +13 dB  #unverified.
  BATTLESHIP: LFO = U9b integrator (1.65u) falling 11.0 V/s, rising 111.6 V/s while Q4 conducts, U9c Schmitt 3.99 /
    7.52 V (~2.8 Hz); VCO = U10b integrator (.01u) at +-N / (60K C), N = 0.496 V lifted by the LFO through R92 30K into
    the U10a follower (R_eff 200R  #unverified: the board recording glides 133 -> 129 Hz), same Schmitt -> U10d square
    (0 / 10.5 V) -> 4016 (on while PA7 low) -> R191 47K / R192 4.7K.
  CANNON (PB7): 74123 (47K / 1u: 13.4 ms) charges C79 6.8u to 3.9 V via D9; decays through R127 100K (0.68 s).
    NOISE 2 (= path A's x -0.1 stage) -> R128 10K -> U12a with a bridged-T feedback (R129 47K across C81 / C82 .01u,
    T midpoint -> R130 100R -> R133 1.5K || Q6): H = -4.7 (1 + 2 Rs C s) / (Rf Rs C^2 s^2 + 2 Rs C s + 1) = -4.7 (LP +
    q BP), w0 = 1 / (C sqrt(Rf Rs)), q = 2 sqrt(Rs / Rf); as a Chamberlin state-variable filter. Q6 (base = Venv
    through R131 15K / R132 3.3K, no collector bias) as a conductance: Gq = 7.4 mS x 2^(3.75 (Venv - 3.68)),
    identified from the board's cannon recording (08.wav: band centre 4.9 kHz -> 2 kHz)  #unverified. -> C83 ->
    R134 / R135 100K into the MB4391 input -> U13 (1 / 2 / 15), CON = 4.8 V - Venv (U12c) -> R200 47K / R201 3.9K.
  SHOT (PC0): 74123 (18K / 2.2u: 11.5 ms); /Q -> R144 560R pulls X1 to 0.73 V and empties W (C89 .68u || R148 2.2M,
    rest 5.906 V, recovery 0.76 s) through D10. Z = (9.449 + W) / 1.787 plus X1's edges through C88 .047u (26 ms).
    CONT = 6 - 5.893 (Z - 6) (U19d, U19a), 0.75 .. 10.5 V (an LM324 sinking the 555's internal 8 V / 3.3K CONT
    divider, ~2 mA, sits ~0.75 V above ground) -> U18 555 (charge 20K / discharge 10K, C90 3.3u, thresholds
    CONT and CONT / 2). 555 out (0 / 10.5 V) -> R153 2.7K, R154 8.2K to CONT, R155 820R and C91 15u to ground, 33K
    load: node N = 0.2126 Vo + 0.0700 CONT, tau 8.61 ms. VCO U19b / U19c: ramp 4.511 .. 7.117 V, up N x 18180 V/s
    (Q7 on), down N x 15150 V/s (~3170 Hz / V). U19c (0 / 10.5 V) -> R164 1M / R165 220K || MB4391 input
    -> U16 (1 / 2 / 15), CON = W (U20a) -> R203 39K / R204 8.2K.
  BASE MISSILE (PA5): 74123 U22 (36K / 15u: 154 ms) empties C49 15u through D2 / R58 470R; refill from 5 V through
    R59 + R60 220K (6.6 s); CON = (5 + Vc49) / 2 (U20b). NOISE 2 -> Sallen-Key low-pass (R61 / R62 15K, C137 / C50
    .022u, gain 1.5: 482 Hz, Q 0.67) -> C51 -> U14 (5 / 6 / 11) -> R183 39K / R184 8.2K.
  HOMING MISSILE (PA4): U5b astable (R42 51K to 6 V, R43 100K: thresholds 3.97 / 7.52 V; R44 6.8K, C43 6.8u: ~15 Hz)
    -> U4d -> U4b (x -0.147, + NOISE 1 x -0.05 via C44 / R46 200K) -> C46 33u (3.3K: 0.11 s) -> U6 555 CONT (5 V,
    R48 47K, R49 68K, C45 .01u: ~790 Hz before the noise; the noise on CONT makes the cap cross early, the board
    recording sits at ~1020 Hz). Out -> R51 12K / R52 3.3K -> C47 -> 4016 (on while PA4 low) -> R180 22K / R181 27K.
  LASER (PA6): U7 555 on 12 V, free running: C53 10u charges through R65 5.1K + D3 (51 ms), discharges through R66
    22K (0.22 s) between 4 and 8 V -> U8a -> VCO U8b / U8c (R67 120K, R68 / R69 51K, R70 47K via Q3, C138 .01u, Schmitt
    R72 51K / R73 100K): ~71 Hz / V, sweeps ~570 -> 290 Hz -> R75 10K / R76 2.2K -> C55 -> 4016 (on while PA6 low)
    -> R186 47K / R187 8.2K.
  ALARMS (PC2 / PC3): 74123 U46 a / b (47K / 10u: 134 ms) gate 7426 open-collector NANDs with the 74393 U49 outputs
    1QD (alarm 2) / 1QC (alarm 3) of the U50 556 clock onto R171 1K (12 V); U12d (R172 1.5K, R173 330K || C99 .01u)
    rails it: 0 / 10.5 V square while a gated tone bit is high -> R206 68K / R207 1K -> C24. Clock: R168 470R / R169
    120R / C97 .1u gives 20.3 kHz on paper; the board recordings (21.wav 1133 Hz, 20.wav 2266 Hz) put it at 18.13 kHz
    (the 556's discharge resistance and switching delays are comparable with R169 at this speed).
  PLAYER SHIP (PA0-3): PA0 / PA1 -> 7406 (R10 / R11 2.2K to 12 V) -> R12 68K / R16 100K into R13 82K (12 V), R15
    56K, R14 36K -> C25 15u (~0.56 s) -> U8d -> MCD-725H LED + R17 390R: 19.6 / 13.3 / 8.4 / 2.3 mA for PA1 PA0 = 00 /
    01 / 10 / 11. NOISE 1 -> U4a (x -0.05) -> C28 -> R20 10K into the T of a bridged-T on U5a (R21 470K across C26 /
    C27 .01u, T -> the MCD-725H photoresistor to 6 V): band-pass H = -sC Rf / Ri / (s^2 C^2 Rf + 2 s C + G), G = 1 /
    R20 + 1 / R_ldr: peak gain Rf / 2 Ri = 23.5 and bandwidth 2 / (C Rf) = 68 Hz at every pitch, f0 = sqrt(G / Rf)
    / (2 pi C). With s = sqrt(G Rf): q = 2 / s, f1 = s / (Rf C FS), gain 47 / s on the Chamberlin BP output.
    Photoresistor = 22 kohm.mA / I_led (CdS, gamma 1)  #unverified: the board recordings 05.wav (619 Hz) and 04.wav
    (~330 Hz), both ~68 Hz wide, give 1.64K and 9.8K, i.e. 13.3 mA and 2.26 mA under that law (730 / 619 / 509 / 330
    Hz for the four states). U5a -> Sallen-Key (100K / 100K, 2200p / 2200p, K 2: 723 Hz, Q 1) -> R26 12K / R27 3.3K ->
    U14 (1 / 2 / 15) -> R174 15K / R175 22K; and -> Sallen-Key (100K, 3300p, K 2: 482 Hz, Q 1) -> R40 12K / R41 3.3K
    -> U15 (1 / 2 / 15) -> R177 15K / R178 22K. CON: 74LS139 U32 (A = PA2, B = PA3): Y0 (PA3 PA2 = 00) -> 7417 empties
    C34 .68u (R28 1K), Y1 (01) -> C35; each refills from 6 V through R29 + R30 220K (0.30 s); CON = (6 + Vc) / 2
    (U11c -> U14, U11b -> U15).
  MB4391 input impedance = MB_RIN (high; every divider into an input goes through mb_div()) #unverified. The board's
    input dividers (R164 1M / R165 220K, R134 / R135 100K, R123 / R124 33K) only make sense into a high-impedance
    input. The MC3340's 20K input resistor (MB_RIN 20.5e3 until 2026-11-15) left SHOT at 0.7 % of full scale:
    missing on hardware.
  MIXER: channel -> 51K -> bus 5J -> R209 10K into U11 (R210 82K): 11 channels of ~56K on the bus; full scale = 5 V at
    U11.
"""
import dsnd
from dsnd import Board, q

ONE = q(1.0)
PA, PB, PC = 0, 1, 2


def dt():
    return 1.0 / dsnd.FS


def kexp(tau):
    import math
    return 1.0 - math.exp(-dt() / tau)


MB_RIN = 1e9        # MB4391 input impedance (see the docstring); was 20.5e3 (MC3340) until 2026-11-15


def mb_div(r_top, r_bot):
    """divider r_top / (r_bot || MB4391 input)"""
    rb = r_bot * MB_RIN / (r_bot + MB_RIN)
    return rb / (r_top + rb)


def bus_gain(r_src):
    """volts at a channel's 51K input -> U11 output (inverting), with the other ~56K channels and R209 on the bus"""
    g = 10 / 56e3 + 1 / (51e3 + r_src) + 1 / 10e3
    return -8.2 * (1 / (51e3 + r_src)) / g


def falling(b, name, src, bit):
    """F = the source bit went 1 -> 0 since the last sample (active-low trigger)"""
    b.op("BIT", 0, b.src(src, bit))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "_now")
    b.op("LD", name + "_p")
    b.op("SUB", "_now")
    b.op("ST", "_e")
    b.op("LD", "_now")
    b.op("ST", name + "_p")
    b.op("LD", "_e")
    b.op("CMPI", imm=q(0.5))


def oneshot(b, name, src, bit, width):
    """retriggerable 74123: F = output active"""
    falling(b, name, src, bit)
    b.op("LDI", imm=q(width))
    b.op("STF", name + "_t")
    b.op("LD", name + "_t")
    b.op("ADDI", imm=q(-dt()))
    b.op("MAXI", imm=0)
    b.op("ST", name + "_t")
    b.op("CMPI", imm=q(dt() / 2))


def envelope(b, name, v_low, tau_low, tau_high):
    """after oneshot(): cap -> v_low (fast) while F, -> 5 V (slow) otherwise; acc = CON = (5 + cap) / 2"""
    b.op("LDI", imm=q(kexp(tau_high)))
    b.op("LDIF", imm=q(kexp(tau_low)))
    b.op("ST", "_k")
    b.op("LDI", imm=q(5.0))
    b.op("LDIF", imm=q(v_low))
    b.op("RCM", name + "_c", b.r("_k"))
    b.op("ADDI", imm=q(5.0))
    b.op("MULI", imm=q(0.5))
    b.op("ST", name + "_con")


def mb4391(b, out, inp, con):
    """out = inp x 4.46 y / (1 + y), y = 2^(-9.42 (CON - 3.554))"""
    b.op("LD", con)
    b.op("ADDI", imm=q(-3.554))
    b.op("MULI", imm=q(-9.42))
    b.op("MINI", imm=q(6.0))                                # y <= 64: gain within 1.5 % of open, no Q24 overflow
    b.op("EXP")
    b.op("ST", "_y")
    b.op("ADDI", imm=ONE)
    b.op("RCP")
    b.op("MUL", "_y")
    b.op("MULI", imm=q(4.46))
    b.op("MUL", inp)
    b.op("ST", out)


def rc_to(b, reg, v_on, tau_on, v_off, tau_off):
    """reg -> v_on (tau_on) while F, -> v_off (tau_off) otherwise; acc = the new reg"""
    b.op("LDI", imm=q(kexp(tau_off)))
    b.op("LDIF", imm=q(kexp(tau_on)))
    b.op("ST", "_k")
    b.op("LDI", imm=q(v_off))
    b.op("LDIF", imm=q(v_on))
    b.op("RCM", reg, b.r("_k"))


def ne555(b, name, cont, v_ch, tau_ch, tau_dis):
    """555 astable: name_v (timing cap) -> v_ch (tau_ch) while name_s (output high), -> 0 (tau_dis) otherwise;
    output low at name_v >= CONT, high at name_v <= CONT / 2. cont = register or constant volts"""
    b.op("LD", name + "_s")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=q(kexp(tau_dis)))
    b.op("LDIF", imm=q(kexp(tau_ch)))
    b.op("ST", "_k")
    b.op("LDI", imm=0)
    b.op("LDIF", imm=q(v_ch))
    b.op("RCM", name + "_v", b.r("_k"))
    if isinstance(cont, str):
        b.op("SUB", cont)
    else:
        b.op("ADDI", imm=q(-cont))
    b.op("CMPI", imm=0)
    b.op("LDI", imm=0)
    b.op("STF", name + "_s")
    if isinstance(cont, str):
        b.op("LD", cont)
        b.op("MULI", imm=q(0.5))
    else:
        b.op("LDI", imm=q(cont / 2))
    b.op("SUB", name + "_v")
    b.op("CMPI", imm=0)
    b.op("LDI", imm=ONE)
    b.op("STF", name + "_s")


def mix(b, gain):
    b.op("MULI", imm=q(gain))
    b.op("ADD", "mix")
    b.op("ST", "mix")


def schmitt_osc(b, name, rise, fall, lo=3.99, hi=7.52):
    """integrator + Schmitt + switch transistor: name_v ramps up at rise (register, V / sample) while name_up, down at
    fall (register) otherwise, between lo and hi; name_up = the Schmitt output (1.0 high)"""
    b.op("LD", name + "_up")
    b.op("CMPI", imm=q(0.5))
    b.op("LD", fall)
    b.op("LDF", rise)
    b.op("ADD", name + "_v")
    b.op("ST", name + "_v")
    b.op("CMPI", imm=q(hi))                                 # above hi: Schmitt goes low (transistor off, falling)
    b.op("LDI", imm=0)
    b.op("STF", name + "_up")
    b.op("LD", name + "_v")
    b.op("CMPI", imm=q(lo))
    b.op("NOT")                                             # below lo: Schmitt goes high (rising)
    b.op("LDI", imm=ONE)
    b.op("STF", name + "_up")


def zaxxon():
    """three engines: dsnd_0 = noise, explosions, base missile, cannon, battleship; dsnd_1 = shot, homing missile,
    laser, alarms; dsnd_2 = player ship"""
    return [zaxxon_0(), zaxxon_1(), zaxxon_2()]


def zaxxon_2():
    """engine 2: PLAYER SHIP"""
    b = Board("zaxxon_2")
    for n, v in (("sh_n2", 2.18), ("sh_s", 6.9 / 4), ("shc_c", 6.0), ("shd_c", 6.0)):
        b.init(n, v)
    b.op("LDI", imm=0)
    b.op("ST", "mix")
    b.noise(0, 6.0)                                         # NOISE 1 -> U4a (x -0.05)
    b.op("MULI", imm=q(-0.05))
    b.op("ST", "sh_in")
    # throttle DAC (PA0 / PA1 through the 7406s; linear in the two bits) -> C25 -> U8d -> LED
    b.op("BIT", 0, b.src(PA, 0))
    b.op("LDI", imm=q(8.92))
    b.op("LDIF", imm=q(6.49))
    b.op("ST", "_t")
    b.op("BIT", 0, b.src(PA, 1))
    b.op("LD", "_t")
    b.op("ADDI", imm=q(-(8.92 - 4.59)))
    b.op("STF", "_t")
    b.op("LD", "_t")
    b.kreg("sh_nk", kexp(0.56), "F")
    b.op("RCM", "sh_n2", b.r("sh_nk"))
    b.op("ADDI", imm=q(-1.3))                               # LED: (V - 1.3) / 390 mA; G (mS) = 0.1 + I / 22
    b.op("MAXI", imm=0)
    b.op("MULI", imm=q(470 / 0.39 / 22 / 16))
    b.op("ADDI", imm=q(470 * 0.1 / 16))
    b.op("ST", "sh_u")                                      # u = G Rf / 16 (G Rf reaches 470: Q24 range)
    b.op("LD", "sh_s")                                      # one Newton step per sample: sh_s = sqrt(u) = s / 4
    b.op("RCP")
    b.op("ST", "sh_rs")
    b.op("MUL", "sh_u")
    b.op("ADD", "sh_s")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "sh_s")
    b.op("MULI", imm=q(4 / (470e3 * 0.01e-6 * dsnd.FS)))    # f1 = s / (Rf C FS)
    b.op("ST", "sh_f")
    b.op("LD", "sh_rs")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "sh_q")                                      # q = 2 / s
    b.op("LD", "sh_bp")                                     # Chamberlin SVF
    b.op("MUL", "sh_f")
    b.op("ADD", "sh_lp")
    b.op("ST", "sh_lp")
    b.op("LD", "sh_bp")
    b.op("MUL", "sh_q")
    b.op("ST", "_t")
    b.op("LD", "sh_in")
    b.op("SUB", "sh_lp")
    b.op("SUB", "_t")
    b.op("MUL", "sh_f")
    b.op("ADD", "sh_bp")
    b.op("ST", "sh_bp")
    b.op("MUL", "sh_rs")
    b.op("MULI", imm=q(-47.0 / 4))                          # U5a = -(47 / s) BP
    b.op("MAXI", imm=q(-4.5))
    b.op("MINI", imm=q(4.5))
    b.op("ST", "sh_o")
    # envelopes: 74LS139 Y0 (PA3 PA2 = 00) -> C34, Y1 (01) -> C35; CON = (6 + Vc) / 2
    b.op("BIT", 1, b.src(PA, 2))                            # F = !PA2 & !PA3
    b.op("FAND", 1, b.src(PA, 3))
    rc_to(b, "shc_c", 0.0, 1e3 * 0.68e-6, 6.0, 440e3 * 0.68e-6)
    b.op("ADDI", imm=q(6.0))
    b.op("MULI", imm=q(0.5))
    b.op("ST", "shc_con")
    b.op("BIT", 0, b.src(PA, 2))                            # F = PA2 & !PA3
    b.op("FAND", 1, b.src(PA, 3))
    rc_to(b, "shd_c", 0.0, 1e3 * 0.68e-6, 6.0, 440e3 * 0.68e-6)
    b.op("ADDI", imm=q(6.0))
    b.op("MULI", imm=q(0.5))
    b.op("ST", "shd_con")
    # path C: 723 Hz -> U14 -> R174 / R175; path D: 482 Hz -> U15 -> R177 / R178
    b.filter2("shc_f", "sh_o", 723.4, 1.0)
    b.op("MULI", imm=q(2.0 * mb_div(12e3, 3.3e3)))          # K 2, R26 12K / (R27 3.3K || MB4391 input)
    b.op("ST", "shc_f")
    mb4391(b, "shc_o", "shc_f", "shc_con")
    mix(b, 22 / 37 * bus_gain(15e3 * 22e3 / 37e3))
    b.filter2("shd_f", "sh_o", 482.3, 1.0)
    b.op("MULI", imm=q(2.0 * mb_div(12e3, 3.3e3)))          # K 2, R40 12K / R41 3.3K
    b.op("ST", "shd_f")
    mb4391(b, "shd_o", "shd_f", "shd_con")
    mix(b, 22 / 37 * bus_gain(15e3 * 22e3 / 37e3))

    b.output("mix", 1 / 5.0)
    return b.finish()


def zaxxon_0():
    b = Board("zaxxon_0")
    for n in ("sexp", "mexp"):
        b.init(n + "_c", 5.0)
        b.init(n + "_p", 1.0)
    b.init("lfo_v", 5.0)
    for n, v in (("can_p", 1.0), ("can_q", 0.369), ("bm_p", 1.0), ("bm_c", 5.0)):
        b.init(n, v)
    b.init("vco_v", 5.0)

    b.op("LDI", imm=0)
    b.op("ST", "mix")

    # ---- noise paths
    b.noise(0, 6.0)
    b.op("ST", "nz")
    b.op("MULI", imm=q(-0.1))
    b.op("ST", "na_in")
    b.filter2("na", "na_in", 321.5, 0.5)
    b.op("MULI", imm=q(2.5))
    b.op("ST", "na")
    b.load("nz")
    b.op("MULI", imm=q(-0.3))
    b.op("ST", "nb_in")
    b.filter2("nb", "nb_in", 225.8, 0.5)
    b.op("MULI", imm=q(2.5 * mb_div(33e3, 33e3)))          # R123 / R124
    b.op("ST", "nb")

    # ---- S-EXP (PB4) -> U15
    oneshot(b, "sexp", PB, 4, 0.28 * 36e3 * 1e-6 * (1 + 0.7 / 36))
    envelope(b, "sexp", 0.8, 1e3 * 2.2e-6, 940e3 * 2.2e-6)
    mb4391(b, "sexp_o", "na", "sexp_con")
    mix(b, 8.2 / (15 + 8.2) * bus_gain(15e3 * 8.2e3 / 23.2e3))

    # ---- M-EXP (PB5) -> U13 (5 / 6 / 11)
    oneshot(b, "mexp", PB, 5, 0.28 * 47e3 * 3.3e-6 * (1 + 0.7 / 47))
    envelope(b, "mexp", 0.8, 470 * 1e-6, 2e6 * 1e-6)
    mb4391(b, "mexp_o", "nb", "mexp_con")
    mix(b, 47 / (8.2 + 47) * bus_gain(8.2e3 * 47e3 / 55.2e3))

    # ---- BATTLESHIP (PA7): LFO, VCO, 4016 gate
    c1, c2 = 1.65e-6, 0.01e-6
    b.op("LDI", imm=q(-0.5455 / 30e3 / c1 * dt()))
    b.op("ST", "lfo_fall")
    b.op("LDI", imm=q(((0.5455 - 0.1) / 2.2e3 - 0.5455 / 30e3) / c1 * dt()))
    b.op("ST", "lfo_rise")
    schmitt_osc(b, "lfo", "lfo_rise", "lfo_fall")
    b.op("LD", "lfo_v")                                     # N = 0.496 + 200R x (Vlfo - 0.496) / 30K
    b.op("ADDI", imm=q(-0.496))
    b.op("MULI", imm=q(200 / 30e3))
    b.op("ADDI", imm=q(0.496))
    b.op("MULI", imm=q(dt() / (60e3 * c2)))                 # slope = N / (60K C) per second
    b.op("ST", "vco_rise")
    b.op("MULI", imm=q(-1.0))
    b.op("ST", "vco_fall")
    schmitt_osc(b, "vco", "vco_rise", "vco_fall")
    b.op("LD", "vco_up")                                    # U10d square 0 / 10.5 V, AC around its mean
    b.op("MULI", imm=q(10.5))
    b.op("ADDI", imm=q(-5.25))
    b.op("ST", "bs")
    b.op("BIT", 1, b.src(PA, 7))                            # 4016 on while PA7 low
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("MUL", "bs")
    mix(b, 4.7 / 51.7 * bus_gain(47e3 * 4.7e3 / 51.7e3))

    # ---- BASE MISSILE (PA5) -> U14 (5 / 6 / 11)
    oneshot(b, "bm", PA, 5, 0.28 * 36e3 * 15e-6 * (1 + 0.7 / 36))
    rc_to(b, "bm_c", 0.7, 470 * 15e-6, 5.0, 440e3 * 15e-6)
    b.op("ADDI", imm=q(5.0))
    b.op("MULI", imm=q(0.5))
    b.op("ST", "bm_con")
    b.filter2("bmf", "na_in", 482.3, 1.5)                   # NOISE 2
    b.op("MULI", imm=q(1.5))
    b.op("ST", "bmf")
    mb4391(b, "bm_o", "bmf", "bm_con")
    mix(b, 8.2 / 47.2 * bus_gain(39e3 * 8.2e3 / 47.2e3))      # R183 / R184

    # ---- CANNON (PB7) -> U13 (1 / 2 / 15)
    oneshot(b, "can", PB, 7, 0.28 * 47e3 * 1e-6 * (1 + 0.7 / 47))
    rc_to(b, "can_v", 3.9, 330 * 6.8e-6, 0.0, 100e3 * 6.8e-6)
    b.op("ADDI", imm=q(-3.68))                              # Q6: Gq (mS) = 7.4 x 2^(3.75 (Venv - 3.68))
    b.op("MULI", imm=q(3.75))
    b.op("MINI", imm=q(1.5))
    b.op("EXP")
    b.op("MULI", imm=q(7.4))
    b.op("ADDI", imm=q(1 / 1.5))                            # + R133
    b.op("RCP")
    b.op("ADDI", imm=q(0.1))                                # + R130: Rs (kohm)
    b.op("MULI", imm=q(4 / 47))
    b.op("ST", "can_u")                                     # q^2 = 4 Rs / Rf
    b.op("LD", "can_q")                                     # one Newton step per sample: q = sqrt(q^2)
    b.op("RCP")
    b.op("ST", "_rq")
    b.op("MULI", imm=q(2 / (dsnd.FS * 0.01e-6 * 47e3)))     # f1 = w0 / FS = 2 / (FS C Rf q)
    b.op("ST", "can_f")
    b.op("LD", "_rq")
    b.op("MUL", "can_u")
    b.op("ADD", "can_q")
    b.op("MULI", imm=q(0.5))
    b.op("ST", "can_q")
    b.op("LD", "can_bp")                                    # Chamberlin SVF on NOISE 2
    b.op("MUL", "can_f")
    b.op("ADD", "can_lp")
    b.op("ST", "can_lp")
    b.op("LD", "can_bp")
    b.op("MUL", "can_q")
    b.op("ST", "_t")
    b.op("LD", "na_in")
    b.op("SUB", "can_lp")
    b.op("SUB", "_t")
    b.op("MUL", "can_f")
    b.op("ADD", "can_bp")
    b.op("ST", "can_bp")
    b.op("MUL", "can_q")
    b.op("ADD", "can_lp")
    b.op("MULI", imm=q(-4.7))
    b.op("MAXI", imm=q(-5.5))                               # U12a swing
    b.op("MINI", imm=q(5.5))
    b.op("MULI", imm=q(mb_div(100e3, 100e3)))               # R134 / R135
    b.op("ST", "can_in")
    b.op("LD", "can_v")
    b.op("MULI", imm=q(-1.0))
    b.op("ADDI", imm=q(4.8))
    b.op("ST", "can_con")
    mb4391(b, "can_o", "can_in", "can_con")
    mix(b, 3.9 / 50.9 * bus_gain(47e3 * 3.9e3 / 50.9e3))

    b.output("mix", 1 / 5.0)
    return b.finish()


def zaxxon_1():
    """engine 1: SHOT, HOMING MISSILE, LASER, ALARMS"""
    b = Board("zaxxon_1")
    for n, v in (("shot_p", 1.0), ("shot_w", 5.906), ("x1_c", 4.8), ("u18_v", 4.0), ("u18_s", 1.0), ("sv_v", 5.0),
                 ("hl_c", 5.0), ("u6_v", 2.0), ("u6_s", 1.0), ("u7_v", 6.0),
                 ("u7_s", 1.0), ("lv_v", 5.0), ("a2_p", 1.0), ("a3_p", 1.0)):
        b.init(n, v)
    b.op("LDI", imm=0)
    b.op("ST", "mix")
    b.noise(0, 6.0)                                         # NOISE 1 (MM5837)
    b.op("ST", "nz")

    # ---- HOMING MISSILE (PA4)
    b.op("LD", "hl_up")                                     # U5b astable: C43 -> 10.5 / 0 V through R44 6.8K
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=q(10.5))
    b.kreg("hl_k", kexp(6.8e3 * 6.8e-6), "F")
    b.op("RCM", "hl_c", b.r("hl_k"))
    b.op("CMPI", imm=q(7.52))
    b.op("LDI", imm=0)
    b.op("STF", "hl_up")
    b.op("LD", "hl_c")
    b.op("CMPI", imm=q(3.97))
    b.op("NOT")
    b.op("LDI", imm=ONE)
    b.op("STF", "hl_up")
    b.op("LD", "nz")                                        # U4b: -0.147 x C43 - 0.05 x NOISE 1, through C46 (0.11 s)
    b.op("MULI", imm=q(-0.05 / 0.147))
    b.op("ADD", "hl_c")
    b.op("MULI", imm=q(-0.147))
    b.op("SUB", "hl_hp")
    b.op("ST", "_t")
    b.op("MULI", imm=q(kexp(3.33e3 * 33e-6)))
    b.op("ADD", "hl_hp")
    b.op("ST", "hl_hp")
    b.op("LD", "_t")
    b.op("ADDI", imm=q(5.0 * 2 / 3))                        # U6 CONT: internal 3.33 V + AC
    b.op("MAXI", imm=q(0.5))
    b.op("ST", "u6_cont")
    ne555(b, "u6", "u6_cont", 5.0, 115e3 * 0.01e-6, 68e3 * 0.01e-6)
    b.op("BIT", 1, b.src(PA, 4))                            # 4016 on while PA4 low
    b.op("LDI", imm=0)
    b.op("LDIF", imm=q(0.216 * 3.8))                        # 555 high ~3.8 V (R50 3.3K pull-up) x R51 / R52
    b.op("ST", "_t")
    b.op("LD", "u6_s")
    b.op("ADDI", imm=q(-0.5))
    b.op("MUL", "_t")
    mix(b, 27 / 49 * bus_gain(22e3 * 27e3 / 49e3))          # R180 / R181

    # ---- LASER (PA6)
    ne555(b, "u7", 8.0, 11.4, 5.1e3 * 10e-6, 22e3 * 10e-6)  # C53: R65 + D3 up, R66 down, 4 .. 8 V
    b.op("LD", "u7_v")
    b.op("MULI", imm=q(6.472e-6 / 0.01e-6 * dt()))
    b.op("ST", "lv_rise")
    b.op("LD", "u7_v")
    b.op("MULI", imm=q(-dt() / (240e3 * 0.01e-6)))
    b.op("ST", "lv_fall")
    schmitt_osc(b, "lv", "lv_rise", "lv_fall", 3.97, 7.52)
    b.op("BIT", 1, b.src(PA, 6))                            # 4016 on while PA6 low
    b.op("LDI", imm=0)
    b.op("LDIF", imm=q(10.5 * 2.2 / 12.2))
    b.op("ST", "_t")
    b.op("LD", "lv_up")
    b.op("ADDI", imm=q(-0.5))
    b.op("MUL", "_t")
    mix(b, 8.2 / 55.2 * bus_gain(47e3 * 8.2e3 / 55.2e3))

    # ---- ALARMS (PC2 / PC3)
    b.op("LD", "al_ph")                                     # 74393 count / 16 at 18.13 kHz: 1QD = ph >= 1/2,
    b.op("ADDI", imm=q(18130 / 16 / dsnd.FS))               # 1QC = (ph mod 1/2) >= 1/4
    b.op("CMPI", imm=ONE)
    b.op("ADDI", imm=-ONE)
    b.op("STF", "al_ph")
    b.op("ADDI", imm=ONE)
    b.op("STNF", "al_ph")
    oneshot(b, "a2", PC, 2, 0.28 * 47e3 * 10e-6 * (1 + 0.7 / 47))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "a2_on")
    oneshot(b, "a3", PC, 3, 0.28 * 47e3 * 10e-6 * (1 + 0.7 / 47))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "a3_on")
    b.op("LD", "al_ph")
    b.op("CMPI", imm=q(0.5))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("MUL", "a2_on")                                    # alarm 2 AND 1QD
    b.op("ST", "_t")
    b.op("LD", "al_ph")
    b.op("CMPI", imm=q(0.5))
    b.op("ADDI", imm=q(-0.5))
    b.op("STF", "_x1")
    b.op("LD", "al_ph")
    b.op("LDF", "_x1")
    b.op("CMPI", imm=q(0.25))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("MUL", "a3_on")                                    # alarm 3 AND 1QC
    b.op("ADD", "_t")
    b.op("MINI", imm=ONE)                                   # wired OR: node low -> U12d output high
    b.op("MULI", imm=q(10.5 / 69))
    b.op("SUB", "al_c")                                     # C24 into the bus (~55 ms)
    b.op("ST", "_t")
    b.op("MULI", imm=q(kexp(1e-6 * 55.5e3)))
    b.op("ADD", "al_c")
    b.op("ST", "al_c")
    b.op("LD", "_t")
    mix(b, bus_gain(68e3 * 1e3 / 69e3))

    # ---- SHOT (PC0) -> U16 (1 / 2 / 15)
    oneshot(b, "shot", PC, 0, 0.28 * 18e3 * 2.2e-6 * (1 + 0.7 / 18))
    b.op("LDI", imm=q(4.8))                                 # X1 (R143 3.3K to 5 V; R144 560R to /Q)
    b.op("LDIF", imm=q(0.73))
    b.op("SUB", "x1_c")                                     # C88 coupling: X1 - Vc88, Vc88 follows (26 ms)
    b.op("ST", "_x1")
    b.op("MULI", imm=q(kexp(0.56e6 * 0.047e-6)))
    b.op("ADD", "x1_c")
    b.op("ST", "x1_c")
    rc_to(b, "shot_w", 1.3, 660 * 0.68e-6, 5.906, 1.117e6 * 0.68e-6)
    b.op("ADDI", imm=q(9.449))                              # Z = (9.449 + W) / 1.787 + C88 kick
    b.op("MULI", imm=q(1 / 1.787))
    b.op("ADD", "_x1")
    b.op("ADDI", imm=q(-6.0))                               # CONT = 6 - 5.893 (Z - 6)
    b.op("MULI", imm=q(-33 / 5.6))
    b.op("ADDI", imm=q(6.0))
    b.op("MAXI", imm=q(0.75))                               # LM324 sinking the 555's CONT divider (~2 mA) stays ~0.75 V up
    b.op("MINI", imm=q(10.5))
    b.op("ST", "cont")
    ne555(b, "u18", "cont", 12.0, 20e3 * 3.3e-6, 10e3 * 3.3e-6)    # C90 charges (20K) while high, discharges (10K)
    b.op("LD", "u18_s")                                     # node N -> 0.2126 Vo + 0.0700 CONT (8.61 ms)
    b.op("MULI", imm=q(0.2126 * 10.5))
    b.op("ST", "_t")
    b.op("LD", "cont")
    b.op("MULI", imm=q(0.0700))
    b.op("ADD", "_t")
    b.kreg("shot_nk", kexp(15e-6 / 1.74213e-3), "F")
    b.op("RCM", "shot_n", b.r("shot_nk"))
    b.op("MULI", imm=q(18180 * dt()))
    b.op("ST", "sv_rise")
    b.op("LD", "shot_n")
    b.op("MULI", imm=q(-15150 * dt()))
    b.op("ST", "sv_fall")
    schmitt_osc(b, "sv", "sv_rise", "sv_fall", 4.511, 7.117)
    b.op("LD", "sv_up")                                     # U19c 0 / 10.5 V, AC, R164 / R165 || MB4391 input
    b.op("ADDI", imm=q(-0.5))
    b.op("MULI", imm=q(10.5 * mb_div(1e6, 220e3)))
    b.op("ST", "shot_in")
    mb4391(b, "shot_o", "shot_in", "shot_w")
    mix(b, 8.2 / 47.2 * bus_gain(39e3 * 8.2e3 / 47.2e3))

    b.output("mix", 1 / 5.0)
    return b.finish()
