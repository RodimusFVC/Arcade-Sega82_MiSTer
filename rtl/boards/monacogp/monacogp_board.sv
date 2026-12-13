//============================================================================
//  monacogp_board.sv - Sega Monaco GP (TTL logic boards, no CPU)
//  Copyright (C) 2026 Rodimus
//
//  Built from the Sega schematics (Monaco GP 96577-P / 96578-P; Pro Monaco GP 96822-P / 96823-P / 96824-P sheets G and I)
//
//  clk = 42.95454 MHz (6 x 7.15909 MHz). Pixel (CLK7) = clk / 6. Every TTL counter steps on the CLK7 enable; the
//  per-pixel PROM reads and the colour mixer run in the 6 clocks of each pixel slot.
//  Sheet E: H counter {H8, HB, H[7:0]} 456 clocks (active 360, HB = blank), V counter {V8, V[7:0]} 264 lines clocked at
//  the end of HSYNC (active 240: V 0x10-0xFF). The monitor is mounted vertically: H runs down the screen, V right to
//  left (MRA rotation vertical cw).
//  Sheet A: coin / test / credit switches, credit and GAME flip-flops (the game starts on full accelerator), 555 game
//  timer + 2-digit down counter (90 counts, VR1 = Game Time DIP), EXTEND (2000 points at time up), 1000-point counter
//  (EX.SIGNAL at 2000 / 4000 / 6000 / 8000, other cars faster from 8000), tilt one-shot.
//  Sheet F: speed counter 0-15 chasing the accelerator target (top 7 in LOW, 15 in HIGH), rates from the Vs dividers;
//  score clock proportional to speed, doubled in tunnels and slip zones; steering; crash -> explosion sequencer.
//  Sheet B: road scroll counter MH (speed code from PR-38 loaded once per frame), road edge counters M1V / M2V (weave
//  between fixed bands), text PR-133.  Sheet D: ROAD flip-flop, side lines, road objects PR-134 / 135 / 136 / 137.
//  Sheet G: my car (PR-127 normal, PR-129 / 130 spin), explosion PR-126, headlight PR-125, pool splash PR-131.
//  Sheet H: Vs dividers, three other-car slots (PR-132), spawn table PR-39.  Sheet M: cars-left counter, spare cars
//  PR-139.  Sheet C: the 74LS147 priority mixer, two brightness levels.
//  Score board (sheet I + LED board): 4-digit score, best 5, players / rank out of a 256-entry score table (RAM pool
//  block 0, the 5101 RAMs), timer digits: drawn as an overlay of the 8 x 4 LED matrix (top right).
//  ROM: bank 0 port B = car PROMs PR-127-130 (by slot), bank 0 port A = PR-38 / PR-39 (alternate pixels, latched),
//  banks 14-26 = PR-125, 126, 131, 132, 140, 141, 138, 139, 133, 136, 135, 134, 137 (one block each).
//  Not built: the bridge (PR-140 / 141), rescue car (PR-138), gravel / slide (PR-128 skid car), bridge sign (sheets D / M only partly
//  traced). Sound: board 96598-P = 3 dsnd engines (tools/dsnd_monacogp.py). CRT Flip: not available (the road and object counters
//  only run forwards; a flip needs a frame buffer).
//============================================================================

module monacogp_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,
    input  logic [15:0] dial,            // [7:0] steering wheel (dial position), [15:8] accelerator pedal 0-255

    output logic [26:0][15:0] rom_a,
    input  logic [26:0][7:0]  rom_d,
    output logic [26:0][15:0] rom_a2,
    input  logic [26:0][7:0]  rom_d2,

    input  logic        crt_flip,
    input  logic  [3:0] h_adj,
    input  logic  [3:0] v_adj,

    output logic  [7:0] video_r,
    output logic  [7:0] video_g,
    output logic  [7:0] video_b,
    output logic        video_hs,
    output logic        video_vs,
    output logic        video_hblank,
    output logic        video_vblank,

    output logic signed [15:0] audio,

    output chip_pool_pkg::dsnd_i_t    dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_1_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_1_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_2_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_2_o,

    output ram_pool_pkg::pram_i_t [5:0] pr_i,
    input  ram_pool_pkg::pram_o_t [5:0] pr_o
);

// ROM blocks (bank numbers in the dispatcher)
localparam int B_CAR = 0, B_125 = 14, B_126 = 15, B_131 = 16, B_132 = 17, B_139 = 21, B_133 = 22, B_136 = 23,
               B_135 = 24, B_134 = 25, B_137 = 26;
// bank 0 slots (x 0x400)
localparam logic [4:0] S_127 = 5'd3, S_129 = 5'd5, S_130 = 5'd6, S_39 = 5'd8, S_38 = 5'd9;

localparam logic [8:0] CAR_H0   = 9'd172;  // PL-H-ST: the car is drawn at ch 128-159 = hc 300-331
localparam logic [7:0] PV_START = 8'h00;   // PL-V-ST start position (car lines V 0x30-0x4F, screen right)
localparam logic [7:0] PV_HOME  = 8'h40;   // home position (car lines V 0x70-0x8F)

wire run = ~pause;

/////////////////////////////  sheet E: clocks, H / V counters  /////////////////////////////

logic [2:0] div = 3'd0;
wire        ce7 = div == 3'd5;

logic [7:0] H = 8'h98, V = 8'h08;
logic       h8 = 1'b0, hb = 1'b0, v8 = 1'b0;
wire        hs_end = hb && H == 8'hDF;                          // HSYNC_n rising: V counter clock
wire        line_tick = ce7 && hs_end;

always_ff @(posedge clk) begin
    div <= ce7 ? 3'd0 : div + 3'd1;
    if (ce7) begin
        if (H == 8'hFF) begin
            H  <= h8 ? (hb ? 8'h98 : 8'hA0) : 8'h00;
            h8 <= ~hb;
            hb <= h8 & ~hb;
        end else
            H <= H + 8'd1;
        if (hs_end) begin
            if (V == 8'hFF) begin
                V  <= v8 ? 8'h08 : 8'hF0;
                v8 <= ~v8;
            end else
                V <= V + 8'd1;
        end
    end
end

wire [8:0] hc = h8 ? (hb ? {1'b0, H} + 9'd200 : {1'b0, H} + 9'd104) : {1'b0, H} - 9'h098;   // 0-455, active 0-359
wire [8:0] vc = v8 ? {1'b0, V} + 9'd8 : {1'b0, V} - 9'd8;                                   // 0-263, active 8-247
wire       vz = V[7:4] == 4'h0;
wire       blank = hb | v8 | vz;                                // TV-BLANKING
wire       frame_tick = line_tick && v8 && V == 8'hF3;          // VSYNC_n falling (V 0x1F4)

/////////////////////////////  sheet H: Vs dividers  /////////////////////////////

logic [9:0] vsd = 10'd0, vsd_d = 10'd0;
wire  [9:0] vs_rise = vsd & ~vsd_d;                             // valid on frame_tick
always_ff @(posedge clk)
    if (frame_tick && run) begin
        vsd_d <= vsd;
        vsd   <= vsd + 10'd1;
    end
wire vs2 = vsd[0], vs4 = vsd[1], vs8 = vsd[2], vs16 = vsd[3], vs64 = vsd[5];
wire vs256 = vsd[7], vs512 = vsd[8], vs1k = vsd[9];

/////////////////////////////  inputs  /////////////////////////////

logic [7:0]  in0 = 8'hFF, dsw = 8'hFF;                         // switch inputs, sampled once per clock
logic [15:0] dial_r = 16'd0;
always_ff @(posedge clk) begin
    in0    <= in_ports[7:0];
    dsw    <= in_ports[15:8];
    dial_r <= dial;
end
wire coin_q    = in0[0];                                        // 279 latches: 1 at rest, 0 while actuated
wire test_q    = in0[1];
wire acc_btn   = ~in0[2];
wire shift_btn = ~in0[3];
wire tilt_sw   = ~in0[4];
wire cred_btn  = ~in0[5];
wire one_coin_two = ~dsw[0];

// accelerator unit: 2-bit photo-coupler code A / B (positions 0-3 = AB 11, 01, 00, 10)
wire [1:0] acc_pos = acc_btn ? 2'd3 : dial_r[15:14];
wire acc_a = acc_pos == 2'd0 || acc_pos == 2'd3;
wire acc_b = acc_pos[1] == 1'b0;
wire acc_x = acc_a ^ acc_b;
wire acc_d = ~acc_b;
wire acc_st = acc_d & acc_x;                                    // full accelerator: GAME FF clock

// shift lever (LOW / HIGH): each button press flips it
logic gear = 1'b0, shift_d = 1'b0;
always_ff @(posedge clk) begin
    shift_d <= shift_btn;
    if (reset) gear <= 1'b0;
    else if (shift_btn && !shift_d) gear <= ~gear;
end

/////////////////////////////  sheet A: coin, credit, GAME, timer, extend  /////////////////////////////

logic credit = 1'b0, game = 1'b0, play2 = 1'b0;
logic [3:0] t_tens = 4'd0, t_units = 4'd0;
logic       tbo_n = 1'b0;                                       // timer borrow (latched at 00)
logic       p2000 = 1'b0, extend = 1'b0;
logic [3:0] k1000 = 4'd0;
logic       ex_sig = 1'b0;
logic [6:0] ex_cnt = 7'd0;
logic       tclr = 1'b0;                                        // tilt one-shot Q (TCLR)
logic [9:0] tilt_cnt = 10'd0;
logic       game_over_m;

wire cred_avail = ~credit & play2;
wire cred_q  = cred_avail ? ~cred_btn : 1'b1;                   // credit switch latch, held set while no play owed
wire sw1_out = one_coin_two ? cred_q : 1'b1;
wire coin_test_n = sw1_out & test_q & coin_q;
wire ini_reset_n = ~tclr;
wire timeup_no_ext = ~tbo_n & ~p2000;
wire game_clr_n = ~(timeup_no_ext | game_over_m | tclr);
wire n_22_11 = coin_test_n & game_clr_n;
wire coin_in_n = ~credit;
wire ext_set_n = ~p2000 | tbo_n;

logic coin_test_d = 1'b1, acc_st_d = 1'b0, sw1_d = 1'b1, qa_d = 1'b0, ext_d = 1'b0, tilt_d = 1'b0;
logic ex_cp;                                                    // EX.SIGNAL.CP (one clock)
logic s1000;                                                    // 1000-point carry from the score counter (one clock)
logic car_cont_cl;                                              // CAR CONT CL: clears the other cars

// 555 game timer (VR1 = Game Time DIP): periods in lines (15.70 kHz); the first high phase starts from an empty cap
logic [14:0] t555 = 15'd0;
logic        t_clk = 1'b0, t_first = 1'b1, t_clk_d = 1'b0;
logic [14:0] t_hi, t_hi1;
always_comb begin
    case (dsw[2:1])
        2'd0:    begin t_hi = 15'd7823;  t_hi1 = 15'd12419; end   // 80 s
        2'd1:    begin t_hi = 15'd9561;  t_hi1 = 15'd15182; end   // 90 s
        2'd2:    begin t_hi = 15'd11304; t_hi1 = 15'd17946; end   // 100 s
        default: begin t_hi = 15'd12937; t_hi1 = 15'd20536; end   // 109 s
    endcase
end
localparam logic [14:0] T_LO = 15'd6137;

always_ff @(posedge clk) begin
    coin_test_d <= coin_test_n;
    acc_st_d    <= acc_st;
    sw1_d       <= sw1_out;
    ext_d       <= extend;
    tilt_d      <= tilt_sw;
    t_clk_d     <= t_clk;
    qa_d        <= k1000[0];
    ex_cp       <= qa_d && !k1000[0] && game;

    // 2nd play FF (IC33b): preset by the coin switch, cleared by the credit switch release
    if (!ini_reset_n)           play2 <= 1'b0;
    else if (!coin_q)           play2 <= 1'b1;
    else if (sw1_out && !sw1_d) play2 <= 1'b0;

    // credit FF (IC37a) and GAME FF (IC37b)
    if (!game_clr_n) begin
        credit <= 1'b0;
        game   <= 1'b0;
    end else begin
        if (coin_test_n && !coin_test_d) credit <= 1'b1;
        if (acc_st && !acc_st_d)         game   <= credit;
    end

    // 555: runs while GAME (pin 4)
    if (!game) begin
        t_clk <= 1'b0; t555 <= 15'd0; t_first <= 1'b1;
    end else if (line_tick && run) begin
        if (t555 == 15'd0) begin
            if (!t_clk) begin t_clk <= 1'b1; t555 <= t_first ? t_hi1 : t_hi; t_first <= 1'b0; end
            else begin t_clk <= 1'b0; t555 <= T_LO; end
        end else
            t555 <= t555 - 15'd1;
    end

    // timer digits (74LS192 x2): load 90 on COIN&TEST, clear on TCLR, count down on the 555 rising edge
    if (!coin_test_n) begin
        t_tens <= 4'd9; t_units <= 4'd0;
    end else if (tclr) begin
        t_tens <= 4'd0; t_units <= 4'd0;
    end else if (t_clk && !t_clk_d && tbo_n) begin
        if (t_units == 4'd0) begin
            t_units <= 4'd9;
            t_tens  <= (t_tens == 4'd0) ? 4'd9 : t_tens - 4'd1;
        end else
            t_units <= t_units - 4'd1;
    end
    if (!coin_test_n)                                             tbo_n <= 1'b1;
    else if (t_tens == 4'd0 && t_units == 4'd0 && (!t_clk || !tbo_n)) tbo_n <= 1'b0;
    else if (t_tens != 4'd0 || t_units != 4'd0)                   tbo_n <= 1'b1;

    // EXTEND: 2000 reached (IC50b), extend latch (IC50a)
    if (!n_22_11) begin
        p2000  <= 1'b0;
        extend <= 1'b0;
    end else begin
        if (ex_cp)      p2000  <= 1'b1;
        if (!ext_set_n) extend <= 1'b1;
    end

    // 1000-point counter (IC79): S-1000 from the score board, cleared by COIN&TEST
    if (!coin_test_n) k1000 <= 4'd0;
    else if (s1000)   k1000 <= k1000 + 4'd1;

    // EX one-shot (IC49, 47k / 100u = 2.1 s)
    if (ex_cp) begin ex_sig <= 1'b1; ex_cnt <= 7'd127; end
    else if (frame_tick && run && ex_sig) begin
        if (ex_cnt == 7'd0) ex_sig <= 1'b0;
        ex_cnt <= ex_cnt - 7'd1;
    end

    // tilt one-shot (IC123, 47k / 470u = 9.9 s): TCLR, INI.RESET
    if (tilt_sw && !tilt_d) begin tclr <= 1'b1; tilt_cnt <= 10'd594; end
    else if (frame_tick && tclr) begin
        if (tilt_cnt == 10'd0) tclr <= 1'b0;
        tilt_cnt <= tilt_cnt - 10'd1;
    end

    if (reset) begin
        credit <= 1'b0; game <= 1'b0; play2 <= 1'b0; t_tens <= 4'd0; t_units <= 4'd0; tbo_n <= 1'b0;
        p2000 <= 1'b0; extend <= 1'b0; k1000 <= 4'd0; ex_sig <= 1'b0; tclr <= 1'b0; t_clk <= 1'b0;
    end
end
assign car_cont_cl = ~coin_test_n | (extend & ~ext_d);
wire sp_irreg = k1000[3];                                       // 8000 points: other cars faster

/////////////////////////////  sheet F: speed, score clock  /////////////////////////////

logic [3:0] acce = 4'd0;                                        // ACCE D..A
logic       explo_st = 1'b0, acci = 1'b0;
wire  [3:0] tgt = acci ? 4'd1 : {gear & acc_d, acc_d, acc_x, 1'b1};
wire        up_e = gear ? vs_rise[5] : vs_rise[3];             // Vs/64 : Vs/16
wire        dn_e = gear ? vs_rise[2] : vs_rise[0];             // Vs/8  : Vs/2

always_ff @(posedge clk) begin
    if (reset || !game || explo_st) acce <= 4'd0;
    else if (frame_tick && run) begin
        if (up_e && acce < tgt && acce != 4'hF) acce <= acce + 4'd1;
        else if (dn_e && acce > tgt)            acce <= acce - 4'd1;
    end
end

// score clock: one tick per frame (two in a tunnel / slip zone), divided by a 393, tap picked by speed (74LS151)
logic [3:0]  sc393 = 4'd0;
logic        tap_d = 1'b0, score_cp;
logic        zone_tunnel, zone_slip, zone_pool;
wire         dbl = zone_tunnel | zone_slip;
wire         sc_tick = line_tick && run && !v8 && (V == 8'h80 || (dbl && V == 8'h40));
logic        tap;
always_comb begin
    case (acce[3:1])
        3'd0:       tap = 1'b0;
        3'd1, 3'd2: tap = sc393[3];
        3'd3, 3'd4: tap = sc393[2];
        3'd5, 3'd6: tap = sc393[1];
        default:    tap = sc393[0];
    endcase
end
always_ff @(posedge clk) begin
    if (sc_tick) sc393 <= sc393 + 4'd1;
    tap_d    <= tap;
    score_cp <= tap && !tap_d && game && !explo_st && !acci;
end

/////////////////////////////  sheet I: score, score table, best 5, rank  /////////////////////////////

logic [15:0] score = 16'h0000;                                  // 4 BCD digits (LS390 x2)
wire  [3:0]  s100 = score[11:8];
logic [15:0] best [5];
logic [11:0] players = 12'h000, rank = 12'h001;
logic [8:0]  entries = 9'd0;
logic        game_d = 1'b0;

function automatic [15:0] bcd_inc(input [15:0] x);
    logic [15:0] y;
    y = x;
    for (int i = 0; i < 4; i++) begin
        if (y[4*i +: 4] == 4'd9) y[4*i +: 4] = 4'd0;
        else begin y[4*i +: 4] = y[4*i +: 4] + 4'd1; break; end
    end
    return y;
endfunction

// score table scan (RAM pool block 0, port A): entry e = bytes 2e (low digits), 2e + 1 (high digits)
logic [9:0]  sa = 10'd0;                                        // byte address being read (sa == 512: idle)
logic        sa_v = 1'b0;
logic [8:0]  sa_q = 9'd0;
logic [7:0]  lo_q = 8'd0;
logic [8:0]  gt_cnt = 9'd0;
logic        wr_req = 1'b0;
logic [1:0]  wr_ph = 2'd0;
logic [15:0] wr_val = 16'd0;

function automatic [11:0] bin2bcd(input [8:0] b);
    logic [11:0] r;
    r = 12'd0;
    for (int i = 8; i >= 0; i--) begin
        if (r[3:0]  >= 4'd5) r[3:0]  = r[3:0]  + 4'd3;
        if (r[7:4]  >= 4'd5) r[7:4]  = r[7:4]  + 4'd3;
        if (r[11:8] >= 4'd5) r[11:8] = r[11:8] + 4'd3;
        r = {r[10:0], b[i]};
    end
    return r;
endfunction

logic s100d3_d = 1'b0;
wire [15:0] players_inc = bcd_inc({4'd0, players});
always_ff @(posedge clk) begin
    game_d   <= game;
    s100d3_d <= s100[3];
    s1000    <= s100d3_d && !s100[3];

    if (!coin_test_n || tclr) score <= 16'h0000;
    else if (score_cp)        score <= bcd_inc(score);

    // players (人中) at game start; the finished score into the table and the best 5 at game over
    if (game && !game_d) players <= players_inc[11:0];
    if (!game && game_d) begin
        if (entries < 9'd256) begin wr_req <= 1'b1; wr_val <= score; end
        if (score > best[4]) best[4] <= score;
        for (int i = 3; i >= 0; i--) begin
            if (score > best[i]) begin
                best[i + 1] <= best[i];
                best[i]     <= score;
            end
        end
    end

    // scan once per frame, write between scans
    sa_v <= 1'b0;
    if (frame_tick) begin
        sa <= 10'd0; gt_cnt <= 9'd0;
    end else if (sa < 10'd512) begin
        sa   <= sa + 10'd1;
        sa_v <= 1'b1;
        sa_q <= sa[8:0];
    end else if (wr_req) begin
        wr_ph <= wr_ph + 2'd1;
        if (wr_ph == 2'd1) begin wr_req <= 1'b0; wr_ph <= 2'd0; entries <= entries + 9'd1; end
    end
    if (sa_v) begin
        if (!sa_q[0]) lo_q <= pr_o[0].a_q;
        else if ({1'b0, sa_q[8:1]} < entries && {pr_o[0].a_q, lo_q} > score) gt_cnt <= gt_cnt + 9'd1;
    end
    if (sa == 10'd512 && !sa_v) rank <= bin2bcd(gt_cnt + 9'd1);

    if (reset) begin
        score <= 16'h0000; players <= 12'h000; entries <= 9'd0; wr_req <= 1'b0; wr_ph <= 2'd0;
        for (int i = 0; i < 5; i++) best[i] <= 16'h0000;
    end
end

/////////////////////////////  sheet B: road scroll MH, road edges M1V / M2V  /////////////////////////////

logic [7:0] pr38_q = 8'hDC, pr39_q = 8'h00;
wire  [3:0] sp = pr38_q[3:0];                                   // SP.D..A
logic [8:0] MH = 9'h038;
wire        vca_v8 = v8 && V == 8'hFF;                          // line 0x1FF: speed preload
always_ff @(posedge clk)
    if (ce7) begin
        if (MH == 9'h1FF) MH <= {1'b0, (vca_v8 && run) ? {3'b001, sp, 1'b0} : 8'h38};
        else              MH <= MH + 9'd1;
    end

logic [7:0] m1v = 8'hC7, m2v = 8'h47;                          // edges start inside their bands (V 0x40, 0xC0)
logic       dir1 = 1'b0, dir2 = 1'b0;
wire        m1l = m1v == 8'hFF && !v8;                          // M1VL0 (RCO -> /LOAD)
wire        m2l = m2v == 8'hFF && !v8;
wire        move_x = ~zone_tunnel & ~(sp[2] & sp[3]);           // TUNNEL & BRIDGE_n . SPCD_n
wire        sel_v = ~(vs2 & vs4 & move_x & run) & ini_reset_n;  // 1 = edges locked (preload 8)
wire  [3:0] p1 = sel_v ? 4'd8 : {~dir1, dir1, dir1, 1'b1};
wire  [3:0] p2 = sel_v ? 4'd8 : {~dir2, dir2, dir2, 1'b1};
logic       road_ff = 1'b0, sel12 = 1'b0;
logic [7:0] r1_v = 8'h40, l1_v = 8'hB0;                         // lines of R1-SIDE (M1V = 27), L1-SIDE (M2V = 236)

always_ff @(posedge clk)
    if (line_tick) begin
        if (m1l)       m1v <= {4'd0, p1};
        else if (!v8)  m1v <= m1v + 8'd1;
        if (m2l)       m2v <= {4'd0, p2};
        else if (!v8)  m2v <= m2v + 8'd1;
        // direction latches (74LS74 as S-R), evaluated on the load line by the V band (74LS42 on V7-V5)
        if (m1l && V[7:5] == 3'd1 && !V[4]) dir1 <= 1'b1;
        if (m1l && V[7:5] == 3'd2 &&  V[4]) dir1 <= 1'b0;
        if (m2l && V[7:5] == 3'd5)          dir2 <= 1'b1;
        if (m2l && V[7:5] == 3'd7 &&  V[4]) dir2 <= 1'b0;
        // ROAD FF (IC74): clocked at the end of the M1V load line, cleared by the M2V load line
        if (m1l)      road_ff <= ~v8;
        else if (m2l) road_ff <= 1'b0;
        if (v8)       sel12 <= 1'b0;
        else if (m1l) sel12 <= 1'b1;
        if (!v8 && m1v == 8'h1B) r1_v <= V;
        if (!v8 && m2v == 8'hEC) l1_v <= V;
    end
wire road = road_ff & ~m2l;

/////////////////////////////  sheet D: road objects  /////////////////////////////

// zones (object flip-flops clocked by the score hundreds digit S-100; cleared while no credit)
assign zone_slip   = credit && s100 == 4'd2;
assign zone_pool   = credit && s100 == 4'd4;
assign zone_tunnel = credit && s100 == 4'd7;

wire [7:0] mv  = sel12 ? m2v : m1v;
wire       mvl = sel12 ? m2l : m1l;
wire       side_line = mvl & ~MH[4];
wire [3:0] col = MH[8:5];
wire       offroad = ~road & ~mvl;
wire       band = sel12 ? (m2v >= 8'h08 && m2v < 8'h28) : (m1v >= 8'hE0);
wire       house_win = offroad & band & ~zone_tunnel & (col == 4'd7 || col == 4'd13);
wire       shrub_win = offroad & band & ~zone_tunnel & (col == 4'd5 || col == 4'd6);
wire       tree_win  = offroad & ~zone_tunnel & ~house_win & ~shrub_win;
wire       wall_win  = offroad & zone_tunnel;
wire       robj_win  = road & (mv[7:5] == (col[0] ? 3'd4 : 3'd6)) & (col == 4'd4 || col == 4'd7 || col == 4'd10 || col == 4'd13);
wire       pool_win  = robj_win & zone_pool;
wire       slip_win  = robj_win & zone_slip;

/////////////////////////////  sheet G: my car  /////////////////////////////

logic [7:0] pv = PV_START;                                      // PL-V-ST
logic [1:0] pmode = 2'd0;                                       // 0 parked (start), 1 to home (no collision), 2 driving
logic [3:0] explo_cnt = 4'd0;
logic [4:0] acci_cnt = 5'd0;
logic       acci_pool = 1'b0;
logic [2:0] stl = 3'd0, str = 3'd0;                             // steering one-shots (74LS123, 0.1 s)
logic [7:0] dial_d = 8'd0;
logic       hit_body = 1'b0, hit_slip = 1'b0, hit_pool = 1'b0;

wire [7:0] cv_r = V - pv;
wire       cv_on = !v8 && V >= pv && !cv_r[7];
wire [6:0] cv = cv_r[6:0];
wire [8:0] ch_r = hc - CAR_H0;
wire       ch_on = hc >= CAR_H0 && ch_r < 9'd160;
wire [7:0] ch = ch_r[7:0];
wire       car_win = cv_on && cv >= 7'd48 && cv < 7'd80 && ch_on && ch[7:5] == 3'b100;
wire [3:0] esel = explo_cnt;                                    // EXPLO.SEL D..A
wire       explo_c = esel[0] | esel[2];

// car PROM: normal PR-127 (A8 = Vs/64); spin PR-129 / PR-130 alternating on Vs/16 (A8 = Vs/8)
wire [4:0] car_slot = acci ? (vs16 ? S_130 : S_129) : S_127;
wire       car_a8   = acci ? vs8 : vs64;

/////////////////////////////  sheet H: other cars  /////////////////////////////

logic       oc_on  [3];
logic signed [11:0] oc_y [3];                                   // top pixel (hc), 1/4 pixel steps in [1:0]
logic [7:0] oc_x   [3];                                         // first line (V)
logic       oc_dir [3];
logic [2:0] oc_col [3];                                         // AREA code 1-5
logic [8:0] oc_t   [3];
logic [3:0] oc_sel;                                             // slot drawn at this pixel (one-hot, 0 = none)
logic [3:0] oc_row, oc_cx;
logic [1:0] oc_i;

logic [7:0]         oc_dl [3];
logic signed [11:0] oc_dy [3];
always_comb begin
    oc_sel = 4'd0; oc_row = 4'd0; oc_cx = 4'd0; oc_i = 2'd0;
    for (int k = 0; k < 3; k++) begin
        oc_dl[k] = V - oc_x[k];
        oc_dy[k] = $signed({3'b000, hc}) - (oc_y[k] >>> 2);
    end
    for (int k = 2; k >= 0; k--)
        if (oc_on[k] && !v8 && V >= oc_x[k] && oc_dl[k] < 8'd16 && oc_dy[k] >= 12'sd0 && oc_dy[k] < 12'sd32) begin
            oc_sel = 4'd1 << k; oc_i = 2'(k); oc_row = oc_dl[k][3:0]; oc_cx = oc_dy[k][4:1];
        end
end

/////////////////////////////  sheet M: spare cars  /////////////////////////////

// PR-139 lower half: up to 3 icons, bottom right (lines V 0x14-0x1F = icon rows 20-31, 16 pixels each)
logic [1:0] dummies;
wire  [8:0] dum_y  = hc - 9'd296;
wire        dum_on = !v8 && V >= 8'h14 && V < 8'h20 && hc >= 9'd296 && hc < 9'd344 && (dum_y[8:4] < {3'd0, dummies});

/////////////////////////////  ROM addresses  /////////////////////////////

logic [2:0] spl;
always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[B_CAR] = {1'b0, car_slot, 1'b0, car_a8, ch[4:2], cv[4:0]};
    rom_a[B_126] = {7'd0, esel[1], esel[0], ch[4], ch[3], cv[4:0]};
    rom_a[B_131] = {7'd0, spl[1], spl[0], ch[4], ch[3], cv[4:0]};
    rom_a[B_125] = {7'd0, 2'b01, cv[6:0]};
    rom_a[B_132] = {7'd0, 1'b0, oc_cx[3:1], vs8, oc_row};
    rom_a[B_133] = {7'd0, coin_in_n, h8, H[3], V[6:1]};
    rom_a[B_134] = {7'd0, (col == 4'd2 || col == 4'd4) ? 1'b0 : 1'b1, MH[4:2], mv[4:0]};
    rom_a[B_135] = {7'd0, 1'b0, MH[4:2], mv[4:0]};
    rom_a[B_136] = {7'd0, MH[4:1], mv[4:0]};
    rom_a[B_137] = {7'd0, ~wall_win, MH[4:2], mv[4:0]};
    rom_a[B_139] = {7'd0, 1'b0, dum_y[3:1], 1'b1, V[3:0]};
    rom_a2[0] = hc[0] ? {1'b0, S_39, 1'b0, 4'd0, ~sp_irreg, vs4, vs1k, vs512, vs256}
                      : {1'b0, S_38, 1'b0, 4'd0, 1'b0, acce};
end
assign spl = {1'b0, vs8, vs4};

// sample every PROM late in the pixel slot (addresses settle in the slot's first clock)
logic [7:0] q_car, q_126, q_131, q_125, q_132, q_133, q_134, q_135, q_136, q_137, q_139;
always_ff @(posedge clk)
    if (div == 3'd3) begin
        q_car <= rom_d[B_CAR]; q_126 <= rom_d[B_126]; q_131 <= rom_d[B_131]; q_125 <= rom_d[B_125];
        q_132 <= rom_d[B_132]; q_133 <= rom_d[B_133]; q_134 <= rom_d[B_134]; q_135 <= rom_d[B_135];
        q_136 <= rom_d[B_136]; q_137 <= rom_d[B_137]; q_139 <= rom_d[B_139];
        if (hc[0]) pr39_q <= rom_d2[0]; else pr38_q <= rom_d2[0];
    end

// the pixel's geometry, registered with the PROM samples
logic       g_car, g_explo, g_light_on, g_house, g_shrub, g_tree, g_wall, g_pool, g_slip, g_road, g_side, g_off;
logic [6:0] g_cv;
logic [7:0] g_ch;
logic [1:0] g_mh, g_oc_i;
logic       g_mh0, g_oc, g_oc_px;
logic [2:0] g_h;
logic       g_txt1, g_txt2, g_txt3, g_blank, g_v4, g_dither;
logic       g_dum;
logic [3:0] g_dum_x;
logic [8:0] g_sx, g_sy;
wire        txtv = !v8 && V >= 8'h40 && V < 8'hC0;              // 74279: set by DEC2 (V 0x40), reset by DEC6 (V 0xC0)

always_ff @(posedge clk)
    if (div == 3'd3) begin
        g_car   <= car_win & ~explo_st;
        g_explo <= car_win & explo_st;
        g_cv    <= cv; g_ch <= ch;
        g_light_on <= cv_on && ch_on && !ch[7] && !acci;
        g_house <= house_win; g_shrub <= shrub_win; g_tree <= tree_win; g_wall <= wall_win;
        g_pool  <= pool_win;  g_slip  <= slip_win;  g_road <= road; g_side <= side_line; g_off <= offroad;
        g_mh    <= MH[1:0];   g_mh0   <= MH[0];
        g_oc    <= oc_sel != 4'd0; g_oc_i <= oc_i; g_oc_px <= oc_cx[0];
        g_h     <= H[2:0];
        g_txt1  <= H[4] & H[6] & H[7] & txtv;
        g_txt2  <= H[5] & ~h8 & (ex_sig | coin_in_n) & vs16;
        g_txt3  <= ~H[5] & h8 & ~game;
        g_blank <= blank;
        g_v4    <= V[4];
        g_dither <= H[0] ^ V[0];
        g_dum   <= dum_on; g_dum_x <= dum_y[3:0];
        g_sx    <= 9'd239 - ({1'b0, V} - 9'h010);
        g_sy    <= hc;
    end

/////////////////////////////  layers (active high)  /////////////////////////////

// my car: 2 bits per pixel (74LS153 on ch0 / ch1) -> 74LS42: 1 body (red), 2 tyre (white), 3 black
wire [1:0] cpx = {q_car[{1'b1, g_ch[1:0]}], q_car[{1'b0, g_ch[1:0]}]};
wire player_body = g_car && cpx == 2'd1;
wire player_tire = g_car && cpx == 2'd2;
wire player_bl   = g_car && cpx == 2'd3;
wire player_area = g_car && cpx != 2'd0;
wire ebit        = g_explo && q_126[g_ch[2:0]];
wire explo_area  = ebit;
wire explo_r     = ebit & explo_c;
wire explo_y     = ebit & ~explo_c;
wire splay       = g_car && acci && acci_pool && q_131[g_ch[2:0]];
wire light       = zone_tunnel && g_light_on && {1'b0, g_ch} < {1'b0, q_125};

// other cars (PR-132 via 74LS157 on the column bit): 2Y tyre, 3Y body, 4Y car
wire oc_tire = g_oc && (g_oc_px ? q_132[3] : q_132[2]);
wire oc_body = g_oc && (g_oc_px ? q_132[5] : q_132[4]);
wire oc_car  = g_oc && (g_oc_px ? q_132[7] : q_132[6]);
wire [2:0] oc_c = oc_col[g_oc_i];
wire area1 = oc_body && oc_c == 3'd1;
wire area2 = oc_body && oc_c == 3'd2;
wire area3 = oc_body && oc_c == 3'd3;
wire area4 = oc_body && oc_c == 3'd4;
wire area5 = oc_body && oc_c == 3'd5;

// spare cars (PR-139 lower half, 74LS157 pairs): D0/1 red, D2/3 white, the rest of the icon black
wire dum_r    = g_dum && (g_dum_x[0] ? q_139[1] : q_139[0]);
wire dum_w    = g_dum && (g_dum_x[0] ? q_139[3] : q_139[2]);
wire dum_area = dum_r | dum_w;

// text (PR-133 through the 74LS151 on H0-H2)
wire tpix        = q_133[g_h];
wire ex_gameover = g_txt1 & g_txt2 & tpix;
wire coin_start  = g_txt1 & g_txt3 & tpix;

// landscape: PR-134 (tree / grass) and PR-135 (shrub) planes on MH0 / MH1, PR-136 (house) colour code, PR-137
wire t1 = q_134[{1'b0, g_mh}], t2 = q_134[{1'b1, g_mh}];
wire s1 = q_135[{1'b0, g_mh}], s2 = q_135[{1'b1, g_mh}];
wire [2:0] hcode = g_mh0 ? {q_136[5], q_136[3], q_136[1]} : {q_136[4], q_136[2], q_136[0]};
wire w1 = q_137[{1'b0, g_mh}], w2 = q_137[{1'b1, g_mh}];
wire house_st = g_house && hcode != 3'd0;
wire house_r  = g_house && hcode == 3'd1;
wire house_wa = g_house && hcode == 3'd2;
wire house_si = g_house && hcode == 3'd3;
wire house_w  = g_house && hcode == 3'd4;
wire tg_g     = (g_tree && !t2) || (g_shrub && !s1) || (g_house && hcode == 3'd0) || (g_off && !g_tree && !g_shrub && !g_house && !g_wall);
wire tg_bu    = (g_tree && t1) || (g_shrub && s2);
wire grass_bu = g_shrub && s2;
wire grass_area = g_shrub;
wire wall_r   = g_wall && w1;
wire pool_si  = g_pool && w2;
wire slip     = g_slip && w1;

/////////////////////////////  sheet C: colour mix (74LS147)  /////////////////////////////

wire cararea  = player_area | dum_area | explo_area;
wire veh      = oc_car | cararea;
wire c_cyan_o = (splay | pool_si | slip | house_si) & ~veh;
wire n21      = tg_g | house_st | grass_area;
wire c_red    = ((house_r | wall_r) & ~cararea) | player_body | ex_gameover | dum_r | explo_r;
wire c_cyan   = area5 | coin_start | c_cyan_o;
wire anything = tg_bu | n21 | veh | c_red | c_cyan;
wire white_road = ~anything & (g_road | light);
wire bare     = ~g_road & ~n21 & ~tg_bu;
wire dither_road = g_dither & ~veh & g_road;
wire m1 = extend ? 1'b0       : tg_g;
wire m2 = extend ? tg_g       : white_road;
wire m3 = extend ? dither_road : grass_bu;
wire m4 = extend ? tg_bu      : bare;
wire c_blue   = area1 | m3 | (extend & ~g_road);
wire c_mag    = area2 | house_wa;
wire c_green  = area3 | m1;
wire c_yellow = area4 | m4 | explo_y;
wire c_white  = m2 | player_tire | oc_tire | house_w | dum_w | g_side;
wire c_black  = (~light & zone_tunnel & ~cararea) | player_bl | (dum_area & ~dum_r & ~dum_w);
wire bright   = white_road & ~extend;

logic [2:0] rbg;                                                // {G, B, R}
always_comb begin
    if      (c_red)    rbg = 3'b001;
    else if (c_black)  rbg = 3'b000;
    else if (c_white)  rbg = 3'b111;
    else if (c_cyan)   rbg = 3'b110;
    else if (c_yellow) rbg = 3'b101;
    else if (c_green)  rbg = 3'b100;
    else if (c_mag)    rbg = 3'b011;
    else if (c_blue)   rbg = 3'b010;
    else               rbg = 3'b000;
end
wire [7:0] lvl = bright ? 8'hFF : 8'hA0;

/////////////////////////////  score board overlay (LED matrix, 8 rows x 4 digits)  /////////////////////////////

function automatic [6:0] seg7(input [3:0] x);                  // 7448: {g f e d c b a}
    case (x)
        4'h0: seg7 = 7'h3F; 4'h1: seg7 = 7'h06; 4'h2: seg7 = 7'h5B; 4'h3: seg7 = 7'h4F;
        4'h4: seg7 = 7'h66; 4'h5: seg7 = 7'h6D; 4'h6: seg7 = 7'h7C; 4'h7: seg7 = 7'h07;
        4'h8: seg7 = 7'h7F; 4'h9: seg7 = 7'h67; 4'hA: seg7 = 7'h58; 4'hB: seg7 = 7'h4C;
        4'hC: seg7 = 7'h62; 4'hD: seg7 = 7'h69; 4'hE: seg7 = 7'h78; default: seg7 = 7'h00;
    endcase
endfunction

// screen position (sx 0-239 left to right, sy 0-359 top down); matrix at sx 210, sy 4, digits 7 x 11
wire [8:0] lx = g_sx - 9'd210;
wire [8:0] ly = g_sy - 9'd4;
wire       in_led = g_sx >= 9'd210 && g_sx < 9'd238 && g_sy >= 9'd4 && g_sy < 9'd92 && !g_blank;
logic [2:0] lrow;
logic [1:0] ldig;
logic [2:0] lpx;
logic [3:0] lpy;
always_comb begin
    lrow = 3'd0; ldig = 2'd0;
    for (int i = 0; i < 8; i++) if (ly >= 9'(11 * i)) lrow = 3'(i);
    for (int i = 0; i < 4; i++) if (lx >= 9'(7 * i)) ldig = 2'(i);
    lpx = 3'(lx - 9'(7 * ldig));
    lpy = 4'(ly - 9'(11 * lrow));
end
logic [15:0] lrow_v;
always_comb begin
    case (lrow)
        3'd0, 3'd1, 3'd2, 3'd3, 3'd4: lrow_v = best[lrow];
        3'd5:    lrow_v = score;
        3'd6:    lrow_v = {t_tens, players};
        default: lrow_v = {t_units, rank};
    endcase
end
wire [3:0] ldv  = lrow_v[4 * (3 - ldig) +: 4];
wire [6:0] lsg  = seg7(ldv);
wire       lflash = !game && entries != 9'd0 && rank[11:4] == 8'd0 && rank[3:0] != 4'd0 && rank[3:0] <= 4'd5 &&
                    lrow == 3'(rank[3:0] - 4'd1) && vs16;
wire seg_on = in_led && !lflash && (
       (lsg[0] && lpy == 4'd0 && lpx >= 3'd1 && lpx <= 3'd3) ||
       (lsg[1] && lpx == 3'd4 && lpy >= 4'd1 && lpy <= 4'd3) ||
       (lsg[2] && lpx == 3'd4 && lpy >= 4'd5 && lpy <= 4'd7) ||
       (lsg[3] && lpy == 4'd8 && lpx >= 3'd1 && lpx <= 3'd3) ||
       (lsg[4] && lpx == 3'd0 && lpy >= 4'd5 && lpy <= 4'd7) ||
       (lsg[5] && lpx == 3'd0 && lpy >= 4'd1 && lpy <= 4'd3) ||
       (lsg[6] && lpy == 4'd4 && lpx >= 3'd1 && lpx <= 3'd3));

/////////////////////////////  colour out  /////////////////////////////

wire [8:0] hs_at = 9'd392 + {{5{h_adj[3]}}, h_adj};
wire [8:0] vs_at = 9'd252 + {{5{v_adj[3]}}, v_adj};
always_ff @(posedge clk) begin
    ce_pix <= ce7;
    if (ce7) begin
        if (g_blank) begin
            video_r <= 8'd0; video_g <= 8'd0; video_b <= 8'd0;
        end else if (seg_on) begin
            video_r <= 8'hFF; video_g <= 8'h30; video_b <= 8'h20;
        end else begin
            video_r <= rbg[0] ? lvl : 8'd0;
            video_g <= rbg[2] ? lvl : 8'd0;
            video_b <= rbg[1] ? lvl : 8'd0;
        end
        video_hblank <= hb;
        video_vblank <= v8 | vz;
        video_hs     <= hc >= hs_at && hc < hs_at + 9'd32;
        video_vs     <= vc >= vs_at && vc < vs_at + 9'd4;
    end
end

/////////////////////////////  game state, once per frame  /////////////////////////////

// collisions seen during the frame (car body on another car / off the road; car on a pool or slip patch)
always_ff @(posedge clk) begin
    if (frame_tick) begin
        hit_body <= 1'b0; hit_slip <= 1'b0; hit_pool <= 1'b0;
    end else if (ce7 && !g_blank) begin
        if (player_body && (oc_body || !g_road)) hit_body <= 1'b1;
        if (player_area && slip)                 hit_slip <= 1'b1;
        if (player_area && pool_si)              hit_pool <= 1'b1;
    end
end

logic [2:0] cars_left = 3'd0;
logic       esel_d3 = 1'b0;
assign game_over_m = esel[3] && !esel_d3 && cars_left == 3'd0 && extend;
assign dummies = (cars_left > 3'd3) ? 2'd3 : cars_left[1:0];
wire [7:0] dd8 = dial_r[7:0] - dial_d;
wire signed [7:0] dd = $signed(dd8);

logic [15:0] lfsr = 16'hACE1;
wire  [1:0]  free_k = !oc_on[0] ? 2'd0 : !oc_on[1] ? 2'd1 : 2'd2;
wire         any_free = !oc_on[0] || !oc_on[1] || !oc_on[2];
wire  [1:0]  lane = pr39_q[1:0] + free_k;
wire signed [6:0] road_sh = 7'sd24 - $signed({2'b00, sp, 1'b0});   // road scroll, pixels per frame
wire signed [6:0] own_sh  = sp_irreg ? 7'sd16 : 7'sd12;           // other cars' own speed
wire signed [8:0] rel_q   = ({{2{road_sh[6]}}, road_sh} - {{2{own_sh[6]}}, own_sh}) <<< 2;

always_ff @(posedge clk) begin
    lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    esel_d3 <= esel[3];

    // cars left (IC46 193): up on EX.SIGNAL.CP, down on EXPLO.SEL D, cleared while no credit
    if (!credit)                    cars_left <= 3'd0;
    else if (ex_cp && cars_left != 3'd7) cars_left <= cars_left + 3'd1;
    else if (esel[3] && !esel_d3 && cars_left != 3'd0) cars_left <= cars_left - 3'd1;

    if (frame_tick && run) begin
        dial_d <= dial_r[7:0];
        // steering: wheel pulses retrigger the L / R one-shots; the car moves one line per frame while one runs
        if (dd > 0) str <= 3'd6; else if (str != 3'd0) str <= str - 3'd1;
        if (dd < 0) stl <= 3'd6; else if (stl != 3'd0) stl <= stl - 3'd1;

        if (!game) begin
            pmode <= 2'd0; pv <= PV_START; explo_st <= 1'b0; explo_cnt <= 4'd0; acci <= 1'b0;
        end else begin
            if (pmode == 2'd0) pmode <= 2'd1;
            if (pmode == 2'd1 && !explo_st) begin
                if (pv < PV_HOME) pv <= pv + 8'd1; else pmode <= 2'd2;
            end
            if (pmode == 2'd2 && !explo_st) begin
                if (str != 3'd0 && pv > 8'h00) pv <= pv - 8'd1;
                if (stl != 3'd0 && pv < 8'hD0) pv <= pv + 8'd1;
            end
            // crash -> explosion (16 steps on Vs/4), then back to the start position
            if (!explo_st && pmode == 2'd2 && hit_body) begin
                explo_st <= 1'b1; explo_cnt <= 4'd0; acci <= 1'b0;
            end else if (explo_st && vs_rise[1]) begin
                explo_cnt <= explo_cnt + 4'd1;
                if (explo_cnt == 4'hF) begin explo_st <= 1'b0; pv <= PV_START; pmode <= 2'd1; end
            end
            // spin on a pool / slip patch (0.47 s one-shot, retriggered)
            if (!explo_st && pmode == 2'd2 && (hit_slip || hit_pool)) begin
                acci <= 1'b1; acci_cnt <= 5'd28; acci_pool <= hit_pool;
            end else if (acci) begin
                if (acci_cnt == 5'd0) acci <= 1'b0;
                acci_cnt <= acci_cnt - 5'd1;
            end
        end

        // other cars: move by (road scroll - own speed), drift between R1-SIDE and L1-SIDE, leave off screen
        for (int k = 0; k < 3; k++) begin
            if (oc_on[k]) begin
                oc_y[k] <= oc_y[k] + 12'(rel_q);
                if (oc_y[k] > 12'sd1460 || oc_y[k] < -12'sd160) oc_on[k] <= 1'b0;
                if (vs2 && vs4) begin
                    if (oc_dir[k]) begin
                        if ({1'b0, oc_x[k]} + 9'd16 >= {1'b0, l1_v}) oc_dir[k] <= 1'b0; else oc_x[k] <= oc_x[k] + 8'd1;
                    end else begin
                        if (oc_x[k] <= r1_v) oc_dir[k] <= 1'b1; else oc_x[k] <= oc_x[k] - 8'd1;
                    end
                end
                if (oc_t[k] == 9'd0) begin oc_t[k] <= 9'd282; if (lfsr[k]) oc_dir[k] <= ~oc_dir[k]; end
                else oc_t[k] <= oc_t[k] - 9'd1;
            end
        end
        // spawn request every 32 frames (PR-39 at Vs/256, /512, /1K, Vs/4 = 1, SP.IRREG_n: D4 = request); lane from
        // D0-D1 plus the slot, colour (AREA 1 / 3 / 4) by slot
        if (vsd[4:0] == 5'd2 && pr39_q[4] && any_free) begin
            oc_on[free_k]  <= 1'b1;
            oc_x[free_k]   <= r1_v + 8'd2 + {2'b00, lane, 4'd0} + {4'd0, lane, 2'd0};
            oc_y[free_k]   <= (rel_q >= 9'sd0) ? -12'sd128 : 12'sd1440;
            oc_dir[free_k] <= lfsr[3];
            oc_col[free_k] <= (free_k == 2'd0) ? 3'd1 : (free_k == 2'd1) ? 3'd3 : 3'd4;
            oc_t[free_k]   <= 9'd282;
        end
    end
    if (car_cont_cl || reset) for (int k = 0; k < 3; k++) oc_on[k] <= 1'b0;
    if (reset) begin
        pv <= PV_START; pmode <= 2'd0; explo_st <= 1'b0; acci <= 1'b0; cars_left <= 3'd0;
    end
end

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = (sa < 10'd512) ? {7'd0, sa[8:0]} : {7'd0, entries[7:0], wr_ph[0]};
    pr_i[0].a_d    = wr_ph[0] ? wr_val[15:8] : wr_val[7:0];
    pr_i[0].a_we   = sa == 10'd512 && wr_req;
end

/////////////////////////////  sound board inputs (96598-P connector, "(S)" pads)  /////////////////////////////

// F-SOUND_n (sheet H IC25 74LS74: clocked by the other-car PROM enable, D = V8_n): here one whole line long after any
// line an other car is drawn on, so the engines (one sample per 1014 clocks) never miss it
logic fs_line = 1'b0, fs_hold = 1'b0;
always_ff @(posedge clk) begin
    if (line_tick) begin fs_hold <= fs_line; fs_line <= 1'b0; end
    else if (ce7 && g_oc)  fs_line <= 1'b1;
end
// EX.CP (sheet A IC85 7411): V2 tone AND Vs/16 AND EX.SIGNAL
wire ex_tone = V[1] & vs16 & ex_sig;
wire mycar_on = game & ~explo_st;
// byte 0: {MUTE (tilt / power-up one-shot), MY CAR SOUND ON, GAME, SHIFT, S-ACCE D-A}
// byte 1: {-, -, HISCORE_n, F-SOUND_n, EX.CP, S-ACCI_n (crash), NON ROAD & POOL SLIP (spin), SLIP ZONE}
wire [7:0] snd0 = {tclr, mycar_on, game, gear, acce};
// F-SOUND only while GAME: D-7's 7400 #55 gates the trigger with a second input taken as GAME (#unverified); without it
// the attract mode's other cars sounded
wire [7:0] snd1 = {2'b00, 1'b1, ~(fs_hold & game), ex_tone, ~explo_st, acci, zone_slip};
assign dsnd_0_i.src = {48'd0, snd1, snd0};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;
wire signed [17:0] mix = $signed({{2{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{2{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                       + $signed({{2{dsnd_2_o.out[15]}}, dsnd_2_o.out});
assign audio = (mix > 18'sd32767) ? 16'sd32767 : (mix < -18'sd32768) ? -16'sd32768 : mix[15:0];

endmodule
