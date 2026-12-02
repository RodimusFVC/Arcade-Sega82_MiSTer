//============================================================================
//  buckrog_board.sv - Sega Z80-3D system, Buck Rogers: Planet of Zoom / Zoom 909 (CPU board + PROM board)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME turbo.cpp / turbo_v.cpp (Alex Pasadyn, Howie Cohen, Frank Palazzolo, Ernesto Corvi, Aaron Giles, BSD-3-Clause)
//
//  clk = 39.936 MHz (turbo clock set). Main Z80 and sub Z80 = clk / 8 (MASTER_CLOCK / 4), pixel = clk / 8, sprite
//  sub-pixel = clk / 4. Raster 320 x 264, visible 256 x 224 (as Turbo); output at the sub-pixel rate (512 x 224).
//  Main CPU (z80sed_0; buckrog / zoom909 315-5014 = sega_decrypt_0 chip 26 when flags2[0]): ROM 0000-7FFF, fix page
//  C000-C7FF, 8255 #0 C800 (port A = sub CPU command, the game sets mode 2: /OBF -> sub /INT, the sub's IN = /ACK; port B = MOV
//  bgcolor bank; port C = FCHG), 8255 #1 D000 (A / B = sound board, C = OBCH, meters, lamp), i8279 D800 (score LEDs,
//  DSW1 on the return lines), sprite position E000-E3FF, sprite RAM E400-E7FF, inputs E800-E803, scratch F800-FFFF.
//  Sub CPU (z80sed_1): ROM 0000-1FFF, RAM E000-E7FF (mirrored to FFFF), writes to 0000-DFFF set the star bitmap bit
//  (D0) at the address (224 x 256 x 1, bit-packed in pool block 13), any IN = the command byte.
//  Picture, per pixel: character layer (column picked by PR-5194, colour PR-5198 by FCHG), star bit, sprite position
//  enables; per sub-pixel: 8 sprite levels (Turbo's evaluation / DDR3 line caches, PR-5196 Y step), LS148 level mux,
//  priority: char (PR-5198 b7 = 0) > sprite (PR-5199 by OBCH / mux / CD) > char (b6 = 0) > star (0xFF) > bgcolor ROM
//  (y, MOV) -> 10-bit colour through the board's resistor DAC (R / G 1K / 500R / 250R, B 2.2K / 1K / 500R / 250R).
//  ROM banks: 1 port B = main CPU (0x10000), 1 port A = bgcolor (0x18000), 0 port B = fg tiles (0x0C000), 0 port A =
//  sub CPU (0x00000), 2 port B = PR-5198 (0x20500); PROM blocks laid out for Turbo: 5 = PR-5194 (0x20000), 9 / 10 =
//  PR-5196 (0x20100 / 0x20200 halves), 11 / 12 = PR-5199 (0x20700 / 0x20800 parts). Sprite levels in DDR3 from
//  0x40000, packed (gen_mra _BR_LEVELS): level l at br_base(l), br_len(l) bytes, zero past the end (empty sockets),
//  32K window per level.
//  RAM pool: 0 scratch 2K (port B = hiscore), 1 fix page 2K, 2 sprite position 1K, 3 sprite RAM 1K, 4 sub CPU RAM 2K,
//  5-12 sprite level line caches (2 x 128), 13 star bitmap 7K.
//  The score LEDs (i8279) are an overlay as on Turbo. Sound: Sound Board 834-5122 as three dsnd_engine programs
//  (tools/dsnd_buckrog.py, MRA index 5): sources = 8255 #1 ports A / B and the two 14175 latches (HIT DIS, ACC), mono.
//  CRT Flip: not available (sprite levels only run forwards; a flip needs a frame buffer), as Turbo.
//============================================================================

module buckrog_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,        // IN0, IN1, DSW1, DSW2
    input  logic [15:0] dial,            // [15:8] accelerator pedal 0-255 ("Accel by" = Pedal)
    input  logic  [7:0] flags2,          // [0] 315-5014 (buckrog / zoom909)

    output chip_pool_pkg::z80sed_i_t       z80sed_0_i,
    input  chip_pool_pkg::z80sed_o_t       z80sed_0_o,
    output chip_pool_pkg::z80sed_i_t       z80sed_1_i,
    input  chip_pool_pkg::z80sed_o_t       z80sed_1_o,
    output chip_pool_pkg::i8279_i_t        i8279_0_i,
    input  chip_pool_pkg::i8279_o_t        i8279_0_o,
    output chip_pool_pkg::sega_decrypt_i_t sega_decrypt_0_i,
    input  chip_pool_pkg::sega_decrypt_o_t sega_decrypt_0_o,
    output chip_pool_pkg::dsnd_i_t         dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t         dsnd_0_o,
    output chip_pool_pkg::dsnd_i_t         dsnd_1_i,
    input  chip_pool_pkg::dsnd_o_t         dsnd_1_o,
    output chip_pool_pkg::dsnd_i_t         dsnd_2_i,
    input  chip_pool_pkg::dsnd_o_t         dsnd_2_o,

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

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,
    input  logic        hs_access,

    output ram_pool_pkg::pram_i_t [13:0] pr_i,
    input  ram_pool_pkg::pram_o_t [13:0] pr_o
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

wire sel_rom  = ~ca[15];                                        // 0000-7FFF
wire sel_vram = ca[15:11] == 5'b11000;                          // C000-C7FF
wire sel_ppi0 = ca[15:11] == 5'b11001;                          // C800-CFFF
wire sel_ppi1 = ca[15:11] == 5'b11010;                          // D000-D7FF
wire sel_kbd  = ca[15:11] == 5'b11011;                          // D800-DFFF i8279
wire sel_pos  = ca[15:10] == 6'b111000;                         // E000-E3FF
wire sel_spr  = ca[15:10] == 6'b111001;                         // E400-E7FF
wire sel_in   = ca[15:11] == 5'b11101;                          // E800-EFFF
wire sel_wram = ca[15:11] == 5'b11111;                          // F800-FFFF

wire [7:0] in0  = in_ports[7:0];
wire [7:0] in1  = in_ports[15:8];
wire [7:0] dsw1 = in_ports[23:16];
wire [7:0] dsw2 = in_ports[31:24];

wire [7:0] pedal   = dial[15:8];
wire [1:0] pedal_g = {pedal[7], pedal[7] ^ pedal[6]} ^ 2'b11;   // inverted 2-bit Gray code
wire [7:0] in0_v   = dsw2[1] ? in0 : {in0[7:6], pedal_g, in0[3:0]};   // DSW2 b1 = 0: accelerate by pedal

// 8255s: #0 = sub CPU command (group A mode 1 / 2 output side: PC7 = /OBF, PC6 = /ACK, PC3 = INTR; the game writes
// control word C0 = mode 2), MOV, FCHG; #1 = sound, OBCH
logic [1:0][7:0] ppi_a, ppi_b, ppi_c;
logic [1:0]      ppi_m1;                                        // group A in mode 1 or 2 (handshake on port A)
logic            obf_n = 1'b1, inte_a = 1'b0, intr_a = 1'b0;
logic [7:0]      command = 8'd0;
logic            irq = 1'b0;
logic            sub_ack;                                       // sub CPU IN cycle (one clock)
wire  [5:0]      mov  = ppi_b[0][5:0];
wire  [2:0]      fchg = ppi_c[0][2:0];
wire  [2:0]      obch = ppi_c[1][2:0];
wire             sub_int_n = ppi_m1[0] ? obf_n : ppi_c[0][7];

always_ff @(posedge clk) begin
    wr_d <= cpu_wr;
    rd_d <= cpu_rd;
    if (reset) begin
        ppi_a <= '0; ppi_b <= '0; ppi_c <= '0; ppi_m1 <= '0;
        obf_n <= 1'b1; inte_a <= 1'b0; intr_a <= 1'b0;
        command <= 8'd0;
        irq <= 1'b0;
    end else begin
        if (wr_go && (sel_ppi0 || sel_ppi1)) begin : ppi_w
            logic n;
            n = sel_ppi1;
            case (ca[1:0])
                2'd0: begin
                    ppi_a[n] <= cdo;
                    if (!n) begin command <= cdo; obf_n <= 1'b0; intr_a <= 1'b0; end
                end
                2'd1: ppi_b[n] <= cdo;
                2'd2: ppi_c[n] <= cdo;
                default: if (cdo[7]) begin                      // mode set: outputs cleared
                             ppi_a[n] <= 8'd0; ppi_b[n] <= 8'd0; ppi_c[n] <= 8'd0;
                             ppi_m1[n] <= cdo[6:5] != 2'd0;
                             if (!n) begin obf_n <= 1'b1; inte_a <= 1'b0; intr_a <= 1'b0; end
                         end else if (!n && ppi_m1[0] && cdo[3:1] == 3'd6)
                             inte_a <= cdo[0];                  // mode 1 / 2: PC6 set / reset = INTE (output)
                         else
                             ppi_c[n][cdo[3:1]] <= cdo[0];
            endcase
        end
        if (sub_ack && !obf_n) begin obf_n <= 1'b1; intr_a <= inte_a; end
        if (pix_ce && h == 9'd319 && v == 9'd223) irq <= 1'b1;
        if (intak) irq <= 1'b0;
    end
end

logic [7:0] ppi_q;
always_comb begin
    case (ca[1:0])
        2'd0:    ppi_q = ppi_a[sel_ppi1];
        2'd1:    ppi_q = ppi_b[sel_ppi1];
        2'd2:    ppi_q = (!sel_ppi1 && ppi_m1[0]) ? {obf_n, inte_a, 2'b00, intr_a, ppi_c[0][2:0]} : ppi_c[sel_ppi1];   // status: /OBF, INTE, IBF, INTE2, INTR
        default: ppi_q = 8'hFF;
    endcase
end

wire [7:0] port2 = {dsw2[6], dsw2[4], dsw2[3], dsw2[0], dsw1[6], dsw1[4], dsw1[3], dsw1[0]};
wire [7:0] port3 = {dsw2[7], dsw2[5], dsw2[2], dsw2[1], dsw1[7], dsw1[5], dsw1[2], dsw1[1]};
logic [7:0] in_q;
always_comb begin
    case (ca[1:0])
        2'd0:    in_q = in0_v;
        2'd1:    in_q = in1;
        2'd2:    in_q = port2;
        default: in_q = port3;
    endcase
end

// buckrog / zoom909 315-5014: chips repo sega_decrypt (pool slot sega_decrypt_0, id 26), decoded on read; its output
// is one clock behind the ROM data, the CPU samples many clocks later
wire [7:0] rom_q = rom_d[1];
always_comb begin
    sega_decrypt_0_i      = '0;
    sega_decrypt_0_i.chip = flags2[0] ? 5'd26 : 5'd0;
    sega_decrypt_0_i.op   = ~z80sed_0_o.m1_n;
    sega_decrypt_0_i.a    = ca;
    sega_decrypt_0_i.din  = rom_q;
end

logic [7:0] cpu_di;
always_comb begin
    if (intak)          cpu_di = 8'hFF;
    else if (sel_rom)   cpu_di = flags2[0] ? sega_decrypt_0_o.dout : rom_q;
    else if (sel_vram)  cpu_di = pr_o[1].a_q;
    else if (sel_ppi0 || sel_ppi1) cpu_di = ppi_q;
    else if (sel_kbd)   cpu_di = i8279_0_o.dout;
    else if (sel_pos)   cpu_di = pr_o[2].a_q;
    else if (sel_spr)   cpu_di = pr_o[3].a_q;
    else if (sel_in)    cpu_di = in_q;
    else if (sel_wram)  cpu_di = pr_o[0].a_q;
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

/////////////////////////////  sub CPU  /////////////////////////////

wire [15:0] sa    = z80sed_1_o.a;
wire  [7:0] sdo   = z80sed_1_o.dout;
wire        s_mreq = ~z80sed_1_o.mreq_n;
wire        s_iorq = ~z80sed_1_o.iorq_n & z80sed_1_o.m1_n;
wire        s_rd  = ~z80sed_1_o.rd_n;
wire        s_wr  = ~z80sed_1_o.wr_n;
logic       s_wr_d = 1'b0, s_in_d = 1'b0;
wire        s_wr_go = s_mreq & s_wr & ~s_wr_d;
wire        s_in    = s_iorq & s_rd;
assign      sub_ack = s_in & ~s_in_d;
wire        s_sel_ram = sa[15:13] == 3'b111;                    // E000-FFFF (2K mirrored)
wire        s_sel_bmp = sa < 16'hE000;                          // writes: star bitmap

// bitmap bit write = read-modify-write of the packed byte on block 13 port A (the sub's write lasts several clocks)
logic [12:0] bm_a;
logic  [2:0] bm_bit;
logic        bm_val;
logic  [1:0] bm_st = 2'd0;
logic        bm_we;
always_ff @(posedge clk) begin
    s_wr_d <= s_mreq & s_wr;
    s_in_d <= s_in;
    bm_we  <= 1'b0;
    if (reset) bm_st <= 2'd0;
    else case (bm_st)
        2'd0: if (s_wr_go && s_sel_bmp) begin
                  bm_a <= sa[15:3]; bm_bit <= sa[2:0]; bm_val <= sdo[0]; bm_st <= 2'd1;
              end
        2'd1: bm_st <= 2'd2;                                    // address registered, q next clock
        default: begin bm_we <= 1'b1; bm_st <= 2'd0; end
    endcase
end
logic [7:0] bm_wd;
always_comb begin
    bm_wd = pr_o[13].a_q;
    bm_wd[bm_bit] = bm_val;
end

always_comb begin
    z80sed_1_i         = '0;
    z80sed_1_i.reset_n = ~reset;
    z80sed_1_i.ce      = cpu_ce;
    z80sed_1_i.wait_n  = 1'b1;
    z80sed_1_i.int_n   = sub_int_n;
    z80sed_1_i.nmi_n   = 1'b1;
    if (~z80sed_1_o.m1_n & ~z80sed_1_o.iorq_n) z80sed_1_i.di = 8'hFF;   // interrupt acknowledge: RST 38
    else if (s_iorq)     z80sed_1_i.di = command;
    else if (sa < 16'h2000) z80sed_1_i.di = rom_d2[0];
    else if (s_sel_ram)  z80sed_1_i.di = pr_o[4].a_q;
    else                 z80sed_1_i.di = 8'hFF;
end

/////////////////////////////  picture: per-pixel stages  /////////////////////////////

wire        line_on = v < 9'd224;
wire  [7:0] y8 = v[7:0];
wire  [7:0] xx = h[7:0];

// character layer: group g (pixels 8g .. 8g + 7) shows char column PR-5194[(g - 1) & 31], fetched during group g - 1
// (for g = 0: h 312-319 of the line before, for the next line's y)
wire  [8:0] yf  = (h >= 9'd312) ? ((v == 9'd263) ? 9'd0 : v + 9'd1) : v;
wire  [4:0] fgi = (h >= 9'd312) ? 5'd31 : h[7:3];               // PR-5194 index = the fetching group
logic [7:0] fg_code_n, fg_p0_n, fg_p1_n, fg_code, fg_p0, fg_p1;
logic [4:0] fg_col;
logic [9:0] vram_a;
logic [15:0] fgt_a;
always_ff @(posedge clk) begin
    if (h[2:0] == 3'd0) begin
        case (div)
            3'd2: fg_col <= rom_d[5][4:0];                      // PR-5194 (address = fgi, set all the time)
            3'd3: vram_a <= {yf[7:3], fg_col};
            3'd6: begin fg_code_n <= pr_o[1].b_q; fgt_a <= {4'hC, 1'b0, pr_o[1].b_q, yf[2:0]}; end
            default: ;
        endcase
    end
    if (h[2:0] == 3'd1) begin
        case (div)
            3'd0: begin fg_p0_n <= rom_d[0]; fgt_a <= {4'hC, 1'b1, fg_code_n, yf[2:0]}; end
            3'd2: fg_p1_n <= rom_d[0];
            default: ;
        endcase
    end
    if (pix_ce && h[2:0] == 3'd7) begin                         // next pixel starts a group: last group's tile goes live
        fg_code <= fg_code_n;
        fg_p0   <= fg_p0_n;
        fg_p1   <= fg_p1_n;
    end
end
wire [2:0] fb        = 3'd7 - xx[2:0];
wire [7:0] foreraw_a = {fg_code[7:2], fg_p1[fb], fg_p0[fb]};

// end of stage A: char pixel, star bit (bitmap byte {y, x / 8}, block 13 port B), x
logic [7:0] a_fore, a_xx;
logic       a_star, a_on;
always_ff @(posedge clk) if (pix_ce) begin
    a_fore <= foreraw_a;
    a_star <= pr_o[13].b_q[xx[2:0]];
    a_xx   <= xx;
    a_on   <= line_on && h < 9'd256;
end

// stage B (pixel xx = h - 1): PR-5198 (bank 2 port B) by FCHG and the char pixel, sprite position RAM at div 0 / 1
// (interleaved: byte 2x = enables 0-7, 2x + 1 = 8-15), bgcolor ROM byte of the line
wire [8:0] pr5198_a = {fchg[1:0], a_fore[7:3], a_fore[1:0]};
logic [9:0] pos_a;
always_comb pos_a = (div == 3'd0) ? {1'b0, a_xx, 1'b0} : {1'b0, a_xx, 1'b1};
logic [7:0] he_lo;
always_ff @(posedge clk) if (div == 3'd1) he_lo <= pr_o[2].b_q;
logic [7:0] b_forebits, b_he_lo, b_he_hi, b_bg;
logic       b_star, b_on;
always_ff @(posedge clk) if (pix_ce) begin
    b_forebits <= rom_d[2];
    b_star     <= a_star;
    b_he_lo    <= he_lo;
    b_he_hi    <= pr_o[2].b_q;
    b_bg       <= rom_d2[1];
    b_on       <= a_on;
end

/////////////////////////////  sprites  /////////////////////////////

// 8.24 VCO step per sub-pixel by xscale (1.2K / 820R / 220 pF, fixed on this board), tabulated
function automatic [23:0] xstep(input [7:0] d);
    case (d)
        8'd0: xstep = 24'd907268; 8'd1: xstep = 24'd918632; 8'd2: xstep = 24'd930093; 8'd3: xstep = 24'd941651;
        8'd4: xstep = 24'd953307; 8'd5: xstep = 24'd965059; 8'd6: xstep = 24'd976908; 8'd7: xstep = 24'd988854;
        8'd8: xstep = 24'd1000897; 8'd9: xstep = 24'd1013038; 8'd10: xstep = 24'd1025275; 8'd11: xstep = 24'd1037610;
        8'd12: xstep = 24'd1050042; 8'd13: xstep = 24'd1062570; 8'd14: xstep = 24'd1075196; 8'd15: xstep = 24'd1087918;
        8'd16: xstep = 24'd1100737; 8'd17: xstep = 24'd1113653; 8'd18: xstep = 24'd1126665; 8'd19: xstep = 24'd1139773;
        8'd20: xstep = 24'd1152977; 8'd21: xstep = 24'd1166278; 8'd22: xstep = 24'd1179674; 8'd23: xstep = 24'd1193165;
        8'd24: xstep = 24'd1206752; 8'd25: xstep = 24'd1220434; 8'd26: xstep = 24'd1234210; 8'd27: xstep = 24'd1248081;
        8'd28: xstep = 24'd1262046; 8'd29: xstep = 24'd1276105; 8'd30: xstep = 24'd1290257; 8'd31: xstep = 24'd1304503;
        8'd32: xstep = 24'd1318841; 8'd33: xstep = 24'd1333272; 8'd34: xstep = 24'd1347794; 8'd35: xstep = 24'd1362409;
        8'd36: xstep = 24'd1377114; 8'd37: xstep = 24'd1391910; 8'd38: xstep = 24'd1406796; 8'd39: xstep = 24'd1421771;
        8'd40: xstep = 24'd1436836; 8'd41: xstep = 24'd1451989; 8'd42: xstep = 24'd1467231; 8'd43: xstep = 24'd1482559;
        8'd44: xstep = 24'd1497975; 8'd45: xstep = 24'd1513477; 8'd46: xstep = 24'd1529065; 8'd47: xstep = 24'd1544737;
        8'd48: xstep = 24'd1560494; 8'd49: xstep = 24'd1576334; 8'd50: xstep = 24'd1592258; 8'd51: xstep = 24'd1608263;
        8'd52: xstep = 24'd1624350; 8'd53: xstep = 24'd1640518; 8'd54: xstep = 24'd1656765; 8'd55: xstep = 24'd1673091;
        8'd56: xstep = 24'd1689496; 8'd57: xstep = 24'd1705978; 8'd58: xstep = 24'd1722537; 8'd59: xstep = 24'd1739171;
        8'd60: xstep = 24'd1755880; 8'd61: xstep = 24'd1772663; 8'd62: xstep = 24'd1789518; 8'd63: xstep = 24'd1806446;
        8'd64: xstep = 24'd1823444; 8'd65: xstep = 24'd1840512; 8'd66: xstep = 24'd1857650; 8'd67: xstep = 24'd1874855;
        8'd68: xstep = 24'd1892127; 8'd69: xstep = 24'd1909464; 8'd70: xstep = 24'd1926866; 8'd71: xstep = 24'd1944332;
        8'd72: xstep = 24'd1961860; 8'd73: xstep = 24'd1979449; 8'd74: xstep = 24'd1997098; 8'd75: xstep = 24'd2014806;
        8'd76: xstep = 24'd2032571; 8'd77: xstep = 24'd2050393; 8'd78: xstep = 24'd2068270; 8'd79: xstep = 24'd2086200;
        8'd80: xstep = 24'd2104184; 8'd81: xstep = 24'd2122218; 8'd82: xstep = 24'd2140302; 8'd83: xstep = 24'd2158435;
        8'd84: xstep = 24'd2176615; 8'd85: xstep = 24'd2194840; 8'd86: xstep = 24'd2213110; 8'd87: xstep = 24'd2231423;
        8'd88: xstep = 24'd2249777; 8'd89: xstep = 24'd2268171; 8'd90: xstep = 24'd2286604; 8'd91: xstep = 24'd2305074;
        8'd92: xstep = 24'd2323579; 8'd93: xstep = 24'd2342119; 8'd94: xstep = 24'd2360690; 8'd95: xstep = 24'd2379293;
        8'd96: xstep = 24'd2397925; 8'd97: xstep = 24'd2416584; 8'd98: xstep = 24'd2435270; 8'd99: xstep = 24'd2453980;
        8'd100: xstep = 24'd2472713; 8'd101: xstep = 24'd2491467; 8'd102: xstep = 24'd2510240; 8'd103: xstep = 24'd2529031;
        8'd104: xstep = 24'd2547838; 8'd105: xstep = 24'd2566659; 8'd106: xstep = 24'd2585493; 8'd107: xstep = 24'd2604338;
        8'd108: xstep = 24'd2623192; 8'd109: xstep = 24'd2642052; 8'd110: xstep = 24'd2660919; 8'd111: xstep = 24'd2679789;
        8'd112: xstep = 24'd2698661; 8'd113: xstep = 24'd2717532; 8'd114: xstep = 24'd2736402; 8'd115: xstep = 24'd2755268;
        8'd116: xstep = 24'd2774128; 8'd117: xstep = 24'd2792981; 8'd118: xstep = 24'd2811825; 8'd119: xstep = 24'd2830657;
        8'd120: xstep = 24'd2849475; 8'd121: xstep = 24'd2868279; 8'd122: xstep = 24'd2887065; 8'd123: xstep = 24'd2905832;
        8'd124: xstep = 24'd2924579; 8'd125: xstep = 24'd2943302; 8'd126: xstep = 24'd2962000; 8'd127: xstep = 24'd2980671;
        8'd128: xstep = 24'd2999313; 8'd129: xstep = 24'd3017924; 8'd130: xstep = 24'd3036501; 8'd131: xstep = 24'd3055044;
        8'd132: xstep = 24'd3073550; 8'd133: xstep = 24'd3092016; 8'd134: xstep = 24'd3110441; 8'd135: xstep = 24'd3128823;
        8'd136: xstep = 24'd3147160; 8'd137: xstep = 24'd3165449; 8'd138: xstep = 24'd3183689; 8'd139: xstep = 24'd3201877;
        8'd140: xstep = 24'd3220011; 8'd141: xstep = 24'd3238090; 8'd142: xstep = 24'd3256111; 8'd143: xstep = 24'd3274072;
        8'd144: xstep = 24'd3291971; 8'd145: xstep = 24'd3309806; 8'd146: xstep = 24'd3327575; 8'd147: xstep = 24'd3345276;
        8'd148: xstep = 24'd3362906; 8'd149: xstep = 24'd3380464; 8'd150: xstep = 24'd3397947; 8'd151: xstep = 24'd3415353;
        8'd152: xstep = 24'd3432681; 8'd153: xstep = 24'd3449928; 8'd154: xstep = 24'd3467092; 8'd155: xstep = 24'd3484171;
        8'd156: xstep = 24'd3501162; 8'd157: xstep = 24'd3518065; 8'd158: xstep = 24'd3534876; 8'd159: xstep = 24'd3551593;
        8'd160: xstep = 24'd3568216; 8'd161: xstep = 24'd3584740; 8'd162: xstep = 24'd3601165; 8'd163: xstep = 24'd3617488;
        8'd164: xstep = 24'd3633707; 8'd165: xstep = 24'd3649821; 8'd166: xstep = 24'd3665827; 8'd167: xstep = 24'd3681722;
        8'd168: xstep = 24'd3697506; 8'd169: xstep = 24'd3713176; 8'd170: xstep = 24'd3728730; 8'd171: xstep = 24'd3744165;
        8'd172: xstep = 24'd3759481; 8'd173: xstep = 24'd3774675; 8'd174: xstep = 24'd3789744; 8'd175: xstep = 24'd3804688;
        8'd176: xstep = 24'd3819504; 8'd177: xstep = 24'd3834189; 8'd178: xstep = 24'd3848743; 8'd179: xstep = 24'd3863164;
        8'd180: xstep = 24'd3877448; 8'd181: xstep = 24'd3891595; 8'd182: xstep = 24'd3905603; 8'd183: xstep = 24'd3919469;
        8'd184: xstep = 24'd3933192; 8'd185: xstep = 24'd3946770; 8'd186: xstep = 24'd3960201; 8'd187: xstep = 24'd3973483;
        8'd188: xstep = 24'd3986615; 8'd189: xstep = 24'd3999595; 8'd190: xstep = 24'd4012420; 8'd191: xstep = 24'd4025090;
        8'd192: xstep = 24'd4037602; 8'd193: xstep = 24'd4049955; 8'd194: xstep = 24'd4062147; 8'd195: xstep = 24'd4074177;
        8'd196: xstep = 24'd4086042; 8'd197: xstep = 24'd4097741; 8'd198: xstep = 24'd4109273; 8'd199: xstep = 24'd4120635;
        8'd200: xstep = 24'd4131827; 8'd201: xstep = 24'd4142847; 8'd202: xstep = 24'd4153692; 8'd203: xstep = 24'd4164363;
        8'd204: xstep = 24'd4174856; 8'd205: xstep = 24'd4185171; 8'd206: xstep = 24'd4195307; 8'd207: xstep = 24'd4205261;
        8'd208: xstep = 24'd4215033; 8'd209: xstep = 24'd4224620; 8'd210: xstep = 24'd4234022; 8'd211: xstep = 24'd4243238;
        8'd212: xstep = 24'd4252266; 8'd213: xstep = 24'd4261104; 8'd214: xstep = 24'd4269752; 8'd215: xstep = 24'd4278208;
        8'd216: xstep = 24'd4286471; 8'd217: xstep = 24'd4294540; 8'd218: xstep = 24'd4302414; 8'd219: xstep = 24'd4310091;
        8'd220: xstep = 24'd4317571; 8'd221: xstep = 24'd4324852; 8'd222: xstep = 24'd4331934; 8'd223: xstep = 24'd4338814;
        8'd224: xstep = 24'd4345494; 8'd225: xstep = 24'd4351777; 8'd226: xstep = 24'd4351777; 8'd227: xstep = 24'd4351777;
        8'd228: xstep = 24'd4351777; 8'd229: xstep = 24'd4351777; 8'd230: xstep = 24'd4351777; 8'd231: xstep = 24'd4351777;
        8'd232: xstep = 24'd4351777; 8'd233: xstep = 24'd4351777; 8'd234: xstep = 24'd4351777; 8'd235: xstep = 24'd4351777;
        8'd236: xstep = 24'd4351777; 8'd237: xstep = 24'd4351777; 8'd238: xstep = 24'd4351777; 8'd239: xstep = 24'd4351777;
        8'd240: xstep = 24'd4351777; 8'd241: xstep = 24'd4351777; 8'd242: xstep = 24'd4351777; 8'd243: xstep = 24'd4351777;
        8'd244: xstep = 24'd4351777; 8'd245: xstep = 24'd4351777; 8'd246: xstep = 24'd4351777; 8'd247: xstep = 24'd4351777;
        8'd248: xstep = 24'd4351777; 8'd249: xstep = 24'd4351777; 8'd250: xstep = 24'd4351777; 8'd251: xstep = 24'd4351777;
        8'd252: xstep = 24'd4351777; 8'd253: xstep = 24'd4351777; 8'd254: xstep = 24'd4351777; 8'd255: xstep = 24'd4351777;
        default: xstep = 24'd0;
    endcase
endfunction

// level ROM layout in DDR3 (gen_mra _BR_LEVELS, packed from 0x40000), byte offsets / lengths
function automatic [17:0] br_base(input [2:0] l);
    case (l)
        3'd0: br_base = 18'h00000; 3'd1: br_base = 18'h02000; 3'd2: br_base = 18'h04000; 3'd3: br_base = 18'h08000;
        3'd4: br_base = 18'h0C000; 3'd5: br_base = 18'h10000; 3'd6: br_base = 18'h16000; default: br_base = 18'h1C000;
    endcase
endfunction
function automatic [14:0] br_len(input [2:0] l);
    case (l)
        3'd0, 3'd1:       br_len = 15'h2000;
        3'd2, 3'd3, 3'd4: br_len = 15'h4000;
        default:          br_len = 15'h6000;
    endcase
endfunction

// line parameters (bank = line & 1), written by the HBLANK evaluation
logic [15:0] lp_off  [2][8];
logic [23:0] lp_step [2][8];
logic [14:0] lp_b0   [2][8];                                    // the line's first byte (offset bits 14-0)
logic [15:0] lp_ve   [2];

// evaluation + cache fill, during HBLANK of line v for line ye = v + 2
typedef enum logic [2:0] {E_IDLE, E_RD, E_TEST, E_P96, E_WB0, E_WB1, E_NEXT} ev_t;
ev_t         ev = E_IDLE;
logic [8:0]  ye;
logic        eb;
logic [3:0]  en;
logic [3:0]  ek;
logic [7:0]  er [8];
logic [16:0] esum;
logic        eclo;
logic [9:0]  sp_ra;
logic [7:0]  sp_wd;
logic        sp_we;
logic [2:0]  fl;
logic [2:0]  fj;
logic [7:0]  lv_on;
// pause: the evaluation writes each sprite's running offset back every line and the CPU reloads the start offsets in
// VBLANK; with the CPU stopped, the first evaluated line of each frame restores the last start offsets seen unpaused
logic [15:0] sp_start [16];
logic        e_rst;

// per-level line caches: 2 banks x 128 bytes in RAM pool block 5 + l (port A = fill write, port B = level read)
logic [7:0] c_wa;
logic [7:0] c_wd;
logic [2:0] c_wl;
logic       c_we;
logic [7:0] c_ra [8];
logic [7:0] s_cur [8];
always_comb for (int l = 0; l < 8; l++) s_cur[l] = pr_o[5 + l].b_q;

// fill: one request outstanding; the next word is requested while the previous one is written (2-word buffer)
logic        fill_go = 1'b0, f_run = 1'b0, f_out = 1'b0, f_drop = 1'b0;
logic [4:0]  f_req, f_done;
logic [11:0] fwa0;                                              // the level's first word (32K window)
logic        fa_v = 1'b0, fb_v = 1'b0;
logic [63:0] fa_q, fb_q;
logic [11:0] fa_w, fb_w;
logic [11:0] f_rw;
wire  [14:0] fb0   = lp_b0[eb][fl];
wire         fdir  = lp_off[eb][fl][15];
wire  [14:0] fbyte = {fa_w, fj};
wire  [14:0] fidx  = fdir ? fb0 - fbyte : fbyte - fb0;
wire  [11:0] f_nw  = fdir ? fwa0 - {7'd0, f_req} : fwa0 + {7'd0, f_req};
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
            fwa0  <= lp_b0[eb][0][14:3];
        end else if (f_run) begin
            if (!lv_on[fl] || f_done == 5'd17) begin            // next level
                if (!f_out && !fa_v && !fb_v) begin
                    if (fl == 3'd7) f_run <= 1'b0;
                    fl     <= fl + 3'd1;
                    f_req  <= 5'd0;
                    f_done <= 5'd0;
                    fwa0   <= lp_b0[eb][fl + 3'd1][14:3];
                end
            end else begin
                if (!f_out && !f_drop && !fb_v && f_req != 5'd17) begin
                    spr_addr <= 25'h40000 + {7'd0, br_base(fl)} + {10'd0, f_nw, 3'd0};
                    spr_req  <= 1'b1;
                    f_rw     <= f_nw;
                    f_out    <= 1'b1;
                    f_req    <= f_req + 5'd1;
                end
                if (spr_rdy && f_out) f_out <= 1'b0;
            end
        end
        // writer: bytes past the level's loaded length read as 0
        if (fa_v) begin
            fj <= fj + 3'd1;
            if (fidx < 15'd128) begin
                c_wl <= fl;
                c_wa <= {eb, fidx[6:0]};
                c_wd <= ({fa_w, fj} < br_len(fl)) ? fa_q[{fj, 3'b000} +: 8] : 8'd0;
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

// PR-5196 (Y step) bit for the evaluated sprite: address = {yscale b3, sum low byte}: block 9 = 0x20100, block 10 = 0x20200
wire [7:0] p96_q = er[3][3] ? rom_d[10] : rom_d[9];

always_ff @(posedge clk) begin
    sp_we   <= 1'b0;
    fill_go <= 1'b0;
    if (reset) begin
        ev <= E_IDLE;
    end else case (ev)
        E_IDLE:
            if (pix_ce && h == 9'd259) begin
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
            sp_ra <= {3'd0, en, ek[2:0]};
            if (ek >= 4'd2) er[3'(ek - 4'd2)] <= pr_o[3].b_q;
            if (ek == 4'd9) ev <= E_TEST;
        end
        E_TEST: begin : e_test                                  // bytes 0 / 1 not inverted on this board
            logic [9:0] s0;
            s0   = {1'b0, ye} + {2'b00, er[0]};
            esum <= {7'd0, s0} + {ye, 8'd0} + {1'b0, er[1], 8'd0};
            eclo <= s0[8];
            ev   <= E_P96;
            ek   <= 4'd0;
            e_rst <= ye == 9'd0 && pause;
            if (ye == 9'd0) begin
                if (pause) begin er[6] <= sp_start[en][7:0]; er[7] <= sp_start[en][15:8]; end
                else sp_start[en] <= {er[7], er[6]};
            end
        end
        E_P96: begin : e_p96
            logic [15:0] eoff;
            ek <= ek + 4'd1;
            if (ek == 4'd2) begin
                if (eclo && !esum[16]) begin                    // the low carry and not the high one: on this line
                    eoff = {er[7], er[6]};
                    if (!p96_q[er[3][2:0]]) eoff = eoff + {er[5], er[4]};
                    lp_ve[eb][en] <= 1'b1;
                    lp_off[eb][en[2:0]]  <= eoff;
                    lp_b0[eb][en[2:0]]   <= eoff[14:0];
                    lp_step[eb][en[2:0]] <= xstep(~er[2]);
                    lv_on[en[2:0]] <= 1'b1;
                    er[6] <= eoff[7:0];
                    er[7] <= eoff[15:8];
                    ev <= (e_rst || eoff != {er[7], er[6]}) ? E_WB0 : E_NEXT;
                end else
                    ev <= e_rst ? E_WB0 : E_NEXT;
            end
        end
        E_WB0: begin sp_ra <= {3'd0, en, 3'd6}; sp_wd <= er[6]; sp_we <= 1'b1; ev <= E_WB1; end
        E_WB1: begin sp_ra <= {3'd0, en, 3'd7}; sp_wd <= er[7]; sp_we <= 1'b1; ev <= E_NEXT; end
        E_NEXT: begin
            ek <= 4'd0;
            en <= en + 4'd1;
            if (en == 4'd15) begin fill_go <= 1'b1; ev <= E_IDLE; end
            else ev <= E_RD;
        end
        default: ev <= E_IDLE;
    endcase
end

// display side, line v (bank v & 1). s_off = {offset, nibble}: nibble 0 = high, byte = offset[14:0], offset[15] =
// run backwards; a level steps when its fraction passes 0x800000
wire        lb = v[0];
logic [16:0] s_off  [8];
logic [23:0] s_frac [8];
logic [3:0]  s_lat  [8];
logic [7:0]  s_plb = 8'd0;
logic [7:0]  lst = 8'd0;
logic [15:0] ve = 16'd0;
wire         sub_tick = (div == 3'd3) || (div == 3'd7);
wire         slot_c   = h >= 9'd2 && h < 9'd258 && line_on;     // stage C = pixel h - 2

always_comb begin
    for (int l = 0; l < 8; l++) begin : c_rd
        logic [14:0] ob, ix;
        ob = s_off[l][15:1];
        ix = s_off[l][16] ? lp_b0[lb][l] - ob : ob - lp_b0[lb][l];
        c_ra[l] = {lb, ix[6:0]};
    end
end

logic [31:0] sprbits;
logic [7:0]  sprplb;
logic [7:0]  t_forebits, t_bg;
logic        t_star, t_on;
logic [7:0]  c_forebits, c_bg;
logic        c_star, c_on;
always_ff @(posedge clk) if (pix_ce) begin
    c_forebits <= b_forebits; c_bg <= b_bg; c_star <= b_star; c_on <= b_on;
end
wire  [15:0] he_v = {b_he_hi, b_he_lo} & ve;
always_ff @(posedge clk) begin
    if (pix_ce && h == 9'd319) begin                            // load the next line's levels
        for (int l = 0; l < 8; l++) begin
            if (lp_ve[~v[0]][l] || lp_ve[~v[0]][l + 8]) begin
                s_off[l]  <= {lp_off[~v[0]][l], 1'b0};
                s_frac[l] <= 24'd0;
                s_lat[l]  <= 4'd0;
                s_plb[l]  <= 1'b0;
            end
        end
        lst <= 8'd0;
        ve  <= lp_ve[~v[0]];
    end else begin
        if (sub_tick && slot_c) begin : s_step
            logic [7:0] lsn;
            lsn = (div == 3'd3) ? (lst | he_v[15:8] | he_v[7:0]) : lst;
            for (int l = 0; l < 8; l++) begin : s_lvl
                logic [24:0] f;
                logic [3:0]  nib;
                sprbits[l]      <= lsn[l] & s_lat[l][0];
                sprbits[8 + l]  <= lsn[l] & s_lat[l][1];
                sprbits[16 + l] <= lsn[l] & s_lat[l][2];
                sprbits[24 + l] <= lsn[l] & s_lat[l][3];
                sprplb[l]       <= lsn[l] & s_plb[l];
                f   = {1'b0, s_frac[l]} + {1'b0, lp_step[lb][l]};
                nib = s_off[l][0] ? s_cur[l][3:0] : s_cur[l][7:4];
                if (lsn[l]) begin
                    if (f >= 25'h0800000) begin
                        s_frac[l] <= 24'(f - 25'h0800000);
                        s_lat[l]  <= nib;
                        s_plb[l]  <= nib != 4'h0 && nib != 4'hF;
                        if (nib == 4'hF) lsn[l] = 1'b0;          // end of the sprite row
                        s_off[l] <= s_off[l][16] ? s_off[l] - 17'd1 : s_off[l] + 17'd1;
                    end else
                        s_frac[l] <= f[23:0];
                end
            end
            lst <= lsn;
            t_forebits <= c_forebits; t_bg <= c_bg; t_star <= c_star; t_on <= c_on;
        end
        if (sub_tick && !slot_c) t_on <= 1'b0;
    end
end

/////////////////////////////  picture: priority / colour (per sub-pixel)  /////////////////////////////

// P1: LS148 mux = the lowest level with PLB, CD = that level's CDA-CDD; PR-5199 address {OBCH, mux, CD}
logic [3:0]  p1_mux;
logic [3:0]  p1_cd;
logic [7:0]  p1_forebits, p1_bg;
logic        p1_star, p1_on;
logic [9:0]  p1_99a;
logic [9:0]  p2_pal;
logic        p2_on;
always_ff @(posedge clk) begin
    if (div[1:0] == 2'd0) begin : p1                            // one clk after the sprite step
        logic [3:0] mx;
        mx = 4'hF;
        for (int l = 7; l >= 0; l--) if (sprplb[l]) mx = 4'(l);
        p1_mux <= mx;
        p1_cd  <= {sprbits[{2'd3, mx[2:0]}], sprbits[{2'd2, mx[2:0]}], sprbits[{2'd1, mx[2:0]}], sprbits[{2'd0, mx[2:0]}]};
        p1_99a <= {obch, mx[2:0], sprbits[{2'd3, mx[2:0]}], sprbits[{2'd2, mx[2:0]}], sprbits[{2'd1, mx[2:0]}],
                   sprbits[{2'd0, mx[2:0]}]};
        p1_forebits <= t_forebits; p1_bg <= t_bg; p1_star <= t_star; p1_on <= t_on;
    end
    if (div[1:0] == 2'd2) begin : p2                            // PR-5199 data ready: priority chain
        logic [9:0] fgc, spc, bgc;
        // char colour: f5-2 -> 7-4, f2-1 -> 3-2, f0 -> 0
        fgc = {2'b00, p1_forebits[5:2], 4'b0000} | {6'd0, p1_forebits[2:1], 2'b00} | {9'd0, p1_forebits[0]};
        spc = {2'b00, (p1_99a[9:8] == 2'd0) ? rom_d[11] : rom_d[12]};
        bgc = {p1_bg[5:4], p1_bg[7:6], p1_bg[3:0], 2'b00};
        if (!p1_forebits[7])       p2_pal <= fgc;
        else if (!p1_mux[3])       p2_pal <= spc;
        else if (!p1_forebits[6])  p2_pal <= fgc;
        else if (p1_star)          p2_pal <= 10'h0FF;
        else                       p2_pal <= bgc;
        p2_on <= p1_on;
    end
end
wire [8:0] pr99_lo_a = {1'b1, p1_99a[7:0]};                     // block 11 (0x20600): PR-5199 0x000-0x0FF at 0x100
wire [9:0] pr99_hi_a = p1_99a - 10'h100;                        // block 12 (0x20800): PR-5199 0x100-0x3FF

/////////////////////////////  score overlay  /////////////////////////////

function automatic [6:0] ls48(input [3:0] x);
    case (x)
        4'h0: ls48 = 7'h3F; 4'h1: ls48 = 7'h06; 4'h2: ls48 = 7'h5B; 4'h3: ls48 = 7'h4F;
        4'h4: ls48 = 7'h66; 4'h5: ls48 = 7'h6D; 4'h6: ls48 = 7'h7C; 4'h7: ls48 = 7'h07;
        4'h8: ls48 = 7'h7F; 4'h9: ls48 = 7'h67; 4'hA: ls48 = 7'h58; 4'hB: ls48 = 7'h4C;
        4'hC: ls48 = 7'h62; 4'hD: ls48 = 7'h69; 4'hE: ls48 = 7'h78; default: ls48 = 7'h00;
    endcase
endfunction

// player score = digits 31-27 (display RAM 15 hi, 15 lo, 14 hi, 14 lo, 13 hi), top left, 8 x 11 cells (as Turbo)
logic [9:0] ox;
wire  [8:0] oy = v;
wire        in_dig = ox >= 10'd8 && ox < 10'd88 && oy >= 9'd4 && oy < 9'd15;
wire  [9:0] dxo = ox - 10'd8;
wire  [2:0] dn  = dxo[9:4] < 6'd5 ? dxo[6:4] : 3'd0;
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

// resistor DAC (common scale, 1K pull-downs): R / G bits 0-2 / 3-5 (1K / 500R / 250R), B = bits 8, 9,
// 6, 7 (2.2K / 1K / 500R / 250R)
function automatic [7:0] lv_rg(input [2:0] x);
    case (x)
        3'd0: lv_rg = 8'd0;   3'd1: lv_rg = 8'd36;  3'd2: lv_rg = 8'd72;  3'd3: lv_rg = 8'd108;
        3'd4: lv_rg = 8'd145; 3'd5: lv_rg = 8'd181; 3'd6: lv_rg = 8'd217; default: lv_rg = 8'd253;
    endcase
endfunction
function automatic [7:0] lv_b(input [3:0] x);                   // x = {bit 7, bit 6, bit 9, bit 8}
    case (x)
        4'd0:  lv_b = 8'd0;   4'd1:  lv_b = 8'd16;  4'd2:  lv_b = 8'd34;  4'd3:  lv_b = 8'd50;
        4'd4:  lv_b = 8'd68;  4'd5:  lv_b = 8'd84;  4'd6:  lv_b = 8'd103; 4'd7:  lv_b = 8'd118;
        4'd8:  lv_b = 8'd137; 4'd9:  lv_b = 8'd152; 4'd10: lv_b = 8'd171; 4'd11: lv_b = 8'd187;
        4'd12: lv_b = 8'd205; 4'd13: lv_b = 8'd221; 4'd14: lv_b = 8'd239; default: lv_b = 8'd255;
    endcase
endfunction

logic [9:0] hsub;
assign hsub = {h, div[2]};
wire  [9:0] hs_at = 10'd560 + {{6{h_adj[3]}}, h_adj} * 10'd2;
wire  [8:0] vs_at = 9'd232 + {{5{v_adj[3]}}, v_adj};
always_ff @(posedge clk) begin
    ce_pix <= div[1:0] == 2'd3;
    if (div[1:0] == 2'd3) begin
        // pipeline: pixel h enters A at h, C at h + 2, colour ~1 pixel later -> visible from sub-pixel 6
        ox <= hsub - 10'd6;
        if (seg_on) begin
            video_r <= 8'hFF; video_g <= 8'h30; video_b <= 8'h20;
        end else begin
            video_r <= p2_on ? lv_rg(p2_pal[2:0]) : 8'd0;
            video_g <= p2_on ? lv_rg(p2_pal[5:3]) : 8'd0;
            video_b <= p2_on ? lv_b({p2_pal[7:6], p2_pal[9:8]}) : 8'd0;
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
    rom_a[1]  = {1'b0, ca[14:0]};                               // main CPU (0x10000)
    rom_a2[1] = {3'b100, mov[4:0], y8};                         // bgcolor (0x18000): {MOV, y}
    rom_a[0]  = fgt_a;                                          // fg tiles (0x0C000)
    rom_a2[0] = {3'd0, sa[12:0]};                               // sub CPU (0x00000)
    rom_a[2]  = 16'h0500 + {7'd0, pr5198_a};                    // PR-5198 (0x20500)
    rom_a[5]  = {11'd0, fgi};                                   // PR-5194 (32)
    rom_a[9]  = {8'd0, esum[7:0]};                              // PR-5196 0x000-0x0FF (0x20100)
    rom_a[10] = {8'd0, esum[7:0]};                              // PR-5196 0x100-0x1FF (0x20200)
    rom_a[11] = {7'd0, pr99_lo_a};                              // PR-5199 0x000-0x0FF (0x20700)
    rom_a[12] = {6'd0, pr99_hi_a};                              // PR-5199 0x100-0x3FF (0x20800)
end

wire hs_vram = hs_address[15:11] == 5'b11000;                  // hiscore address in C000-C7FF

always_comb begin
    pr_i = '0;
    // 0: scratch F800-FFFF (port B = hiscore)
    pr_i[0].a_addr = {5'd0, ca[10:0]};
    pr_i[0].a_d    = cdo;
    pr_i[0].a_we   = cpu_wr && sel_wram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && !hs_vram;
    // 1: fix page C000-C7FF (port B = character fetch)
    pr_i[1].a_addr = {5'd0, ca[10:0]};
    pr_i[1].a_d    = cdo;
    pr_i[1].a_we   = cpu_wr && sel_vram;
    pr_i[1].b_addr = (hs_access && hs_vram) ? {5'd0, hs_address[10:0]} : {6'd0, vram_a};
    pr_i[1].b_d    = hs_data_in;
    pr_i[1].b_we   = hs_write && hs_vram;
    // 2: sprite position E000-E3FF (port B = enables)
    pr_i[2].a_addr = {6'd0, ca[9:0]};
    pr_i[2].a_d    = cdo;
    pr_i[2].a_we   = cpu_wr && sel_pos;
    pr_i[2].b_addr = {6'd0, pos_a};
    // 3: sprite RAM E400-E7FF (port B = evaluation, offset write-back)
    pr_i[3].a_addr = {6'd0, ca[9:0]};
    pr_i[3].a_d    = cdo;
    pr_i[3].a_we   = cpu_wr && sel_spr;
    pr_i[3].b_addr = {6'd0, sp_ra};
    pr_i[3].b_d    = sp_wd;
    pr_i[3].b_we   = sp_we;
    // 4: sub CPU RAM E000-E7FF
    pr_i[4].a_addr = {5'd0, sa[10:0]};
    pr_i[4].a_d    = sdo;
    pr_i[4].a_we   = s_mreq && s_wr && s_sel_ram;
    // 5-12: sprite level line caches
    for (int l = 0; l < 8; l++) begin
        pr_i[5 + l].a_addr = {8'd0, c_wa};
        pr_i[5 + l].a_d    = c_wd;
        pr_i[5 + l].a_we   = c_we && c_wl == 3'(l);
        pr_i[5 + l].b_addr = {8'd0, c_ra[l]};
    end
    // 13: star bitmap (port A = sub CPU read-modify-write, port B = display {y, x / 8})
    pr_i[13].a_addr = {3'd0, bm_a};
    pr_i[13].a_d    = bm_wd;
    pr_i[13].a_we   = bm_we;
    pr_i[13].b_addr = {3'd0, y8, xx[7:3]};
end

// hiscore port: F800-FFFF scratch (block 0 port B), C000-C7FF fix page (block 1 port B, switched over from the video
// fetch only while the hiscore module reads / writes, CPU paused)
assign hs_data_out = hs_vram ? pr_o[1].b_q : pr_o[0].b_q;

/////////////////////////////  sound  /////////////////////////////

// 8255 #1 port A: PA0-3 data into the 14175s (7417 buffers), PA4 rising = HIT DIS0-2 (IC2), PA5 rising = ACC0-3
// (IC6); ports A / B and the latches -> dsnd_0 / 1 / 2 (one board over three engines, each sums its share)
logic [7:0] snd_a_d = 8'd0;
logic [2:0] hit_dis = 3'd0;
logic [3:0] acc = 4'd0;
always_ff @(posedge clk) begin
    snd_a_d <= ppi_a[1];
    if (ppi_a[1][4] && !snd_a_d[4]) hit_dis <= ppi_a[1][2:0];
    if (ppi_a[1][5] && !snd_a_d[5]) acc     <= ppi_a[1][3:0];
end
assign dsnd_0_i.src = {40'd0, 1'b0, hit_dis, acc, ppi_b[1], ppi_a[1]};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;
wire signed [17:0] mix = $signed({{2{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{2{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                       + $signed({{2{dsnd_2_o.out[15]}}, dsnd_2_o.out});
assign audio = (mix > 18'sd32767) ? 16'sd32767 : (mix < -18'sd32768) ? -16'sd32768 : mix[15:0];

endmodule
