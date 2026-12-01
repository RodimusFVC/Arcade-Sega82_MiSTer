"""dsnd_congo.py - Congo Bongo Sound Board 834-5168 sheet 2 (Congo Bongo Schematics.pdf p17) drums as a dsnd_engine
program. Facts: Claude/sega82_schematic_facts.md (Congo Bongo).

Sources (board, congo): byte 0 = sound 8255 port B, byte 1 = port C. PC0 BASS DRUM, PC1 CONGA (L), PC2 CONGA (H),
PC3 RIM; PB1 GORILLA; PB0 SOU MUTE (amplifier mute, not modelled).

  Trigger: the PC bit drives a 7416 (open collector, 10K pull-up to 12 V); a 1 -> 0 edge releases it and the rising
    output, differentiated by the first capacitor (into R_a || the rest), passes a 1S2075 diode and a second coupling
    capacitor into the + input of a 3614 op-amp (bias ~7.1 V from 12 V; R_p to AC ground). Per drum (amplitude
    = 12 V x R_load / (10K + R_load), tau1, then x R_p / (R_c + R_p) through tau2):
      bass   C20 .068u / R22 47K, D1, R23 47K, C21 1u, R24 10K, R_p = R25 47K || R26 22K
      conga  C26 (C32) .068u / 47K, D2 (D3), 47K, C27 (C33) .033u, R34 (R44) 47K, R_p = 47K || 22K
      rim    C38 .01u / R52 22K, D4, R53 22K, C39 .0033u, R54 22K, R_p = R55 22K || R56 10K
  Resonator: the op-amp's feedback is a bridged-T (R_f across C-C, T midpoint -> R_s to ground), non-inverting:
    H = 1 + (R_f / 2 R_s) BP: f0 = 1 / (2 pi C sqrt(R_f R_s)), Q = sqrt(R_f / R_s) / 2; as a Chamberlin SVF,
    out = in + sqrt(R_f / R_s) bp. bass R28 470K / C23 C24 .1u / R29 1K: 73.4 Hz, Q 10.8; conga L R38 1M / C30 C31
    .033u / R39 330R: 265 Hz, Q 27.5; conga H R48 1M / .033u / R49 220R: 325 Hz, Q 33.7; rim R58 1M / C41 C42 .0068u /
    R59 470R: 1080 Hz, Q 23. Board recordings (congo samples): 74 / 258 / 312 / 1017 Hz.
  The op-amp swings ~+3.3 / -5.6 V about its bias; when it clips the T network only sees the clipped output, so the
    ring is limited to that amplitude: the SVF states are clamped to rail / sqrt(R_f / R_s).
  GORILLA (PB1): U19a / U19b 4538B (B = PB1, falling edge, retriggerable): 0.10 s (R70 100K / C52 1u) and 0.15 s
    (R71 150K / C53 1u). U18 NOR (Qa, /Qb): high 0.10-0.15 s -> D6 / R73 1K charge C55 1u to ~4.4 V, R72 330K empties
    it (0.33 s) -> U17b -> U17d (R77 20K, R79 22K, + 4 V from R80 20K / R81 10K): V = 8.4 - 1.1 Vc55 - 0.468 noise
    (R78 47K via C51). Noise: MM5837 -> R63 / R64, D5 clamp, C47 -> U18 4001 (0 / 5 V) -> R65 20K / C48 1500p ->
    Sallen-Key U17c (R66 / R67 20K, C50 3900p / C49 220p, gain 1 + R68 / R69 = 2: with ideal parts this has negative
    damping; modelled as a Q 0.71 low-pass at its 8.6 kHz corner  #unverified). VCO U17a (R82 100K, R83 / R84 51K, R85
    51K via Q2, C62 .022u) + Schmitt U16b (R86 51K to 6 V, R87 100K; R89 10K / D8 / R88 2.2K to Q2): 31.5 Hz / V
    (265 Hz at rest, ~112 Hz with C55 charged). U16b -> R90 100K -> U16a (x -0.1) -> Sallen-Key U16d (R92 / R93 15K,
    C57 .047u / C58 .022u: 330 Hz, Q 0.73) -> C59 -> U15 G501534 IN 1, CV 13 = U16c following C54 1u (D7 / R74 1K
    from U19b Q: ~4.4 V; R75 470K: 0.47 s), RDL 2 = C60 680p -> OUT 3 -> C61 -> R94 51K. G501534 (no data):
    gain = Gmax / (1 + 2^(-7.03 (CV - 3.288))), identified from the board recording (gorilla.wav fade, rms 0.6 dB);
    Gmax 1.0  #unverified.
  Mixer (sheet 1): drums -> 1u -> R30 240K / R40 390K / R50 390K / R62 200K into U12d's summing junction (R20 20K);
    the SN76489s reach the same output through U12c (R16 / R17 51K, R18 100K) and U12d (R19 51K): +0.77.
    Output scale: one SN76489 at full volume = 2.0 V at its pin #unverified, so full scale (two chips << 4 in the
    board mix: one chip = 0.5) = 2 x 2.0 x 0.769 = 3.08 V at SOU.
"""
import math
import dsnd
from dsnd import Board, q
from dsnd_zaxxon import oneshot, rc_to, schmitt_osc

ONE = q(1.0)
PB, PC = 0, 1
FS_VOLTS = 3.08


def dt():
    return 1.0 / dsnd.FS


def kexp(tau):
    return 1.0 - math.exp(-dt() / tau)


def hp(b, reg, tau):
    """acc = acc - reg; reg follows acc (first-order high pass, tau)"""
    b.op("SUB", reg)
    b.op("ST", "_t")
    b.op("MULI", imm=q(kexp(tau)))
    b.op("ADD", reg)
    b.op("ST", reg)
    b.op("LD", "_t")


def drum(b, name, bit, r_load, c_a, s2, tau2, rf, rs, c, r_out):
    r21 = 10e3
    b.op("BIT", 0, b.src(PC, bit))                          # 7416: bit high -> output low; bit low -> 12 V (R21)
    b.op("LDI", imm=q(12.0))
    b.op("LDIF", imm=0)
    hp(b, name + "_c1", c_a * (r21 + r_load))
    b.op("MULI", imm=q(r_load / (r21 + r_load)))
    b.op("ADDI", imm=q(-0.6))                               # 1S2075
    b.op("MAXI", imm=0)
    hp(b, name + "_c2", tau2)
    b.op("MULI", imm=q(s2))
    b.op("ST", name + "_in")
    f0 = 1 / (2 * math.pi * c * math.sqrt(rf * rs))
    f1 = 2 * math.sin(math.pi * f0 / dsnd.FS)
    qq = 2 * math.sqrt(rs / rf)
    k = math.sqrt(rf / rs)
    lo, hi = -5.6 / k, 3.3 / k
    b.op("LD", name + "_bp")                                # Chamberlin SVF
    b.op("MULI", imm=q(f1))
    b.op("ADD", name + "_lp")
    b.op("MAXI", imm=q(-5.6 / k))
    b.op("MINI", imm=q(5.6 / k))
    b.op("ST", name + "_lp")
    b.op("LD", name + "_bp")
    b.op("MULI", imm=q(-qq))
    b.op("ADD", name + "_in")
    b.op("SUB", name + "_lp")
    b.op("MULI", imm=q(f1))
    b.op("ADD", name + "_bp")
    b.op("MAXI", imm=q(lo))                                 # op-amp swing limits the ring
    b.op("MINI", imm=q(hi))
    b.op("ST", name + "_bp")
    b.op("MULI", imm=q(k))
    b.op("ADD", name + "_in")
    b.op("MAXI", imm=q(-5.6))
    b.op("MINI", imm=q(3.3))
    b.op("MULI", imm=q(-20e3 / r_out))                      # into U12d's summing junction (R20 20K)
    b.op("ADD", "mix")
    b.op("ST", "mix")


def congo():
    b = Board("congo")
    for n, v in (("ga_p", 1.0), ("gb_p", 1.0), ("gv_v", 5.0)):
        b.init(n, v)
    for n in ("bd", "cl", "ch", "rm"):
        b.init(n + "_c1", 12.0)                             # 8255 reset: port C = 0, 7416s released (no load thump)
    b.op("LDI", imm=0)
    b.op("ST", "mix")
    rp_b = 47e3 * 22e3 / 69e3
    rp_c = rp_b
    rp_r = 22e3 * 10e3 / 32e3
    bass_load = 1 / (1 / 47e3 + 1 / 47e3 + 1 / (10e3 + rp_b))
    conga_load = 1 / (1 / 47e3 + 1 / 47e3 + 1 / (47e3 + rp_c))
    rim_load = 1 / (1 / 22e3 + 1 / 22e3 + 1 / (22e3 + rp_r))
    drum(b, "bd", 0, bass_load, 0.068e-6, rp_b / (10e3 + rp_b), 1e-6 * (10e3 + rp_b), 470e3, 1e3, 0.1e-6, 240e3)
    drum(b, "cl", 1, conga_load, 0.068e-6, rp_c / (47e3 + rp_c), 0.033e-6 * (47e3 + rp_c), 1e6, 330, 0.033e-6, 390e3)
    drum(b, "ch", 2, conga_load, 0.068e-6, rp_c / (47e3 + rp_c), 0.033e-6 * (47e3 + rp_c), 1e6, 220, 0.033e-6, 390e3)
    drum(b, "rm", 3, rim_load, 0.01e-6, rp_r / (22e3 + rp_r), 0.0033e-6 * (22e3 + rp_r), 1e6, 470, 0.0068e-6, 200e3)
    gorilla(b)
    b.output("mix", 1 / FS_VOLTS)
    return b.finish()


def gorilla(b):
    oneshot(b, "ga", PB, 1, 0.10)                           # U19a Q
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("ST", "ga_q")
    oneshot(b, "gb", PB, 1, 0.15)                           # U19b Q: F
    rc_to(b, "g_cv", 4.4, 1e3 * 1e-6, 0.0, 470e3 * 1e-6)    # C54 -> U16c -> G501534 CV
    b.op("LD", "gb_t")                                      # NOR(Qa, /Qb) = Qb & !Qa
    b.op("CMPI", imm=q(dt() / 2))
    b.op("LDI", imm=0)
    b.op("LDIF", imm=ONE)
    b.op("SUB", "ga_q")
    b.op("CMPI", imm=q(0.5))
    rc_to(b, "g_c55", 4.4, 1e3 * 1e-6, 0.0, 330e3 * 1e-6)
    b.op("MULI", imm=q(-1.1))
    b.op("ADDI", imm=q(8.4))
    b.op("ST", "g_v")
    b.noise(0, 2.5)                                         # U18: 0 / 5 V digital noise (AC)
    b.op("ST", "g_nz")
    b.rcfilter("g_n1", "g_nz", 20e3, 1500e-12)
    b.filter2("g_n2", "g_n1", 8590.0, 1.414)
    b.op("MULI", imm=q(-0.468 * 2))                         # K 2, R79 / R78 into U17d
    b.op("ADD", "g_v")
    b.op("MAXI", imm=q(0.2))
    b.op("ST", "g_v")
    b.op("MULI", imm=q(dt() / (208.2e3 * 0.022e-6)))        # Q2 on: ramp up; off: down
    b.op("ST", "gv_rise")
    b.op("LD", "g_v")
    b.op("MULI", imm=q(-dt() / (200e3 * 0.022e-6)))
    b.op("ST", "gv_fall")
    schmitt_osc(b, "gv", "gv_rise", "gv_fall", 3.99, 7.52)
    b.op("LD", "gv_up")                                     # U16b 0 / 10.5 V -> U16a x -0.1 (AC)
    b.op("ADDI", imm=q(-0.5))
    b.op("MULI", imm=q(-1.05))
    b.op("ST", "g_sq")
    b.filter2("g_f", "g_sq", 330.0, 1.37)
    b.op("LD", "g_cv")                                      # G501534: y / (1 + y), y = 2^(7.03 (CV - 3.288))
    b.op("ADDI", imm=q(-3.288))
    b.op("MULI", imm=q(7.03))
    b.op("MINI", imm=q(6.0))
    b.op("EXP")
    b.op("ST", "_y")
    b.op("ADDI", imm=ONE)
    b.op("RCP")
    b.op("MUL", "_y")
    b.op("MUL", "g_f")
    b.op("MULI", imm=q(-20e3 / 51e3))                       # C61 / R94 into the summing junction
    b.op("ADD", "mix")
    b.op("ST", "mix")
