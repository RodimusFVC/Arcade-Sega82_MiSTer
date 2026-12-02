//============================================================================
//  stactics_board.sv - Sega Space Tactics (8080A logic board, 4 x 4K bitmap-tile video pages)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME stactics.cpp (Frank Palazzolo, BSD-3-Clause)
//
//  clk = 46.40544 MHz (3 x the 15.46848 MHz crystal). Pixel = crystal / 3 = clk / 9, 8080 = crystal / 8 = clk / 24.
//  Raster 328 x 262, visible 256 x 232. The picture is seen in a mirror (FLIP_X), so the output is mirrored; CRT Flip
//  turns it 180 degrees. The mirror / monitor motors move the picture by (horiz_pos, vert_pos).
//  ROM banks: bank 1 port B = 8080 program (0x10000), bank 2 port B = colour PROM pr54 (0x20000), bank 0 port B =
//  LED beam ROM epr-217 (0x0C000). RAM pool: block 0 work RAM 256 B, blocks 1-4 = video pages B / D / E / F
//  (port A = CPU, port B = video), block 13 port A = the sound board's MN3005 delay line (2048 x 16 bit).
//  Video page: 000-3FF tile codes (32 x 32), 800-FFF 1-bit 8 x 8 tiles; page B's code high nibble = colour. Pages
//  D / E / F are drawn y_scroll lines lower (the offset RAM's last line written with D0 = 1).
//  Not on the monitor (cabinet lamps / LEDs): drawn as an overlay: score digits (top), the two LED beams (diagonals
//  from the bottom corners to the centre; LED positions = the cabinet artwork layout scaled to 256 x 232, #unverified) and
//  the red sight LED (lit while MOTOR is on). CRT Flip turns the overlay 180 degrees with the picture.
//  The credit / barrier / round indicators and the lamps are not drawn.
//  Sound board 116-0009: dsnd_0-2 (tools/dsnd_stactics.py) + the bucket-brigade echo (MN3005 / MN3101) here. The
//  SN76477 IC13 is part of dsnd_2 (its output feeds a modelled MB4391), so the pool's sn76477_0 stays in reset.
//============================================================================

module stactics_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,

    output chip_pool_pkg::t8080se_i_t t8080se_0_i,
    input  chip_pool_pkg::t8080se_o_t t8080se_0_o,
    output chip_pool_pkg::sn76477_i_t sn76477_0_i,
    output chip_pool_pkg::dsnd_i_t    dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_1_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_1_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_2_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_2_o,

    output logic [4:0][15:0] rom_a,
    input  logic [4:0][7:0]  rom_d,
    output logic [4:0][15:0] rom_a2,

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

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,
    input  logic        hs_access,

    output ram_pool_pkg::pram_i_t [13:0] pr_i,
    input  ram_pool_pkg::pram_o_t [13:0] pr_o
);

/////////////////////////////  timing  /////////////////////////////

logic [3:0] div = 4'd0;
logic [8:0] h = 9'd0, v = 9'd0;
wire        pix_ce = div == 4'd8;

logic [4:0] cdiv = 5'd0;
wire        cpu_ce = cdiv == 5'd23 && !pause;

always_ff @(posedge clk) begin
    div  <= pix_ce ? 4'd0 : div + 4'd1;
    cdiv <= (cdiv == 5'd23) ? 5'd0 : cdiv + 5'd1;
    if (pix_ce) begin
        if (h == 9'd327) begin
            h <= 9'd0;
            v <= (v == 9'd261) ? 9'd0 : v + 9'd1;
        end else
            h <= h + 9'd1;
    end
end

wire vbl_start = pix_ce && h == 9'd327 && v == 9'd231;          // first line of VBLANK next

/////////////////////////////  CPU  /////////////////////////////

wire [15:0] ca   = t8080se_0_o.a;
wire  [7:0] cdo  = t8080se_0_o.dout;
logic [7:0] status = 8'd0;                                      // 8080 status word: [0] INTA, [4] OUT, [6] INP
logic       cpu_int = 1'b0;

wire sel_rom  = ca[15:12] <= 4'h2;                              // 0000-2FFF
wire sel_wram = ca[15:11] == 5'b01000;                          // 4000-47FF (256 B, mirrored)
wire sel_pb   = ca[15:12] == 4'hB;
wire sel_pd   = ca[15:12] == 4'hD;
wire sel_pe   = ca[15:12] == 4'hE;
wire sel_pf   = ca[15:12] == 4'hF;
wire mem_wr   = ~t8080se_0_o.wr_n & ~status[4];
logic wr_d = 1'b0;
wire  wr_go   = mem_wr & ~wr_d;

// inputs: port 0 IN0, 1 IN1 (DIPs), 2 IN2, 3 IN3, 4 FAKE (up / down)
wire [7:0] in0 = in_ports[7:0];
wire [7:0] in1 = in_ports[15:8];
wire [7:0] in2 = in_ports[23:16];
wire [7:0] in3 = in_ports[31:24];
wire [7:0] inf = in_ports[39:32];

logic [7:0]  outlatch = 8'd0, audiolatch = 8'd0, lamplatch = 8'd0;
logic [7:0]  disp [16];
logic [7:0]  y_scroll_d = 8'd0, y_scroll_e = 8'd0, y_scroll_f = 8'd0;
logic [3:0]  frame_count = 4'd0;
logic        shot_standby = 1'b1, shot_arrive = 1'b0;
logic [8:0]  beam_state = 9'd0;
logic [3:0]  beam_step = 4'd0;
logic signed [8:0] vert_pos = 9'sd0, horiz_pos = 9'sd0;
logic [15:0] lfsr = 16'hACE1;

wire       motor_on = audiolatch[6];
wire [1:0] pal_bank = outlatch[7:6];
wire       motor_nr = !motor_on && (horiz_pos != 9'sd0 || vert_pos != 9'sd0);

// rising edges in the speed shift register (cyclic) -> LED beam states per frame = edges * 19 / 8
function automatic [3:0] beam_rate(input [7:0] d);
    logic [2:0] n;
    n = 3'd0;
    for (int i = 0; i < 8; i++) if (d[i] && !d[(i + 1) % 8]) n = n + 3'd1;
    case (n)
        3'd0: beam_rate = 4'd0;  3'd1: beam_rate = 4'd2;  3'd2: beam_rate = 4'd4;  3'd3: beam_rate = 4'd7;
        default: beam_rate = 4'd9;
    endcase
endfunction

always_ff @(posedge clk) begin
    lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    wr_d <= mem_wr;
    if (reset) begin
        status <= 8'd0;
        cpu_int <= 1'b0;
        outlatch <= 8'd0;
        audiolatch <= 8'd0;
        lamplatch <= 8'd0;
        y_scroll_d <= 8'd0; y_scroll_e <= 8'd0; y_scroll_f <= 8'd0;
        frame_count <= 4'd0;
        shot_standby <= 1'b1;
        shot_arrive <= 1'b0;
        beam_state <= 9'd0;
        beam_step <= 4'd0;
        vert_pos <= 9'sd0;
        horiz_pos <= 9'sd0;
        for (int i = 0; i < 16; i++) disp[i] <= 8'hFF;
    end else begin
        if (cpu_ce && t8080se_0_o.sync) status <= cdo;
        if (cpu_ce && t8080se_0_o.sync && cdo[0]) cpu_int <= 1'b0;          // INTA

        if (wr_go && ca[15:12] == 4'h6) begin
            case (ca[7:4])
                4'h0: outlatch[ca[2:0]]   <= cdo[0];
                4'h1: audiolatch[ca[2:0]] <= cdo[0];
                4'h2: lamplatch[ca[2:0]]  <= cdo[0];
                4'h3: beam_step <= beam_rate(cdo);
                4'h4: shot_standby <= 1'b0;
                4'h5: shot_arrive <= 1'b0;
                4'h6: disp[ca[3:0]] <= cdo;
                default: ;
            endcase
        end
        if (wr_go && ca[15:12] == 4'h8 && cdo[0]) begin                     // offset RAM: scroll start lines
            case (ca[10:8])
                3'd4: y_scroll_d <= ca[7:0];
                3'd5: y_scroll_e <= ca[7:0];
                3'd6: y_scroll_f <= ca[7:0];
                default: ;
            endcase
        end

        if (vbl_start) begin
            cpu_int <= 1'b1;                                                // RST 7, held until INTA
            frame_count <= frame_count + 4'd1;
            // LED beam: thresholds 8B / CA flag the shot's arrival; 100 ends it
            if (!shot_standby) begin
                if ((beam_state < 9'h08B && beam_state + {5'd0, beam_step} >= 9'h08B) ||
                    (beam_state < 9'h0CA && beam_state + {5'd0, beam_step} >= 9'h0CA)) shot_arrive <= 1'b1;
                if (beam_state + {5'd0, beam_step} >= 9'h100) begin
                    beam_state   <= 9'd0;
                    shot_standby <= 1'b1;
                end else
                    beam_state <= beam_state + {5'd0, beam_step};
            end
            // motors: joystick-driven while on, self-centring while off
            if (motor_on) begin
                if (!inf[0] && vert_pos > -9'sd128)  vert_pos  <= vert_pos - 9'sd1;
                if (!inf[1] && vert_pos < 9'sd127)   vert_pos  <= vert_pos + 9'sd1;
                if (!in3[5] && horiz_pos < 9'sd127)  horiz_pos <= horiz_pos + 9'sd1;
                if (!in3[6] && horiz_pos > -9'sd128) horiz_pos <= horiz_pos - 9'sd1;
            end else begin
                if (horiz_pos > 9'sd0) horiz_pos <= horiz_pos - 9'sd1; else if (horiz_pos < 9'sd0) horiz_pos <= horiz_pos + 9'sd1;
                if (vert_pos > 9'sd0)  vert_pos  <= vert_pos - 9'sd1;  else if (vert_pos < 9'sd0)  vert_pos  <= vert_pos + 9'sd1;
            end
        end
    end
end

logic [7:0] cpu_di;
always_comb begin
    case (ca[15:12])
        4'h0, 4'h1, 4'h2: cpu_di = rom_d[1];
        4'h4:  cpu_di = pr_o[0].a_q;
        4'h5:  cpu_di = {motor_nr, in0[6:0]};
        4'h6:  cpu_di = in1;
        4'h7:  cpu_di = {in2[7:4], frame_count[3], lfsr[2:0]};
        4'h8:  cpu_di = {~shot_arrive, in3[6:2], shot_standby, in3[0]};
        4'h9:  cpu_di = 8'h70 - vert_pos[7:0];
        4'hA:  cpu_di = horiz_pos[7:0] + 8'h88;
        4'hB:  cpu_di = pr_o[1].a_q;
        4'hD:  cpu_di = pr_o[2].a_q;
        4'hE:  cpu_di = pr_o[3].a_q;
        4'hF:  cpu_di = pr_o[4].a_q;
        default: cpu_di = 8'h00;
    endcase
    if (status[0]) cpu_di = 8'hFF;                                  // INTA: RST 7
end

always_comb begin
    t8080se_0_i         = '0;
    t8080se_0_i.reset_n = ~reset;
    t8080se_0_i.clken   = cpu_ce;
    t8080se_0_i.ready   = 1'b1;
    t8080se_0_i.hold    = 1'b0;
    t8080se_0_i.intr    = cpu_int;
    t8080se_0_i.di      = cpu_di;
end

always_comb begin
    sn76477_0_i       = '0;
    sn76477_0_i.reset = 1'b1;
end

/////////////////////////////  video  /////////////////////////////

// pixel h + 1 is built during pixel h: div 0 tile-code addresses, 3 tile-row addresses, 6 palette address, 8 out
logic [8:0] nx, nv;
always_comb begin
    nx = h + 9'd1;
    nv = v;
    if (nx == 9'd328) begin
        nx = 9'd0;
        nv = (v == 9'd261) ? 9'd0 : v + 9'd1;
    end
end
// mirror (FLIP_X); CRT Flip = 180 degrees: the unflipped output shows column 254 - h, so the flipped one shows h - 1
wire  [7:0] bxs = crt_flip ? nx[7:0] - 8'd2 : 8'd255 - nx[7:0];
wire  [8:0] bys = crt_flip ? 9'd231 - nv : nv;
wire signed [9:0] sxx = $signed({2'b00, bxs}) + {horiz_pos[8], horiz_pos};
wire signed [9:0] syy = $signed({1'b0, bys}) - {vert_pos[8], vert_pos};
wire        src_ok = sxx >= 10'sd0 && sxx < 10'sd256 && syy >= 10'sd0 && syy < 10'sd256;
wire  [7:0] sx = sxx[7:0], sy = syy[7:0];
wire  [7:0] yd = sy - y_scroll_d, ye = sy - y_scroll_e, yf = sy - y_scroll_f;

logic [11:0] va_b, va_d, va_e, va_f;
logic  [2:0] ln_b, ln_d, ln_e, ln_f, bit_r;
logic  [3:0] colr;
logic        ok_r, ok_r2;
logic  [9:0] pal_a;

always_ff @(posedge clk) begin
    case (div)
        4'd0: begin
            va_b <= {2'b00, sy[7:3], sx[7:3]};
            va_d <= {2'b00, yd[7:3], sx[7:3]};
            va_e <= {2'b00, ye[7:3], sx[7:3]};
            va_f <= {2'b00, yf[7:3], sx[7:3]};
            ln_b <= sy[2:0]; ln_d <= yd[2:0]; ln_e <= ye[2:0]; ln_f <= yf[2:0];
            bit_r <= 3'd7 - sx[2:0];
            ok_r <= src_ok;
        end
        4'd3: begin
            colr <= pr_o[1].b_q[7:4];
            va_b <= {1'b1, pr_o[1].b_q, ln_b};
            va_d <= {1'b1, pr_o[2].b_q, ln_d};
            va_e <= {1'b1, pr_o[3].b_q, ln_e};
            va_f <= {1'b1, pr_o[4].b_q, ln_f};
            ok_r2 <= ok_r;
        end
        4'd6: pal_a <= ok_r2 ? {pal_bank, pr_o[2].b_q[bit_r], pr_o[3].b_q[bit_r], pr_o[4].b_q[bit_r],
                                pr_o[1].b_q[bit_r], colr} : 10'd0;
        default: ;
    endcase
end

/////////////////////////////  cabinet overlay: score, LED beams  /////////////////////////////

// LED beam ROM: the 8 bytes of this frame's beam state (LED i = byte i[5:3] at {i[3], i[5:4], state}, bit i[2:0]),
// read in VBLANK lines 233-240 (one byte per line), after vbl_start has stepped the state
wire  [8:0] bm_g9 = v - 9'd233;
wire  [2:0] bm_g  = bm_g9[2:0];
logic [63:0] beam_bits = 64'd0;
always_ff @(posedge clk) if (pix_ce && h == 9'd300 && v >= 9'd233 && v < 9'd241) beam_bits[{bm_g, 3'd0} +: 8] <= rom_d[0];

// left-beam LED rectangles {x0, x1, y0, y1} (x1 = 0: off the picture; LEDs 0-4 are left of / below it, 15 / 31 / 47 /
// 63 have no LED); the right beam is the same LEDs mirrored (x = 255 - h)
function automatic [29:0] led_rect(input [5:0] i);
    case (i)
        6'd5: led_rect = {7'd0, 7'd2, 8'd213, 8'd216};
        6'd6: led_rect = {7'd2, 7'd5, 8'd210, 8'd213};
        6'd7: led_rect = {7'd5, 7'd8, 8'd207, 8'd210};
        6'd8: led_rect = {7'd8, 7'd12, 8'd204, 8'd207};
        6'd9: led_rect = {7'd12, 7'd15, 8'd202, 8'd204};
        6'd10: led_rect = {7'd15, 7'd18, 8'd199, 8'd202};
        6'd11: led_rect = {7'd18, 7'd21, 8'd196, 8'd199};
        6'd12: led_rect = {7'd21, 7'd24, 8'd193, 8'd196};
        6'd13: led_rect = {7'd24, 7'd28, 8'd190, 8'd193};
        6'd14: led_rect = {7'd28, 7'd31, 8'd187, 8'd190};
        6'd16: led_rect = {7'd31, 7'd34, 8'd184, 8'd187};
        6'd17: led_rect = {7'd34, 7'd37, 8'd181, 8'd184};
        6'd18: led_rect = {7'd37, 7'd40, 8'd178, 8'd181};
        6'd19: led_rect = {7'd40, 7'd44, 8'd175, 8'd178};
        6'd20: led_rect = {7'd44, 7'd47, 8'd173, 8'd175};
        6'd21: led_rect = {7'd47, 7'd49, 8'd171, 8'd173};
        6'd22: led_rect = {7'd49, 7'd52, 8'd169, 8'd171};
        6'd23: led_rect = {7'd52, 7'd54, 8'd167, 8'd169};
        6'd24: led_rect = {7'd54, 7'd56, 8'd165, 8'd167};
        6'd25: led_rect = {7'd56, 7'd59, 8'd163, 8'd165};
        6'd26: led_rect = {7'd59, 7'd61, 8'd161, 8'd163};
        6'd27: led_rect = {7'd61, 7'd64, 8'd159, 8'd161};
        6'd28: led_rect = {7'd64, 7'd66, 8'd157, 8'd159};
        6'd29: led_rect = {7'd66, 7'd68, 8'd155, 8'd157};
        6'd30: led_rect = {7'd68, 7'd71, 8'd153, 8'd155};
        6'd32: led_rect = {7'd71, 7'd73, 8'd151, 8'd153};
        6'd33: led_rect = {7'd73, 7'd76, 8'd149, 8'd151};
        6'd34: led_rect = {7'd76, 7'd78, 8'd147, 8'd149};
        6'd35: led_rect = {7'd78, 7'd80, 8'd145, 8'd147};
        6'd36: led_rect = {7'd80, 7'd83, 8'd144, 8'd145};
        6'd37: led_rect = {7'd83, 7'd85, 8'd142, 8'd144};
        6'd38: led_rect = {7'd85, 7'd88, 8'd140, 8'd142};
        6'd39: led_rect = {7'd88, 7'd90, 8'd138, 8'd140};
        6'd40: led_rect = {7'd90, 7'd92, 8'd136, 8'd138};
        6'd41: led_rect = {7'd92, 7'd95, 8'd134, 8'd136};
        6'd42: led_rect = {7'd95, 7'd96, 8'd133, 8'd134};
        6'd43: led_rect = {7'd96, 7'd98, 8'd132, 8'd133};
        6'd44: led_rect = {7'd98, 7'd100, 8'd131, 8'd132};
        6'd45: led_rect = {7'd100, 7'd101, 8'd130, 8'd131};
        6'd46: led_rect = {7'd101, 7'd103, 8'd129, 8'd130};
        6'd48: led_rect = {7'd103, 7'd104, 8'd128, 8'd129};
        6'd49: led_rect = {7'd104, 7'd106, 8'd127, 8'd128};
        6'd50: led_rect = {7'd106, 7'd108, 8'd126, 8'd127};
        6'd51: led_rect = {7'd108, 7'd109, 8'd125, 8'd126};
        6'd52: led_rect = {7'd109, 7'd111, 8'd124, 8'd125};
        6'd53: led_rect = {7'd111, 7'd112, 8'd123, 8'd124};
        6'd54: led_rect = {7'd112, 7'd114, 8'd122, 8'd123};
        6'd55: led_rect = {7'd114, 7'd116, 8'd121, 8'd122};
        6'd56: led_rect = {7'd116, 7'd117, 8'd120, 8'd121};
        6'd57: led_rect = {7'd117, 7'd119, 8'd119, 8'd120};
        6'd58: led_rect = {7'd119, 7'd120, 8'd118, 8'd119};
        6'd59: led_rect = {7'd120, 7'd122, 8'd117, 8'd118};
        6'd60: led_rect = {7'd122, 7'd124, 8'd116, 8'd117};
        6'd61: led_rect = {7'd124, 7'd125, 8'd116, 8'd117};
        6'd62: led_rect = {7'd125, 7'd127, 8'd115, 8'd116};
        default: led_rect = 30'd0;
    endcase
endfunction

// HBLANK of line v: scan the 64 LEDs (one per clock) for the lit ones on line v + 1 (at most 2 per line), then load
// them as the line's spans
// overlay coordinates: CRT Flip turns the overlay 180 degrees with the picture (oh = 255 - h, ov = 231 - v)
wire  [8:0] v_nx0 = (v == 9'd261) ? 9'd0 : v + 9'd1;
wire  [8:0] v_nx  = crt_flip ? 9'd231 - v_nx0 : v_nx0;                  // line v + 1 in overlay coordinates
wire  [8:0] oh = crt_flip ? 9'd255 - h : h;
wire  [8:0] ov = crt_flip ? 9'd231 - v : v;
logic [6:0] bm_i = 7'd64;
wire [29:0] bm_r = led_rect(bm_i[5:0]);
logic [6:0] sp_x0 [2], sp_x1 [2], ln_x0 [2], ln_x1 [2];
logic [1:0] sp_v = 2'd0, ln_v = 2'd0;
always_ff @(posedge clk) begin
    if (pix_ce && h == 9'd256) begin
        bm_i <= 7'd0;
        sp_v <= 2'd0;
    end else if (!bm_i[6]) begin
        bm_i <= bm_i + 7'd1;
        if (beam_bits[bm_i[5:0]] && bm_r[22:16] != 7'd0 && v_nx0 < 9'd232 && v_nx >= {1'b0, bm_r[15:8]} && v_nx < {1'b0, bm_r[7:0]}) begin
            if (!sp_v[0]) begin sp_v[0] <= 1'b1; sp_x0[0] <= bm_r[29:23]; sp_x1[0] <= bm_r[22:16]; end
            else          begin sp_v[1] <= 1'b1; sp_x0[1] <= bm_r[29:23]; sp_x1[1] <= bm_r[22:16]; end
        end
    end
    if (pix_ce && h == 9'd327) begin
        ln_v <= sp_v; ln_x0 <= sp_x0; ln_x1 <= sp_x1;
    end
end
wire  [6:0] bm_x = h[7] ? ~h[6:0] : h[6:0];                           // left / right symmetric: no flip needed
wire beam_on = h < 9'd256 && v < 9'd232 &&
               ((ln_v[0] && bm_x >= ln_x0[0] && bm_x < ln_x1[0]) || (ln_v[1] && bm_x >= ln_x0[1] && bm_x < ln_x1[1]));
// sight LED: 2 x 2 at the centre (layout 317-321, 233-237)
wire sight_on = motor_on && v < 9'd232 && (oh == 9'd127 || oh == 9'd128) && (ov == 9'd113 || ov == 9'd114);

function automatic [6:0] seg7(input [3:0] x);                  // 7448: {g f e d c b a}
    case (x)
        4'h0: seg7 = 7'h3F; 4'h1: seg7 = 7'h06; 4'h2: seg7 = 7'h5B; 4'h3: seg7 = 7'h4F;
        4'h4: seg7 = 7'h66; 4'h5: seg7 = 7'h6D; 4'h6: seg7 = 7'h7C; 4'h7: seg7 = 7'h07;
        4'h8: seg7 = 7'h7F; 4'h9: seg7 = 7'h67; 4'hA: seg7 = 7'h58; 4'hB: seg7 = 7'h4C;
        4'hC: seg7 = 7'h62; 4'hD: seg7 = 7'h69; 4'hE: seg7 = 7'h78; default: seg7 = 7'h00;
    endcase
endfunction

// six score digits, 8 x 11 cells from x 104, y 2 (segments 1 pixel thick in a 5 x 9 box)
wire [8:0] dx  = oh - 9'd104;
wire [8:0] dy  = ov - 9'd2;
wire       in_digits = h < 9'd256 && v < 9'd232 && oh >= 9'd104 && oh < 9'd152 && ov >= 9'd2 && ov < 9'd13;
wire [2:0] dn  = dx[8:3] < 6 ? dx[5:3] : 3'd0;
wire [2:0] px  = dx[2:0];
wire [3:0] py  = dy[3:0];
wire [6:0] sg  = seg7(~disp[{1'b0, dn} + 4'd1][3:0]);
wire seg_on = in_digits && (
       (sg[0] && py == 4'd0 && px >= 3'd1 && px <= 3'd3) ||
       (sg[1] && px == 3'd4 && py >= 4'd1 && py <= 4'd3) ||
       (sg[2] && px == 3'd4 && py >= 4'd5 && py <= 4'd7) ||
       (sg[3] && py == 4'd8 && px >= 3'd1 && px <= 3'd3) ||
       (sg[4] && px == 3'd0 && py >= 4'd5 && py <= 4'd7) ||
       (sg[5] && px == 3'd0 && py >= 4'd1 && py <= 4'd3) ||
       (sg[6] && py == 4'd4 && px >= 3'd1 && px <= 3'd3));

/////////////////////////////  colour out  /////////////////////////////

wire hblank_n = h < 9'd256;
wire vblank_n = v < 9'd232;
wire [8:0] hs_at = 9'd272 + {{5{h_adj[3]}}, h_adj};
wire [8:0] vs_at = 9'd240 + {{5{v_adj[3]}}, v_adj};
wire [3:0] pq = rom_d[2][3:0];

always_ff @(posedge clk) begin
    ce_pix <= pix_ce;
    if (pix_ce) begin
        if (seg_on) begin
            video_r <= 8'hFF; video_g <= 8'h30; video_b <= 8'h20;   // red LED digits
        end else if (sight_on) begin
            video_r <= 8'hFF; video_g <= 8'h20; video_b <= 8'h20;   // red sight LED
        end else if (beam_on) begin
            video_r <= 8'h20; video_g <= 8'hFF; video_b <= 8'h20;   // green beam LEDs (layout green_disc)
        end else begin
            video_r <= {8{pq[0]}};
            video_g <= (pq[1] ? 8'hFF : 8'h00) - (pq[3] ? 8'hCC : 8'h00);
            video_b <= {8{pq[2]}};
        end
        video_hblank <= ~hblank_n;
        video_vblank <= ~vblank_n;
        video_hs     <= h >= hs_at && h < hs_at + 9'd24;
        video_vs     <= v >= vs_at && v < vs_at + 9'd3;
    end
end

/////////////////////////////  sound  /////////////////////////////

// dsnd sources: byte 0 = the sound board's latch lines (LS259 IC58 through 7416s: NOT the bits, low = active), byte 1 =
// the 74154 IC43 write strobes (low during the write: 60A0 BOMB, 60B0 EXPLOSION, 60C0 UFO HIT, 60D0 INV HIT, 60E0
// CHARACTER SOUND) + bit 5 /PLAYER SHOT SOUND (sheet I: NAND of MOTOR and the LS377's 8Q = beam ROM D7 with NOT beam A7;
// the LS377 follows the LED row scan, so 8Q is taken as "D7 set in any of the frame's 8 beam bytes")
wire       snd_wr = mem_wr && ca[15:12] == 4'h6;
wire [4:0] snd_stb_n = ~({5{snd_wr}} & {ca[7:4] == 4'hE, ca[7:4] == 4'hD, ca[7:4] == 4'hC, ca[7:4] == 4'hB, ca[7:4] == 4'hA});
logic      shot8q = 1'b0;
always_ff @(posedge clk) if (vbl_start)
    shot8q <= beam_bits[7] | beam_bits[15] | beam_bits[23] | beam_bits[31] | beam_bits[39] | beam_bits[47] | beam_bits[55] | beam_bits[63];
wire       shot_snd_n = ~(motor_on && shot8q && !beam_state[7]);
assign dsnd_0_i.src = {48'd0, 2'b11, shot_snd_n, snd_stb_n, ~audiolatch};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;

// MN3005 IC6 (4096 stages = 2048 samples) clocked by the MN3101 IC7 (47K + 15K, 820p; 1 / (2.2 R C) = 8.94 kHz, taken
// as the oscillator law: 229 ms). Input = dsnd_2's OUTR (BBD MIX AMP through the IC4 filters) + the IC5b feedback
// (C20 / R31 / R32 / R26: 0.512 of the output); output -> the IC5a filter (three one-pole 2.1 kHz) -> FRONT MIX AMP
// (ECHO_G below) and the speaker average. One delay read + write per clock: block 13 port A, two bytes.
localparam int BBD_DIV = 5191;                                  // 46.40544 MHz / 8.94 kHz
logic [12:0] bbd_div = 13'd0;
logic [10:0] bbd_ptr = 11'd0;
logic  [2:0] bbd_st = 3'd0;
logic  [7:0] bbd_lo = 8'd0;
logic signed [15:0] bbd_out = 16'sd0, bbd_wd = 16'sd0;
logic signed [17:0] bbd_y1 = 18'sd0, bbd_y2 = 18'sd0, bbd_y3 = 18'sd0;
wire         bbd_hi = bbd_st == 3'd3 || bbd_st == 3'd4 || bbd_st == 3'd6;
wire signed [35:0] bbd_fbp = bbd_y3 * 18'sd16777;               // x 0.512 (Q15)
wire signed [17:0] bbd_in  = $signed({{2{dsnd_2_o.out_r[15]}}, dsnd_2_o.out_r}) + bbd_fbp[32:15];
always_ff @(posedge clk) begin
    if (reset) begin
        bbd_div <= 13'd0;
        bbd_st  <= 3'd0;
    end else begin
        bbd_div <= (bbd_div == 13'(BBD_DIV - 1)) ? 13'd0 : bbd_div + 13'd1;
        case (bbd_st)
            3'd0: if (bbd_div == 13'd0) bbd_st <= 3'd1;
            3'd3: begin bbd_lo <= pr_o[13].a_q; bbd_st <= 3'd4; end
            3'd4: begin
                bbd_wd <= (bbd_in > 18'sd32767) ? 16'sd32767 : (bbd_in < -18'sd32768) ? -16'sd32768 : bbd_in[15:0];
                bbd_st <= 3'd5;
            end
            3'd5: begin bbd_out <= {pr_o[13].a_q, bbd_lo}; bbd_st <= 3'd6; end
            3'd7: begin bbd_ptr <= bbd_ptr + 11'd1; bbd_st <= 3'd0; end
            default: bbd_st <= bbd_st + 3'd1;
        endcase
    end
    if (dsnd_0_o.sample) begin
        bbd_y1 <= bbd_y1 + (($signed({{2{bbd_out[15]}}, bbd_out}) - bbd_y1) >>> 2);
        bbd_y2 <= bbd_y2 + ((bbd_y1 - bbd_y2) >>> 2);
        bbd_y3 <= bbd_y3 + ((bbd_y2 - bbd_y3) >>> 2);
    end
end

// mono = (UPPER + LOWER) / 2: dsnd_0 / dsnd_1 carry their shares; the echo = IC5a (x 0.96) -> VR13 + 5.1K into R8 22K
// (VR13 = 20K, tools/dsnd_stactics.py TRIM) x 0.5, x 3.2 for the send's own scale (dsnd SCALE 1 / 2.5, SEND_SCALE 1 / 8).
// /MUTE low (latch Q0 = 1) or /SOUND ON high (Q7 = 0) shunts both outputs through R268 / R269 220R after R7 / R4 2.2K
localparam logic signed [17:0] ECHO_G = 18'sd44115;            // Q15: 0.96 x 22 / 25.1 x 0.5 x 3.2 = 1.346
wire signed [35:0] snd_echo = bbd_y3 * ECHO_G;
wire signed [18:0] snd_sum  = $signed({{3{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{3{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                            + $signed({snd_echo[32], snd_echo[32:15]});
wire               snd_shunt = audiolatch[0] || !audiolatch[7];
wire signed [18:0] snd_out  = snd_shunt ? (snd_sum >>> 4) + (snd_sum >>> 5) : snd_sum;
assign audio = (snd_out > 19'sd32767) ? 16'sd32767 : (snd_out < -19'sd32768) ? -16'sd32768 : snd_out[15:0];

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[1] = {2'd0, ca[13:0]};
    rom_a[2] = {6'd0, pal_a};
    rom_a[0] = {4'hC, 1'b0, bm_g[0], bm_g[2:1], beam_state[7:0]};
end

wire [2:0] hs_page = hs_address[15:12] == 4'hB ? 3'd1 : hs_address[15:12] == 4'hD ? 3'd2 :
                      hs_address[15:12] == 4'hE ? 3'd3 : hs_address[15:12] == 4'hF ? 3'd4 : 3'd0;
wire [3:0] hs_pg   = {4{hs_access}} & {hs_page == 3'd4, hs_page == 3'd3, hs_page == 3'd2, hs_page == 3'd1};

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {8'd0, ca[7:0]};
    pr_i[0].a_d    = cdo;
    pr_i[0].a_we   = mem_wr & sel_wram;
    pr_i[1].a_addr = {4'd0, ca[11:0]};
    pr_i[1].a_d    = cdo;
    pr_i[1].a_we   = mem_wr & sel_pb;
    pr_i[1].b_addr = hs_pg[0] ? {4'd0, hs_address[11:0]} : {4'd0, va_b};
    pr_i[1].b_d    = hs_data_in;
    pr_i[1].b_we   = hs_write && hs_page == 3'd1;
    pr_i[2].a_addr = {4'd0, ca[11:0]};
    pr_i[2].a_d    = cdo;
    pr_i[2].a_we   = mem_wr & sel_pd;
    pr_i[2].b_addr = hs_pg[1] ? {4'd0, hs_address[11:0]} : {4'd0, va_d};
    pr_i[2].b_d    = hs_data_in;
    pr_i[2].b_we   = hs_write && hs_page == 3'd2;
    pr_i[3].a_addr = {4'd0, ca[11:0]};
    pr_i[3].a_d    = cdo;
    pr_i[3].a_we   = mem_wr & sel_pe;
    pr_i[3].b_addr = hs_pg[2] ? {4'd0, hs_address[11:0]} : {4'd0, va_e};
    pr_i[3].b_d    = hs_data_in;
    pr_i[3].b_we   = hs_write && hs_page == 3'd3;
    pr_i[4].a_addr = {4'd0, ca[11:0]};
    pr_i[4].a_d    = cdo;
    pr_i[4].a_we   = mem_wr & sel_pf;
    pr_i[4].b_addr = hs_pg[3] ? {4'd0, hs_address[11:0]} : {4'd0, va_f};
    pr_i[4].b_d    = hs_data_in;
    pr_i[4].b_we   = hs_write && hs_page == 3'd4;
    pr_i[13].a_addr = {4'd0, bbd_ptr, bbd_hi};
    pr_i[13].a_d    = bbd_hi ? bbd_wd[15:8] : bbd_wd[7:0];
    pr_i[13].a_we   = bbd_st == 3'd5 || bbd_st == 3'd6;
end

// hiscore port: the scores sit in video pages D / E / F (hiscore.dat D700 / E700 / F700); page B000-BFFF too.
// The page's port B switches from the video fetch to it only while the hiscore module reads / writes (CPU paused).
assign hs_data_out = hs_page == 3'd1 ? pr_o[1].b_q : hs_page == 3'd2 ? pr_o[2].b_q :
                     hs_page == 3'd3 ? pr_o[3].b_q : hs_page == 3'd4 ? pr_o[4].b_q : 8'h00;

endmodule
