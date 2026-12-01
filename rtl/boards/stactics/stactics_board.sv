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
//  (port A = CPU, port B = video).
//  Video page: 000-3FF tile codes (32 x 32), 800-FFF 1-bit 8 x 8 tiles; page B's code high nibble = colour. Pages
//  D / E / F are drawn y_scroll lines lower (the offset RAM's last line written with D0 = 1).
//  Not on the monitor (cabinet lamps / LEDs): drawn as an overlay: score digits (top), the two LED beams (sides).
//  The credit / barrier / round indicators and the lamps are not drawn. No sound (SN76477 + discrete board).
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

    output logic  [7:0] hs_data_out,

    output ram_pool_pkg::pram_i_t [5:0] pr_i,
    input  ram_pool_pkg::pram_o_t [5:0] pr_o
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
wire  [7:0] bxs = crt_flip ? nx[7:0] : 8'd255 - nx[7:0];        // mirror (FLIP_X); CRT Flip = 180 degrees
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

// beam LED row for this line: 64 LEDs, 3 lines each, from line 40 (LED 63) down to line 231 (LED 0)
logic [5:0] led_i;
logic [1:0] led_sub;
logic [7:0] beam_q;
always_ff @(posedge clk) begin
    if (pix_ce && h == 9'd327) begin
        if (v == 9'd39) begin led_i <= 6'd63; led_sub <= 2'd0; end
        else if (led_sub == 2'd2) begin led_sub <= 2'd0; led_i <= led_i - 6'd1; end
        else led_sub <= led_sub + 2'd1;
    end
    if (h == 9'd300) beam_q <= rom_d[0];
end
wire beam_on = v >= 9'd40 && v < 9'd232 && beam_q[led_i[2:0]] && led_sub != 2'd2;

function automatic [6:0] seg7(input [3:0] x);                  // 7448: {g f e d c b a}
    case (x)
        4'h0: seg7 = 7'h3F; 4'h1: seg7 = 7'h06; 4'h2: seg7 = 7'h5B; 4'h3: seg7 = 7'h4F;
        4'h4: seg7 = 7'h66; 4'h5: seg7 = 7'h6D; 4'h6: seg7 = 7'h7C; 4'h7: seg7 = 7'h07;
        4'h8: seg7 = 7'h7F; 4'h9: seg7 = 7'h67; 4'hA: seg7 = 7'h58; 4'hB: seg7 = 7'h4C;
        4'hC: seg7 = 7'h62; 4'hD: seg7 = 7'h69; 4'hE: seg7 = 7'h78; default: seg7 = 7'h00;
    endcase
endfunction

// six score digits, 8 x 11 cells from x 104, y 2 (segments 1 pixel thick in a 5 x 9 box)
wire [8:0] dx  = h - 9'd104;
wire [8:0] dy  = v - 9'd2;
wire       in_digits = h >= 9'd104 && h < 9'd152 && v >= 9'd2 && v < 9'd13;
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
wire side_beam = beam_on && ((h >= 9'd2 && h < 9'd5) || (h >= 9'd251 && h < 9'd254));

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
        end else if (side_beam) begin
            video_r <= 8'hFF; video_g <= 8'h20; video_b <= 8'h20;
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

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[1] = {2'd0, ca[13:0]};
    rom_a[2] = {6'd0, pal_a};
    rom_a[0] = {4'hC, 1'b0, led_i[3], led_i[5:4], beam_state[7:0]};
end

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {8'd0, ca[7:0]};
    pr_i[0].a_d    = cdo;
    pr_i[0].a_we   = mem_wr & sel_wram;
    pr_i[1].a_addr = {4'd0, ca[11:0]};
    pr_i[1].a_d    = cdo;
    pr_i[1].a_we   = mem_wr & sel_pb;
    pr_i[1].b_addr = {4'd0, va_b};
    pr_i[2].a_addr = {4'd0, ca[11:0]};
    pr_i[2].a_d    = cdo;
    pr_i[2].a_we   = mem_wr & sel_pd;
    pr_i[2].b_addr = {4'd0, va_d};
    pr_i[3].a_addr = {4'd0, ca[11:0]};
    pr_i[3].a_d    = cdo;
    pr_i[3].a_we   = mem_wr & sel_pe;
    pr_i[3].b_addr = {4'd0, va_e};
    pr_i[4].a_addr = {4'd0, ca[11:0]};
    pr_i[4].a_d    = cdo;
    pr_i[4].a_we   = mem_wr & sel_pf;
    pr_i[4].b_addr = {4'd0, va_f};
end

assign hs_data_out = 8'h00;
assign audio = 16'sd0;

endmodule
