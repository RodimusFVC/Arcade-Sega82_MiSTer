//============================================================================
//  turbo_board.sv - Sega Z80-3D system, Turbo (834-0119 CPU board, 834-0121 PROM board)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME turbo.cpp / turbo_v.cpp (Alex Pasadyn, Howie Cohen, Frank Palazzolo, Ernesto Corvi, Aaron Giles, BSD-3-Clause)
//
//  clk = 39.936 MHz (2 x the 19.968 MHz crystal). Z80 = crystal / 4 = clk / 8, pixel = clk / 8 (4.992 MHz), sprite
//  sub-pixel = clk / 4 (the sprite VCO is sampled twice per pixel). Raster 320 x 264, visible 256 x 224; the output
//  runs at the sub-pixel rate (512 x 224 visible).
//  Picture pipeline, one pixel slot (8 clk) per stage: A = road ROM x5 + character pixel, B = PR-1115 (area), PR-1114 /
//  PR-1117 (road colour), PR-1118 (character colour), sprite position RAM; C = two sub-pixels: sprite levels, then
//  PR-1116 (collision) / PR-1122 -> PR-1123 -> PR-1121 (priority, mux, palette), one PROM stage per 2 clk.
//  Sprites: during the HBLANK of line y the 16 sprite entries are evaluated for line y + 2 (PR-1119 Y-step, offset
//  write-back) and each live level's ROM bytes (from its offset, 128 bytes, either direction) are fetched from the
//  index-0 image at 0x40000 + level x 16K (DDR3, row port) into that level's line cache.
//  ROM banks: 1 port B = Z80 (core_byte[1]: turbo_enc ROM XOR on read), 1 port A = road (0x16000), 0 port B = fg
//  tiles (0x0C000), 5-13 port B = PR-1114, 1115, 1116, 1117, 1118, 1119, 1121, 1122, 1123 (one block each), 2 port
//  B = PR-1279 (sound board PROM IC40 at 0x21000).
//  RAM pool: block 0 work RAM 2K (port B = hiscore), 1 video RAM 2K, 2 sprite position RAM 1K, 3 sprite RAM 128 B.
//  The score LEDs (i8279 display) are drawn as an overlay; the other cabinet lamps / meters are not.
//  Sound: Sound Board 834-0123 as three dsnd_engine programs (tools/dsnd_turbo.py, MRA index 5): sources = 8255 #2
//  ports A / B / C, the PR-1279 byte at {SW4 = DSW3 bit 7, OSEL2, OSEL1, OSEL0}, DSW3 bit 7 (sound system: cockpit
//  stereo / upright mono).
//  CRT Flip: not available (the sprite levels and road only run forwards; a flip needs a frame buffer).
//============================================================================

module turbo_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,
    input  logic [15:0] dial,            // [7:0] steering (IPT_DIAL position), [15:8] accelerator pedal 0-255
    input  logic  [7:0] core_byte,

    output chip_pool_pkg::z80sed_i_t  z80sed_0_i,
    input  chip_pool_pkg::z80sed_o_t  z80sed_0_o,
    output chip_pool_pkg::i8279_i_t   i8279_0_i,
    input  chip_pool_pkg::i8279_o_t   i8279_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_1_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_1_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_2_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_2_o,

    output logic [13:0][15:0] rom_a,
    input  logic [13:0][7:0]  rom_d,
    output logic [13:0][15:0] rom_a2,
    input  logic [13:0][7:0]  rom_d2,

    output logic        spr_req,         // DDR3 row port (ddr_rom): one 64-bit word per request
    output logic [24:0] spr_addr,
    input  logic [63:0] spr_q,
    input  logic        spr_rdy,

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
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,
    input  logic        hs_access,

    output ram_pool_pkg::pram_i_t [12:0] pr_i,
    input  ram_pool_pkg::pram_o_t [12:0] pr_o
);

/////////////////////////////  timing  /////////////////////////////

logic [2:0] div = 3'd0;
logic [8:0] h = 9'd0, v = 9'd0;
wire        pix_ce = div == 3'd7;
wire        cpu_ce = pix_ce & ~pause;
logic [4:0] kdiv = 5'd0;

always_ff @(posedge clk) begin
    div  <= div + 3'd1;
    kdiv <= kdiv + 5'd1;
    if (pix_ce) begin
        if (h == 9'd319) begin
            h <= 9'd0;
            v <= (v == 9'd263) ? 9'd0 : v + 9'd1;
        end else
            h <= h + 9'd1;
    end
end

/////////////////////////////  main CPU  /////////////////////////////

wire [15:0] ca    = z80sed_0_o.a;
wire  [7:0] cdo   = z80sed_0_o.dout;
wire        mreq  = ~z80sed_0_o.mreq_n;
wire        rd    = ~z80sed_0_o.rd_n;
wire        wr    = ~z80sed_0_o.wr_n;
wire        intak = ~z80sed_0_o.m1_n & ~z80sed_0_o.iorq_n;
wire        cpu_wr = mreq & wr;
wire        cpu_rd = mreq & rd;
logic       wr_d = 1'b0, rd_d = 1'b0;
wire        wr_go = cpu_wr & ~wr_d;
wire        rd_go = cpu_rd & ~rd_d;

wire sel_rom  = ca[15:13] <= 3'd2;                              // 0000-5FFF
wire sel_spr  = ca[15:11] == 5'b10100;                          // A000-A7FF (A0FF mirrored)
wire sel_lat  = ca[15:11] == 5'b10101;                          // A800-AFFF
wire sel_pos  = ca[15:11] == 5'b10110;                          // B000-B7FF (1K mirrored)
wire sel_anr  = ca[15:11] == 5'b10111;                          // B800-BFFF analog reset
wire sel_vram = ca[15:11] == 5'b11100;                          // E000-E7FF
wire sel_clr  = ca[15:11] == 5'b11101;                          // E800-EFFF collision clear
wire sel_wram = ca[15:11] == 5'b11110;                          // F000-F7FF
wire sel_ppi  = ca[15:10] == 6'b111110;                         // F800-FBFF (8255 x4)
wire sel_kbd  = ca[15:8] == 8'hFC;                              // FC00-FCFF i8279
wire sel_in0  = ca[15:8] == 8'hFD;
wire sel_col  = ca[15:8] == 8'hFE;

wire [7:0] in0  = in_ports[7:0];
wire [7:0] dsw1 = in_ports[15:8];
wire [7:0] dsw2 = in_ports[23:16];
wire [7:0] dsw3 = in_ports[31:24];

wire [7:0] pedal = dial[15:8];
wire [1:0] pedal_g = {pedal[7], pedal[7] ^ pedal[6]} ^ 2'b11;   // inverted 2-bit Gray code

logic [3:0][7:0] ppi_a, ppi_b, ppi_c;                           // 8255 output latches
logic [7:0] outlatch = 8'd0, last_analog = 8'd0, collision = 8'd0;
logic       irq = 1'b0;
logic       gear = 1'b0, gear_d = 1'b0;                         // Gear Shift: PORT_TOGGLE, each press flips it

wire [7:0] opa = ppi_a[0], opb = ppi_b[0], opc = ppi_c[0];
wire [7:0] ipa = ppi_a[1], ipb = ppi_b[1], ipc = ppi_c[1];
wire [3:0] fbpla = ppi_c[3][3:0];
wire [2:0] fbcol = ppi_c[3][6:4];
logic [3:0] col_or;                                             // collision bits from the picture

always_ff @(posedge clk) begin
    wr_d <= cpu_wr;
    rd_d <= cpu_rd;
    if (reset) begin
        ppi_a <= '0; ppi_b <= '0; ppi_c <= '0;
        outlatch <= 8'd0;
        last_analog <= 8'd0;
        collision <= 8'd0;
        irq <= 1'b0;
    end else begin
        if (wr_go && sel_ppi) begin
            case (ca[1:0])
                2'd0: ppi_a[ca[9:8]] <= cdo;
                2'd1: ppi_b[ca[9:8]] <= cdo;
                2'd2: ppi_c[ca[9:8]] <= cdo;
                default: if (cdo[7]) begin                      // mode set: outputs cleared
                             ppi_a[ca[9:8]] <= 8'd0; ppi_b[ca[9:8]] <= 8'd0; ppi_c[ca[9:8]] <= 8'd0;
                         end else
                             ppi_c[ca[9:8]][cdo[3:1]] <= cdo[0];
            endcase
        end
        if (wr_go && sel_lat) outlatch[ca[2:0]] <= cdo[0];
        if (wr_go && sel_anr) last_analog <= dial[7:0];
        if (wr_go && sel_clr) collision <= 8'd0;
        else                  collision <= collision | {4'd0, col_or};
        if (pix_ce && h == 9'd319 && v == 9'd223) irq <= 1'b1;
        if (intak) irq <= 1'b0;
        gear_d <= in0[2];
        if (in0[2] && !gear_d) gear <= ~gear;
    end
end

// turbo_enc (turboa-e): XOR picked by A15-A10 and the data's own bits 6-2 (mirrored when bit 7 is set)
function automatic [7:0] turbo_xor(input [2:0] t, input [4:0] j);
    case (t)
        3'd0: case (j[2:0])
                  3'd0, 3'd4: turbo_xor = j[4:3] == 2'd0 ? 8'h00 : j[4:3] == 2'd1 ? 8'hA0 : j[4:3] == 2'd2 ? 8'h60 : 8'hC0;
                  3'd1, 3'd5: turbo_xor = j[4:3] == 2'd0 ? 8'h44 : j[4:3] == 2'd1 ? 8'hE4 : j[4:3] == 2'd2 ? 8'h24 : 8'h84;
                  3'd2, 3'd6: turbo_xor = j[4:3] == 2'd0 ? 8'h0C : j[4:3] == 2'd1 ? 8'hAC : j[4:3] == 2'd2 ? 8'h6C : 8'hCC;
                  default:    turbo_xor = j[4:3] == 2'd0 ? 8'h48 : j[4:3] == 2'd1 ? 8'hE8 : j[4:3] == 2'd2 ? 8'h28 : 8'h88;
              endcase
        3'd1: case (j)
                  5'd0:  turbo_xor = 8'h00; 5'd1:  turbo_xor = 8'h44; 5'd2:  turbo_xor = 8'h18; 5'd3:  turbo_xor = 8'h5C;
                  5'd4:  turbo_xor = 8'h14; 5'd5:  turbo_xor = 8'h50; 5'd6:  turbo_xor = 8'h0C; 5'd7:  turbo_xor = 8'h48;
                  5'd8:  turbo_xor = 8'h28; 5'd9:  turbo_xor = 8'h6C; 5'd10: turbo_xor = 8'h30; 5'd11: turbo_xor = 8'h74;
                  5'd12: turbo_xor = 8'h3C; 5'd13: turbo_xor = 8'h78; 5'd14: turbo_xor = 8'h24; 5'd15: turbo_xor = 8'h60;
                  5'd16: turbo_xor = 8'h60; 5'd17: turbo_xor = 8'h24; 5'd18: turbo_xor = 8'h78; 5'd19: turbo_xor = 8'h3C;
                  5'd20: turbo_xor = 8'h74; 5'd21: turbo_xor = 8'h30; 5'd22: turbo_xor = 8'h6C; 5'd23: turbo_xor = 8'h28;
                  5'd24: turbo_xor = 8'h48; 5'd25: turbo_xor = 8'h0C; 5'd26: turbo_xor = 8'h50; 5'd27: turbo_xor = 8'h14;
                  5'd28: turbo_xor = 8'h5C; 5'd29: turbo_xor = 8'h18; 5'd30: turbo_xor = 8'h44; default: turbo_xor = 8'h00;
              endcase
        3'd2: case ({j[3], j[2:1]})
                  3'd0, 3'd5: turbo_xor = 8'h00;  3'd1, 3'd4: turbo_xor = 8'h28;
                  3'd2, 3'd7: turbo_xor = 8'h90;  default:    turbo_xor = 8'hB8;
              endcase
        default: case (j)
                  5'd0:  turbo_xor = 8'h00; 5'd1:  turbo_xor = 8'h14; 5'd2:  turbo_xor = 8'h88; 5'd3:  turbo_xor = 8'h9C;
                  5'd4:  turbo_xor = 8'h30; 5'd5:  turbo_xor = 8'h24; 5'd6:  turbo_xor = 8'hB8; 5'd7:  turbo_xor = 8'hAC;
                  5'd8:  turbo_xor = 8'h24; 5'd9:  turbo_xor = 8'h30; 5'd10: turbo_xor = 8'hAC; 5'd11: turbo_xor = 8'hB8;
                  5'd12: turbo_xor = 8'h14; 5'd13: turbo_xor = 8'h00; 5'd14: turbo_xor = 8'h9C; 5'd15: turbo_xor = 8'h88;
                  5'd16: turbo_xor = 8'h48; 5'd17: turbo_xor = 8'h5C; 5'd18: turbo_xor = 8'hC0; 5'd19: turbo_xor = 8'hD4;
                  5'd20: turbo_xor = 8'h78; 5'd21: turbo_xor = 8'h6C; 5'd22: turbo_xor = 8'hF0; 5'd23: turbo_xor = 8'hE4;
                  5'd24: turbo_xor = 8'h6C; 5'd25: turbo_xor = 8'h78; 5'd26: turbo_xor = 8'hE4; 5'd27: turbo_xor = 8'hF0;
                  5'd28: turbo_xor = 8'h5C; 5'd29: turbo_xor = 8'h48; 5'd30: turbo_xor = 8'hD4; default: turbo_xor = 8'hC0;
              endcase
    endcase
endfunction

// findtable by 1K page: 0 1 0 1 | 2 1 2 1 | 3 1 3 1 | 3 1 3 1 | 0 1 0 1 | 2 1 2 1
wire [2:0] enc_t = ca[10] ? 3'd1 : (ca[13:12] == 2'd1 || ca[14:12] == 3'd5) ? 3'd2 : (ca[13] && !ca[14]) ? 3'd3 : 3'd0;
wire [7:0] rom_q = rom_d[1];
wire [4:0] enc_j = rom_q[6:2] ^ {5{rom_q[7]}};
wire [7:0] rom_dec = core_byte[1] ? rom_q ^ turbo_xor(enc_t, enc_j) : rom_q;

logic [7:0] ppi_q;
always_comb begin
    case (ca[1:0])
        2'd0: ppi_q = (ca[9:8] == 2'd3) ? dial[7:0] - last_analog : ppi_a[ca[9:8]];
        2'd1: ppi_q = (ca[9:8] == 2'd3) ? dsw2 : ppi_b[ca[9:8]];
        2'd2: ppi_q = ppi_c[ca[9:8]];
        default: ppi_q = 8'hFF;
    endcase
end

logic [7:0] cpu_di;
always_comb begin
    if (intak)          cpu_di = 8'hFF;
    else if (sel_rom)   cpu_di = rom_dec;
    else if (sel_spr)   cpu_di = pr_o[3].a_q;
    else if (sel_pos)   cpu_di = pr_o[2].a_q;
    else if (sel_vram)  cpu_di = pr_o[1].a_q;
    else if (sel_wram)  cpu_di = pr_o[0].a_q;
    else if (sel_ppi)   cpu_di = ppi_q;
    else if (sel_kbd)   cpu_di = i8279_0_o.dout;
    else if (sel_in0)   cpu_di = {in0[7:3], gear, pedal_g};
    else if (sel_col)   cpu_di = {dsw3[7:4], collision[3:0]};
    else                cpu_di = 8'hFF;
end

always_comb begin
    z80sed_0_i         = '0;
    z80sed_0_i.reset_n = ~reset;
    z80sed_0_i.ce      = cpu_ce;
    z80sed_0_i.wait_n  = 1'b1;
    z80sed_0_i.int_n   = ~irq;
    z80sed_0_i.nmi_n   = 1'b1;
    z80sed_0_i.di      = cpu_di;
end

// score LEDs: i8279 at crystal / 16, DIP switch 1 on the return lines
logic [3:0] led_a;
always_comb begin
    i8279_0_i        = '0;
    i8279_0_i.reset  = reset;
    i8279_0_i.ce     = kdiv == 5'd31;
    i8279_0_i.cs     = sel_kbd;
    i8279_0_i.a0     = ca[0];
    i8279_0_i.rd     = rd_go;
    i8279_0_i.wr     = wr_go;
    i8279_0_i.din    = cdo;
    i8279_0_i.rl     = dsw1;
    i8279_0_i.disp_a = led_a;
end

/////////////////////////////  picture: per-pixel stages  /////////////////////////////

wire        line_on = v < 9'd224;
wire  [7:0] y8 = v[7:0];
wire  [7:0] va = (y8 + opa) ^ {8{~opc[7]}};                     // road Y sum, inverted unless OPC7

// stage A (pixel xx = h): five road ROM reads (address at div 0-4, data in the next clk), character pixel
wire  [7:0] xx      = h[7:0];
wire        carry_a = ({1'b0, xx} + {1'b0, opb}) >= 9'd256;
wire  [7:0] sel     = carry_a ? ipb : ipa;
logic [15:0] road_a;
always_comb begin
    case (div)
        3'd0:    road_a = 16'h6000 | {4'h0, sel[3:0], va};
        3'd1:    road_a = 16'h7000 | {4'h0, sel[3:0], va};
        3'd2:    road_a = 16'h8000 | {4'h0, sel[7:4], va};
        3'd3:    road_a = 16'h9000 | {4'h0, sel[7:4], va};
        default: road_a = 16'hA000 | {5'h0, opc[5:0], xx[7:3]};
    endcase
end
logic [7:0] rr0, rr1, rr2, rr3, rr4;
always_ff @(posedge clk) begin
    case (div)
        3'd1: rr0 <= rom_d2[1];
        3'd2: rr1 <= rom_d2[1];
        3'd3: rr2 <= rom_d2[1];
        3'd4: rr3 <= rom_d2[1];
        3'd5: rr4 <= rom_d2[1];
        default: ;
    endcase
end

// character layer, 8 pixels late (the sync PROM's shift-register load): tile for column group g fetched during
// group g - 1 ... pixel xx shows column xx - 8
logic [7:0] fg_code_n, fg_p0_n, fg_p1_n, fg_code, fg_p0, fg_p1;
logic [9:0] vram_a;
logic [15:0] fgt_a;
always_ff @(posedge clk) begin
    if (h[2:0] == 3'd0) begin
        case (div)
            3'd0: vram_a <= {y8[7:3], xx[7:3]};
            3'd3: begin fg_code_n <= pr_o[1].b_q; fgt_a <= {4'hC, 1'b0, pr_o[1].b_q, y8[2:0]}; end
            3'd5: begin fg_p0_n <= rom_d[0];      fgt_a <= {4'hC, 1'b1, fg_code_n, y8[2:0]}; end
            3'd7: fg_p1_n <= rom_d[0];
            default: ;
        endcase
    end
    if (pix_ce && h[2:0] == 3'd7) begin                         // next pixel starts a group: last group's tile goes live
        fg_code <= fg_code_n;
        fg_p0   <= fg_p0_n;
        fg_p1   <= fg_p1_n;
    end
end
wire [2:0] fb      = 3'd7 - xx[2:0];
wire [7:0] foreraw_a = (xx < 8'd8) ? 8'd0 : {fg_code[7:2], fg_p1[fb], fg_p0[fb]};

// end of stage A
logic [4:0] a_area;
logic [3:0] a_coch;
logic [7:0] a_fore, a_xx;
logic       a_on;
always_ff @(posedge clk) if (pix_ce) begin
    a_area <= {rr4[3'd7 - xx[2:0]],
               ({1'b0, rr3} + {1'b0, xx}) >= 9'd256, ({1'b0, rr2} + {1'b0, xx}) >= 9'd256,
               ({1'b0, rr1} + {1'b0, xx}) >= 9'd256, ({1'b0, rr0} + {1'b0, xx}) >= 9'd256};
    a_coch <= carry_a ? ipc[7:4] : ipc[3:0];
    a_fore <= foreraw_a;
    a_xx   <= xx;
    a_on   <= line_on && h < 9'd256;
end

// stage B (pixel xx = h - 1): PROM reads at div 0, sprite position RAM at div 0 / 1
logic [8:0] pos_a;
always_comb pos_a = (div == 3'd0) ? {1'b0, a_xx} : {1'b1, a_xx};
logic [7:0] he_lo;
always_ff @(posedge clk) if (div == 3'd1) he_lo <= pr_o[2].b_q;
logic [7:0] b_babit, b_fore, b_forebits, b_he_lo, b_he_hi;
logic [14:0] b_bacol;
logic       b_on, road_line;
always_ff @(posedge clk) if (pix_ce) begin
    b_babit    <= rom_d[6];                                     // PR-1115
    b_bacol    <= {rom_d[8][6:0], rom_d[5]};                    // PR-1117 : PR-1114
    b_forebits <= rom_d[9];                                     // PR-1118
    b_fore     <= a_fore;
    b_he_lo    <= he_lo;
    b_he_hi    <= pr_o[2].b_q;
    b_on       <= a_on;
end
wire [4:0] pr1114_a = {fbcol[0], a_coch};

/////////////////////////////  sprites  /////////////////////////////

// 8.24 VCO step per sub-pixel by xscale (VR1 310 ohm, VR2 910 ohm, 100 pF): the driver's curve, tabulated
function automatic [23:0] xstep(input [7:0] d);
    case (d)
        8'd0: xstep = 24'd2179156;
        8'd1: xstep = 24'd2204615;
        8'd2: xstep = 24'd2230269;
        8'd3: xstep = 24'd2256120;
        8'd4: xstep = 24'd2282168;
        8'd5: xstep = 24'd2308411;
        8'd6: xstep = 24'd2334850;
        8'd7: xstep = 24'd2361485;
        8'd8: xstep = 24'd2388315;
        8'd9: xstep = 24'd2415341;
        8'd10: xstep = 24'd2442561;
        8'd11: xstep = 24'd2469977;
        8'd12: xstep = 24'd2497587;
        8'd13: xstep = 24'd2525391;
        8'd14: xstep = 24'd2553389;
        8'd15: xstep = 24'd2581581;
        8'd16: xstep = 24'd2609965;
        8'd17: xstep = 24'd2638542;
        8'd18: xstep = 24'd2667310;
        8'd19: xstep = 24'd2696270;
        8'd20: xstep = 24'd2725421;
        8'd21: xstep = 24'd2754762;
        8'd22: xstep = 24'd2784293;
        8'd23: xstep = 24'd2814013;
        8'd24: xstep = 24'd2843921;
        8'd25: xstep = 24'd2874017;
        8'd26: xstep = 24'd2904300;
        8'd27: xstep = 24'd2934768;
        8'd28: xstep = 24'd2965422;
        8'd29: xstep = 24'd2996260;
        8'd30: xstep = 24'd3027281;
        8'd31: xstep = 24'd3058486;
        8'd32: xstep = 24'd3089871;
        8'd33: xstep = 24'd3121437;
        8'd34: xstep = 24'd3153183;
        8'd35: xstep = 24'd3185107;
        8'd36: xstep = 24'd3217208;
        8'd37: xstep = 24'd3249486;
        8'd38: xstep = 24'd3281939;
        8'd39: xstep = 24'd3314565;
        8'd40: xstep = 24'd3347364;
        8'd41: xstep = 24'd3380335;
        8'd42: xstep = 24'd3413475;
        8'd43: xstep = 24'd3446784;
        8'd44: xstep = 24'd3480261;
        8'd45: xstep = 24'd3513903;
        8'd46: xstep = 24'd3547709;
        8'd47: xstep = 24'd3581679;
        8'd48: xstep = 24'd3615809;
        8'd49: xstep = 24'd3650100;
        8'd50: xstep = 24'd3684548;
        8'd51: xstep = 24'd3719153;
        8'd52: xstep = 24'd3753913;
        8'd53: xstep = 24'd3788826;
        8'd54: xstep = 24'd3823890;
        8'd55: xstep = 24'd3859104;
        8'd56: xstep = 24'd3894466;
        8'd57: xstep = 24'd3929973;
        8'd58: xstep = 24'd3965624;
        8'd59: xstep = 24'd4001418;
        8'd60: xstep = 24'd4037351;
        8'd61: xstep = 24'd4073422;
        8'd62: xstep = 24'd4109630;
        8'd63: xstep = 24'd4145971;
        8'd64: xstep = 24'd4182444;
        8'd65: xstep = 24'd4219046;
        8'd66: xstep = 24'd4255776;
        8'd67: xstep = 24'd4292631;
        8'd68: xstep = 24'd4329609;
        8'd69: xstep = 24'd4366707;
        8'd70: xstep = 24'd4403924;
        8'd71: xstep = 24'd4441256;
        8'd72: xstep = 24'd4478702;
        8'd73: xstep = 24'd4516259;
        8'd74: xstep = 24'd4553924;
        8'd75: xstep = 24'd4591696;
        8'd76: xstep = 24'd4629570;
        8'd77: xstep = 24'd4667546;
        8'd78: xstep = 24'd4705619;
        8'd79: xstep = 24'd4743788;
        8'd80: xstep = 24'd4782050;
        8'd81: xstep = 24'd4820402;
        8'd82: xstep = 24'd4858841;
        8'd83: xstep = 24'd4897365;
        8'd84: xstep = 24'd4935970;
        8'd85: xstep = 24'd4974655;
        8'd86: xstep = 24'd5013415;
        8'd87: xstep = 24'd5052248;
        8'd88: xstep = 24'd5091150;
        8'd89: xstep = 24'd5130120;
        8'd90: xstep = 24'd5169154;
        8'd91: xstep = 24'd5208249;
        8'd92: xstep = 24'd5247401;
        8'd93: xstep = 24'd5286608;
        8'd94: xstep = 24'd5325867;
        8'd95: xstep = 24'd5365174;
        8'd96: xstep = 24'd5404526;
        8'd97: xstep = 24'd5443920;
        8'd98: xstep = 24'd5483352;
        8'd99: xstep = 24'd5522819;
        8'd100: xstep = 24'd5562319;
        8'd101: xstep = 24'd5601847;
        8'd102: xstep = 24'd5641400;
        8'd103: xstep = 24'd5680975;
        8'd104: xstep = 24'd5720568;
        8'd105: xstep = 24'd5760176;
        8'd106: xstep = 24'd5799795;
        8'd107: xstep = 24'd5839421;
        8'd108: xstep = 24'd5879053;
        8'd109: xstep = 24'd5918684;
        8'd110: xstep = 24'd5958313;
        8'd111: xstep = 24'd5997935;
        8'd112: xstep = 24'd6037547;
        8'd113: xstep = 24'd6077145;
        8'd114: xstep = 24'd6116725;
        8'd115: xstep = 24'd6156284;
        8'd116: xstep = 24'd6195818;
        8'd117: xstep = 24'd6235323;
        8'd118: xstep = 24'd6274796;
        8'd119: xstep = 24'd6314232;
        8'd120: xstep = 24'd6353628;
        8'd121: xstep = 24'd6392980;
        8'd122: xstep = 24'd6432284;
        8'd123: xstep = 24'd6471536;
        8'd124: xstep = 24'd6510732;
        8'd125: xstep = 24'd6549869;
        8'd126: xstep = 24'd6588943;
        8'd127: xstep = 24'd6627949;
        8'd128: xstep = 24'd6666884;
        8'd129: xstep = 24'd6705743;
        8'd130: xstep = 24'd6744523;
        8'd131: xstep = 24'd6783220;
        8'd132: xstep = 24'd6821830;
        8'd133: xstep = 24'd6860348;
        8'd134: xstep = 24'd6898771;
        8'd135: xstep = 24'd6937095;
        8'd136: xstep = 24'd6975316;
        8'd137: xstep = 24'd7013429;
        8'd138: xstep = 24'd7051430;
        8'd139: xstep = 24'd7089316;
        8'd140: xstep = 24'd7127083;
        8'd141: xstep = 24'd7164725;
        8'd142: xstep = 24'd7202241;
        8'd143: xstep = 24'd7239624;
        8'd144: xstep = 24'd7276871;
        8'd145: xstep = 24'd7313979;
        8'd146: xstep = 24'd7350942;
        8'd147: xstep = 24'd7387757;
        8'd148: xstep = 24'd7424420;
        8'd149: xstep = 24'd7460927;
        8'd150: xstep = 24'd7497273;
        8'd151: xstep = 24'd7533455;
        8'd152: xstep = 24'd7569469;
        8'd153: xstep = 24'd7605309;
        8'd154: xstep = 24'd7640973;
        8'd155: xstep = 24'd7676456;
        8'd156: xstep = 24'd7711754;
        8'd157: xstep = 24'd7746864;
        8'd158: xstep = 24'd7781780;
        8'd159: xstep = 24'd7816499;
        8'd160: xstep = 24'd7851018;
        8'd161: xstep = 24'd7885331;
        8'd162: xstep = 24'd7919435;
        8'd163: xstep = 24'd7953326;
        8'd164: xstep = 24'd7987000;
        8'd165: xstep = 24'd8020453;
        8'd166: xstep = 24'd8053681;
        8'd167: xstep = 24'd8086679;
        8'd168: xstep = 24'd8119445;
        8'd169: xstep = 24'd8151975;
        8'd170: xstep = 24'd8184263;
        8'd171: xstep = 24'd8216307;
        8'd172: xstep = 24'd8248102;
        8'd173: xstep = 24'd8279645;
        8'd174: xstep = 24'd8310932;
        8'd175: xstep = 24'd8341958;
        8'd176: xstep = 24'd8372721;
        8'd177: xstep = 24'd8403217;
        8'd178: xstep = 24'd8433441;
        8'd179: xstep = 24'd8463390;
        8'd180: xstep = 24'd8493061;
        8'd181: xstep = 24'd8522449;
        8'd182: xstep = 24'd8551551;
        8'd183: xstep = 24'd8580363;
        8'd184: xstep = 24'd8608883;
        8'd185: xstep = 24'd8637105;
        8'd186: xstep = 24'd8665027;
        8'd187: xstep = 24'd8692645;
        8'd188: xstep = 24'd8719956;
        8'd189: xstep = 24'd8746956;
        8'd190: xstep = 24'd8773642;
        8'd191: xstep = 24'd8800011;
        8'd192: xstep = 24'd8826058;
        8'd193: xstep = 24'd8851782;
        8'd194: xstep = 24'd8877177;
        8'd195: xstep = 24'd8902242;
        8'd196: xstep = 24'd8926973;
        8'd197: xstep = 24'd8951367;
        8'd198: xstep = 24'd8975421;
        8'd199: xstep = 24'd8999131;
        8'd200: xstep = 24'd9022495;
        8'd201: xstep = 24'd9045509;
        8'd202: xstep = 24'd9068171;
        8'd203: xstep = 24'd9090478;
        8'd204: xstep = 24'd9112426;
        8'd205: xstep = 24'd9134014;
        8'd206: xstep = 24'd9155237;
        8'd207: xstep = 24'd9176093;
        8'd208: xstep = 24'd9196581;
        8'd209: xstep = 24'd9216696;
        8'd210: xstep = 24'd9236436;
        8'd211: xstep = 24'd9255799;
        8'd212: xstep = 24'd9274782;
        8'd213: xstep = 24'd9293382;
        8'd214: xstep = 24'd9311598;
        8'd215: xstep = 24'd9329426;
        8'd216: xstep = 24'd9346865;
        8'd217: xstep = 24'd9363912;
        8'd218: xstep = 24'd9380564;
        8'd219: xstep = 24'd9396820;
        8'd220: xstep = 24'd9412678;
        8'd221: xstep = 24'd9428135;
        8'd222: xstep = 24'd9443189;
        8'd223: xstep = 24'd9457839;
        8'd224: xstep = 24'd9472081;
        8'd225: xstep = 24'd9485915;
        8'd226: xstep = 24'd9493436;
        8'd227: xstep = 24'd9493436;
        8'd228: xstep = 24'd9493436;
        8'd229: xstep = 24'd9493436;
        8'd230: xstep = 24'd9493436;
        8'd231: xstep = 24'd9493436;
        8'd232: xstep = 24'd9493436;
        8'd233: xstep = 24'd9493436;
        8'd234: xstep = 24'd9493436;
        8'd235: xstep = 24'd9493436;
        8'd236: xstep = 24'd9493436;
        8'd237: xstep = 24'd9493436;
        8'd238: xstep = 24'd9493436;
        8'd239: xstep = 24'd9493436;
        8'd240: xstep = 24'd9493436;
        8'd241: xstep = 24'd9493436;
        8'd242: xstep = 24'd9493436;
        8'd243: xstep = 24'd9493436;
        8'd244: xstep = 24'd9493436;
        8'd245: xstep = 24'd9493436;
        8'd246: xstep = 24'd9493436;
        8'd247: xstep = 24'd9493436;
        8'd248: xstep = 24'd9493436;
        8'd249: xstep = 24'd9493436;
        8'd250: xstep = 24'd9493436;
        8'd251: xstep = 24'd9493436;
        8'd252: xstep = 24'd9493436;
        8'd253: xstep = 24'd9493436;
        8'd254: xstep = 24'd9493436;
        8'd255: xstep = 24'd9493436;
        default: xstep = 24'd0;
    endcase
endfunction

// line parameters (bank = line & 1), written by the HBLANK evaluation
logic [15:0] lp_off  [2][8];
logic [23:0] lp_step [2][8];
logic [13:0] lp_b0   [2][8];
logic [15:0] lp_ve   [2];

// evaluation + cache fill, during HBLANK of line v for line ye = v + 2
typedef enum logic [2:0] {E_IDLE, E_RD, E_TEST, E_P19, E_WB0, E_WB1, E_NEXT} ev_t;
ev_t         ev = E_IDLE;
logic [8:0]  ye;
logic        eb;                                                // bank of line ye
logic [3:0]  en;                                                // sprite 0-15
logic [3:0]  ek;
logic [7:0]  er [8];
logic [16:0] esum;
logic        eclo;                                              // carry of the first (low) sum
logic [7:0]  sp_ra, sp_wd;
logic        sp_we;
logic [2:0]  fl;                                                // fill level
logic [2:0]  fj;
logic [7:0]  lv_on;                                             // levels with an enabled sprite in line ye
// pause: the evaluation writes each sprite's running offset back every line and the CPU reloads the start offsets in
// VBLANK; with the CPU stopped, the first evaluated line of each frame restores the last start offsets seen unpaused
logic [15:0] sp_start [16];
logic        e_rst;

// per-level line caches: 2 banks x 128 bytes, filled from DDR3, read by the level's display logic. Level l = RAM pool
// block 5 + l: port A = the fill's write, port B = the level's read (s_cur = the byte at c_ra one clock later)
logic [7:0] c_wa;
logic [7:0] c_wd;
logic [2:0] c_wl;
logic       c_we;
logic [7:0] c_ra [8];
logic [7:0] s_cur [8];
always_comb for (int l = 0; l < 8; l++) s_cur[l] = pr_o[5 + l].b_q;

// fill (its own machine, so a late fill never costs the next line its evaluation: a new evaluation aborts it).
// One request outstanding; the next word is requested while the previous one is written (2-word buffer).
logic        fill_go = 1'b0, f_run = 1'b0, f_out = 1'b0, f_drop = 1'b0;
logic [4:0]  f_req, f_done;                                     // words requested / written for this level
logic [10:0] fwa0;                                              // the level's first word
logic        fa_v = 1'b0, fb_v = 1'b0;
logic [63:0] fa_q, fb_q;
logic [10:0] fa_w, fb_w;
logic [10:0] f_rw;                                              // word of the outstanding request
wire  [13:0] fb0   = lp_b0[eb][fl];
wire         fdir  = lp_off[eb][fl][15];
wire  [13:0] fbyte = {fa_w, fj};
wire  [13:0] fidx  = fdir ? fb0 - fbyte : fbyte - fb0;
wire  [10:0] f_nw  = fdir ? fwa0 - {6'd0, f_req} : fwa0 + {6'd0, f_req};
wire         ev_start = ev == E_IDLE && pix_ce && h == 9'd259;

always_ff @(posedge clk) begin
    c_we    <= 1'b0;
    spr_req <= 1'b0;
    if (reset || ev_start) begin
        f_run <= 1'b0;
        fa_v  <= 1'b0;
        fb_v  <= 1'b0;
        f_drop <= f_out & ~spr_rdy;                             // a request still in flight: swallow its answer
        f_out <= 1'b0;
        if (reset) f_drop <= 1'b0;
    end else begin
        if (spr_rdy && f_drop) f_drop <= 1'b0;
        if (fill_go) begin
            f_run <= 1'b1;
            fl    <= 3'd0;
            f_req <= 5'd0;
            f_done <= 5'd0;
            fwa0  <= lp_b0[eb][0][13:3];
        end else if (f_run) begin
            if (!lv_on[fl] || f_done == 5'd17) begin            // next level
                if (!f_out && !fa_v && !fb_v) begin
                    if (fl == 3'd7) f_run <= 1'b0;
                    fl     <= fl + 3'd1;
                    f_req  <= 5'd0;
                    f_done <= 5'd0;
                    fwa0   <= lp_b0[eb][fl + 3'd1][13:3];
                end
            end else begin
                if (!f_out && !f_drop && !fb_v && f_req != 5'd17) begin
                    spr_addr <= 25'h40000 + {8'd0, fl, f_nw, 3'd0};
                    spr_req  <= 1'b1;
                    f_rw     <= f_nw;
                    f_out    <= 1'b1;
                    f_req    <= f_req + 5'd1;
                end
                if (spr_rdy && f_out) f_out <= 1'b0;
            end
        end
        // writer
        if (fa_v) begin
            fj <= fj + 3'd1;
            if (fidx < 14'd128) begin
                c_wl <= fl;
                c_wa <= {eb, fidx[6:0]};
                c_wd <= fa_q[{fj, 3'b000} +: 8];
                c_we <= 1'b1;
            end
        end
        begin : f_buf
            logic a_free;
            a_free = !fa_v || fj == 3'd7;
            if (fa_v && fj == 3'd7) f_done <= f_done + 5'd1;
            if (spr_rdy && f_out && !f_drop && f_run) begin
                if (a_free && !fb_v) begin fa_q <= spr_q; fa_w <= f_rw; fa_v <= 1'b1; fj <= 3'd0; end
                else begin
                    fb_q <= spr_q; fb_w <= f_rw; fb_v <= 1'b1;
                    if (a_free) begin fa_q <= fb_q; fa_w <= fb_w; fa_v <= 1'b1; fj <= 3'd0; end
                end
            end else if (a_free) begin
                if (fb_v) begin fa_q <= fb_q; fa_w <= fb_w; fa_v <= 1'b1; fb_v <= 1'b0; fj <= 3'd0; end
                else fa_v <= 1'b0;
            end
        end
    end
end

always_ff @(posedge clk) begin
    sp_we   <= 1'b0;
    fill_go <= 1'b0;
    if (reset) begin
        ev <= E_IDLE;
    end else case (ev)
        E_IDLE:
            if (pix_ce && h == 9'd259) begin                   // after the last pixel left the pipeline
                ye <= (v >= 9'd262) ? v - 9'd262 : v + 9'd2;
                eb <= v[0];
                en <= 4'd0;
                ek <= 4'd0;
                lv_on <= 8'd0;
                lp_ve[v[0]] <= 16'd0;
                ev <= ((v >= 9'd262) ? v - 9'd262 : v + 9'd2) < 9'd224 ? E_RD : E_IDLE;
            end
        E_RD: begin                                             // 8 bytes, data 2 clk after the address
            ek <= ek + 4'd1;
            sp_ra <= {1'b0, en, ek[2:0]};
            if (ek >= 4'd2) er[3'(ek - 4'd2)] <= pr_o[3].b_q;
            if (ek == 4'd9) ev <= E_TEST;
        end
        E_TEST: begin : e_test
            logic [9:0] s0;
            s0   = {1'b0, ye} + {2'b00, ~er[0]};
            esum <= {7'd0, s0} + {ye, 8'd0} + {1'b0, ~er[1], 8'd0};
            eclo <= s0[8];
            ev   <= E_P19;
            ek   <= 4'd0;
            e_rst <= ye == 9'd0 && pause;
            if (ye == 9'd0) begin
                if (pause) begin er[6] <= sp_start[en][7:0]; er[7] <= sp_start[en][15:8]; end
                else sp_start[en] <= {er[7], er[6]};
            end
        end
        E_P19: begin : e_p19                                    // PR-1119: address = sum low byte, /RO11-12 = yscale bit 3
            logic [15:0] eoff;
            ek <= ek + 4'd1;
            if (ek == 4'd2) begin
                if (eclo && !esum[16]) begin                 // the low carry and not the high one: on this line
                    eoff = {er[7], er[6]};
                    if (!rom_d[10][er[3][2:0]]) eoff = eoff + {er[5], er[4]};
                    lp_ve[eb][en] <= 1'b1;
                    lp_off[eb][en[2:0]]  <= eoff;
                    lp_b0[eb][en[2:0]]   <= eoff[14:1];
                    lp_step[eb][en[2:0]] <= xstep(~er[2]);
                    lv_on[en[2:0]] <= 1'b1;
                    er[6] <= eoff[7:0];
                    er[7] <= eoff[15:8];
                    ev <= (e_rst || eoff != {er[7], er[6]}) ? E_WB0 : E_NEXT;
                end else
                    ev <= e_rst ? E_WB0 : E_NEXT;               // paused: put the restored start offset back
            end
        end
        E_WB0: begin sp_ra <= {1'b0, en, 3'd6}; sp_wd <= er[6]; sp_we <= 1'b1; ev <= E_WB1; end
        E_WB1: begin sp_ra <= {1'b0, en, 3'd7}; sp_wd <= er[7]; sp_we <= 1'b1; ev <= E_NEXT; end
        E_NEXT: begin
            ek <= 4'd0;
            en <= en + 4'd1;
            if (en == 4'd15) begin fill_go <= 1'b1; ev <= E_IDLE; end
            else ev <= E_RD;
        end
        default: ev <= E_IDLE;
    endcase
end

// display side, line v (bank v & 1): levels load at the end of the previous line
wire        lb = v[0];
logic [15:0] s_off  [8];
logic [23:0] s_frac [8];
logic [3:0]  s_lat  [8];
logic [7:0]  lst = 8'd0;
logic [15:0] ve = 16'd0;
wire         sub_tick = (div == 3'd3) || (div == 3'd7);
wire         slot_c   = h >= 9'd2 && h < 9'd258 && line_on;     // stage C = pixel h - 2

// cache read: the byte at each level's offset, one clk late
always_comb begin
    for (int l = 0; l < 8; l++) begin : c_rd
        logic [13:0] ob, ix;
        ob = s_off[l][14:1];
        ix = s_off[l][15] ? lp_b0[lb][l] - ob : ob - lp_b0[lb][l];
        c_ra[l] = {lb, ix[6:0]};
    end
end

logic [31:0] sprbits;
logic [7:0]  t_babit, t_fore, t_forebits;                       // the stage-C pixel's data, taken with its sub-pixel
logic [14:0] t_bacol;
logic        t_on;
wire  [15:0] he_v = {b_he_hi, b_he_lo} & ve;
always_ff @(posedge clk) begin
    if (pix_ce && h == 9'd319) begin                            // load the next line's levels
        for (int l = 0; l < 8; l++) begin
            if (lp_ve[~v[0]][l] || lp_ve[~v[0]][l + 8]) begin
                s_off[l]  <= lp_off[~v[0]][l];
                s_frac[l] <= 24'd0;
                s_lat[l]  <= 4'd0;
            end
        end
        lst       <= 8'd0;
        ve        <= lp_ve[~v[0]];
        road_line <= 1'b0;
    end else begin
        if (pix_ce && b_on && rom_d[6][5]) road_line <= 1'b1;   // PR-1115 SLIPAR / ACCIAR: left the road
        if (sub_tick && slot_c) begin : s_step
            logic [7:0] lsn, live;
            // first sub-pixel of the pixel: its horizontal enables join LST first
            lsn  = (div == 3'd3) ? (lst | he_v[15:8] | he_v[7:0]) : lst;
            live = lsn & (road_line ? 8'hFF : 8'h07);
            for (int l = 0; l < 8; l++) begin : s_lvl
                logic [24:0] f;
                logic [3:0]  nib;
                sprbits[l]      <= live[l] & s_lat[l][0];
                sprbits[8 + l]  <= live[l] & s_lat[l][1];
                sprbits[16 + l] <= live[l] & s_lat[l][2];
                sprbits[24 + l] <= live[l] & s_lat[l][3];
                f   = {1'b0, s_frac[l]} + {1'b0, lp_step[lb][l]};
                nib = s_off[l][0] ? s_cur[l][3:0] : s_cur[l][7:4];
                if (live[l]) begin
                    s_frac[l] <= f[23:0];
                    if (f[24]) begin
                        s_lat[l] <= nib;
                        if (nib[3:2] == 2'b01) lsn[l] = 1'b0;    // end of the sprite row
                        s_off[l] <= s_off[l][15] ? s_off[l] - 16'd1 : s_off[l] + 16'd1;
                    end
                end
            end
            lst <= lsn;
            t_babit <= c_babit; t_fore <= c_fore; t_forebits <= c_forebits; t_bacol <= c_bacol; t_on <= c_on;
        end
        if (sub_tick && !slot_c) t_on <= 1'b0;
    end
end

/////////////////////////////  picture: priority / colour chain (per sub-pixel)  /////////////////////////////

// stage C data held for the pixel's two sub-pixels
logic [7:0]  c_babit, c_fore, c_forebits;
logic [14:0] c_bacol;
logic        c_on;
always_ff @(posedge clk) if (pix_ce) begin
    c_babit <= b_babit; c_fore <= b_fore; c_forebits <= b_forebits; c_bacol <= b_bacol; c_on <= b_on;
end

// P1: PR-1116 / PR-1122 (address from the sub-pixel's sprite bits) ... 2 clk per stage
logic [31:0] p1_spr, p2_spr;
logic [7:0]  p1_babit, p1_fore, p1_forebits, p2_babit, p2_fore, p2_forebits;
logic [14:0] p1_bacol, p2_bacol;
logic        p1_on, p2_on, p3_on;
logic [3:0]  p3_mx;
logic [8:0]  pr1121_a;
logic [7:0]  pr1122_q;
always_ff @(posedge clk) begin
    if (div[1:0] == 2'd0) begin                                 // one clk after the sprite step
        p1_spr <= sprbits; p1_babit <= t_babit; p1_fore <= t_fore; p1_forebits <= t_forebits; p1_bacol <= t_bacol;
        p1_on  <= t_on;
    end
    if (div[1:0] == 2'd2) begin                                 // PR-1116 / PR-1122 data ready
        p2_spr <= p1_spr; p2_babit <= p1_babit; p2_fore <= p1_fore; p2_forebits <= p1_forebits; p2_bacol <= p1_bacol;
        p2_on  <= p1_on;
        pr1122_q <= rom_d[12];
        col_or <= p1_on ? rom_d[7][3:0] : 4'd0;
    end else
        col_or <= 4'd0;
    if (div[1:0] == 2'd0) begin : p3                            // PR-1123 data ready: mux select, palette address
        logic [15:0] red, grn, blu;
        logic [3:0]  mx;
        mx  = rom_d[13][3:0];
        red = {2'b01, p2_bacol[4:0],   p2_forebits[0], p2_spr[7:0]};
        grn = {2'b01, p2_bacol[9:5],   p2_forebits[1], p2_spr[15:8]};
        blu = {2'b01, p2_bacol[14:10], p2_forebits[2], p2_spr[23:16]};
        pr1121_a <= {fbcol[2:1], ~blu[mx], ~grn[mx], ~red[mx], mx};
        p3_on <= p2_on;
    end
end
wire [9:0] pr1122_a = {fbpla[2:0], p1_spr[31:25]};
wire [9:0] pr1123_a = {fbpla[3], p2_babit[2:0], p2_forebits[3], p2_fore[7], p2_spr[24], pr1122_q[2:0]};
wire [4:0] pr1116_a = {p1_babit[5:4], p1_spr[26:24]};

/////////////////////////////  score overlay  /////////////////////////////

function automatic [6:0] ls48(input [3:0] x);
    case (x)
        4'h0: ls48 = 7'h3F; 4'h1: ls48 = 7'h06; 4'h2: ls48 = 7'h5B; 4'h3: ls48 = 7'h4F;
        4'h4: ls48 = 7'h66; 4'h5: ls48 = 7'h6D; 4'h6: ls48 = 7'h7C; 4'h7: ls48 = 7'h07;
        4'h8: ls48 = 7'h7F; 4'h9: ls48 = 7'h67; 4'hA: ls48 = 7'h58; 4'hB: ls48 = 7'h4C;
        4'hC: ls48 = 7'h62; 4'hD: ls48 = 7'h69; 4'hE: ls48 = 7'h78; default: ls48 = 7'h00;
    endcase
endfunction

// player score = digits 31-27 (display RAM 15 hi, 15 lo, 14 hi, 14 lo, 13 hi), top left, 8 x 11 cells
logic [9:0] ox;                                                 // output sub-pixel column
wire  [8:0] oy = v;
wire        in_dig = ox >= 10'd8 && ox < 10'd88 && oy >= 9'd4 && oy < 9'd15;
wire  [9:0] dxo = ox - 10'd8;
wire  [2:0] dn  = dxo[9:4] < 6'd5 ? dxo[6:4] : 3'd0;           // 16 sub-pixels per digit
wire  [2:0] px  = dxo[3:1];
wire  [3:0] py  = oy[3:0] - 4'd4;
always_comb led_a = 4'd15 - {2'd0, dn[2:1]};
wire  [3:0] nib = dn[0] ? i8279_0_o.disp_q[3:0] : i8279_0_o.disp_q[7:4];
wire  [6:0] sg  = ls48(nib);
wire seg_on = in_dig && (
       (sg[0] && py == 4'd0 && px >= 3'd1 && px <= 3'd3) ||
       (sg[1] && px == 3'd4 && py >= 4'd1 && py <= 4'd3) ||
       (sg[2] && px == 3'd4 && py >= 4'd5 && py <= 4'd7) ||
       (sg[3] && py == 4'd8 && px >= 3'd1 && px <= 3'd3) ||
       (sg[4] && px == 3'd0 && py >= 4'd5 && py <= 4'd7) ||
       (sg[5] && px == 3'd0 && py >= 4'd1 && py <= 4'd3) ||
       (sg[6] && py == 4'd4 && px >= 3'd1 && px <= 3'd3));

/////////////////////////////  colour out  /////////////////////////////

function automatic [7:0] lv3(input [2:0] x);
    case (x)
        3'd0: lv3 = 8'd0;   3'd1: lv3 = 8'd33;  3'd2: lv3 = 8'd71;  3'd3: lv3 = 8'd104;
        3'd4: lv3 = 8'd151; 3'd5: lv3 = 8'd184; 3'd6: lv3 = 8'd222; default: lv3 = 8'd255;
    endcase
endfunction

function automatic [7:0] lv2(input [1:0] x);
    case (x)
        2'd0: lv2 = 8'd0; 2'd1: lv2 = 8'd79; 2'd2: lv2 = 8'd168; default: lv2 = 8'd247;
    endcase
endfunction

// the colour of the sub-pixel issued 2 stages ago comes out of PR-1121 at div 2 / 6; output 1 sub-pixel later
logic [9:0] oq = 10'd0;                                         // sub-pixel counter, 0 = first visible
wire  [9:0] hsub = {h, div[2]};
wire  [9:0] hs_at = 10'd560 + {{6{h_adj[3]}}, h_adj} * 10'd2;
wire  [8:0] vs_at = 9'd232 + {{5{v_adj[3]}}, v_adj};
logic [7:0] pal_q;
logic       pal_on;
always_ff @(posedge clk) begin
    if (div[1:0] == 2'd2) begin
        pal_q  <= rom_d[11];
        pal_on <= p3_on;
    end
    ce_pix <= div[1:0] == 2'd3;
    if (div[1:0] == 2'd3) begin
        // pipeline: pixel h enters A at h, C at h + 2, palette out ~1.25 pixels later -> visible from sub-pixel 6
        ox <= hsub - 10'd6;
        if (seg_on) begin
            video_r <= 8'hFF; video_g <= 8'h30; video_b <= 8'h20;
        end else begin
            video_r <= pal_on ? lv3(pal_q[2:0]) : 8'd0;
            video_g <= pal_on ? lv3(pal_q[5:3]) : 8'd0;
            video_b <= pal_on ? lv2(pal_q[7:6]) : 8'd0;
        end
        video_hblank <= !(hsub >= 10'd6 && hsub < 10'd518);
        video_vblank <= !line_on;
        video_hs     <= hsub >= hs_at && hsub < hs_at + 10'd48;
        video_vs     <= v >= vs_at && v < vs_at + 9'd3;
    end
end

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[1]  = {1'b0, ca[14:0]};
    rom_a2[1] = road_a;
    rom_a[0]  = fgt_a;
    rom_a[5]  = {11'd0, pr1114_a};                              // PR-1114 (32)
    rom_a[6]  = {11'd0, a_area};                                // PR-1115 (32)
    rom_a[7]  = {11'd0, pr1116_a};                              // PR-1116 (32)
    rom_a[8]  = {11'd0, pr1114_a};                              // PR-1117 (32)
    rom_a[9]  = {8'd0, a_fore};                                 // PR-1118 (256)
    rom_a[10] = {7'd0, er[3][3], esum[7:0]};                    // PR-1119 (512)
    rom_a[11] = {7'd0, pr1121_a};                               // PR-1121 (512)
    rom_a[12] = {6'd0, pr1122_a};                               // PR-1122 (1K)
    rom_a[13] = {6'd0, pr1123_a};                               // PR-1123 (1K)
    rom_a[2]  = {11'h080, 1'b0, dsw3[7], ppi_c[2][1:0], ppi_a[2][5]};   // PR-1279 (32) at 0x21000: E = 0, D = SW4
end

wire hs_vram = hs_address[15:11] == 5'b11100;                  // hiscore address in E000-E7FF

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {5'd0, ca[10:0]};
    pr_i[0].a_d    = cdo;
    pr_i[0].a_we   = cpu_wr & sel_wram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && !hs_vram;
    pr_i[1].a_addr = {5'd0, ca[10:0]};
    pr_i[1].a_d    = cdo;
    pr_i[1].a_we   = cpu_wr & sel_vram;
    pr_i[1].b_addr = (hs_access && hs_vram) ? {5'd0, hs_address[10:0]} : {6'd0, vram_a};
    pr_i[1].b_d    = hs_data_in;
    pr_i[1].b_we   = hs_write && hs_vram;
    pr_i[2].a_addr = {6'd0, ca[9:0]};
    pr_i[2].a_d    = cdo;
    pr_i[2].a_we   = cpu_wr & sel_pos;
    pr_i[2].b_addr = {7'd0, pos_a};
    pr_i[3].a_addr = {9'd0, ca[7:4], ca[2:0]};                  // A000-A0FF: (offs & 7) | (offs & 0xF0) >> 1
    pr_i[3].a_d    = cdo;
    pr_i[3].a_we   = cpu_wr & sel_spr;                         // A3 is not decoded
    pr_i[3].b_addr = {8'd0, sp_ra};
    pr_i[3].b_d    = sp_wd;
    pr_i[3].b_we   = sp_we;
    for (int l = 0; l < 8; l++) begin
        pr_i[5 + l].a_addr = {8'd0, c_wa};
        pr_i[5 + l].a_d    = c_wd;
        pr_i[5 + l].a_we   = c_we && c_wl == 3'(l);
        pr_i[5 + l].b_addr = {8'd0, c_ra[l]};
    end
end

// hiscore port: F000-F7FF work RAM (block 0 port B), E000-E7FF video RAM (block 1 port B, switched over from the video
// fetch only while the hiscore module reads / writes, CPU paused)
assign hs_data_out = hs_vram ? pr_o[1].b_q : pr_o[0].b_q;

// sound: 8255 #2 ports, the sound PROM byte (bank 2 port B, one clock), DSW3 bit 7 -> dsnd_0 / 1 / 2 (one board over
// three engines); left = the engines' OUT, right = OUTR (cockpit stereo; upright = mono on both)
logic [7:0] snd_prom = 8'hFF;
always_ff @(posedge clk) snd_prom <= rom_d[2];
assign dsnd_0_i.src = {24'd0, dsw3[7], 7'd0, snd_prom, ppi_c[2], ppi_b[2], ppi_a[2]};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;
wire signed [17:0] mix_l = $signed({{2{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{2{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                         + $signed({{2{dsnd_2_o.out[15]}}, dsnd_2_o.out});
wire signed [17:0] mix_r = $signed({{2{dsnd_0_o.out_r[15]}}, dsnd_0_o.out_r}) + $signed({{2{dsnd_1_o.out_r[15]}}, dsnd_1_o.out_r})
                         + $signed({{2{dsnd_2_o.out_r[15]}}, dsnd_2_o.out_r});
assign audio   = (mix_l > 18'sd32767) ? 16'sd32767 : (mix_l < -18'sd32768) ? -16'sd32768 : mix_l[15:0];
assign audio_r = (mix_r > 18'sd32767) ? 16'sd32767 : (mix_r < -18'sd32768) ? -16'sd32768 : mix_r[15:0];

endmodule
