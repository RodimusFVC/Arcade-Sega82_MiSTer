//============================================================================
//  subroc_board.sv - Sega Z80-3D system, Subroc-3D (CPU board + PROM board)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME turbo.cpp / turbo_v.cpp (Alex Pasadyn, Howie Cohen, Frank Palazzolo, Ernesto Corvi, Aaron Giles, BSD-3-Clause)
//
//  clk = 39.936 MHz (turbo clock set). Z80 = clk / 8 (MASTER_CLOCK / 4), pixel = clk / 8, sprite sub-pixel = clk / 4.
//  Raster 320 x 264, visible 256 x 224 (as Turbo); output at the sub-pixel rate (512 x 224).
//  CPU (z80sed_0): ROM 0000-9FFF, sprite position A000-A3FF, sprite RAM A400-A7FF, inputs A800-AFFF (IN0, IN1, DSW2,
//  DSW3), scratch B000-B7FF, fix page E000-E7FF, 8255 #0 E800 (A = PLY0-3, B = coin meters / start lamp / FLIP, C =
//  COL0-3), 8255 #1 F000 (sound board A / B / C), i8279 F800 (score LEDs, DSW1 on the return lines), vblank IRQ0.
//  Picture, per pixel: character layer (FLIP = 8255 #0 PB4 picks the columns through PR-1454: the second eye's offset,
//  it also drives the 3D scope shutter), PR-1620 char colour, sprite position enables; per sub-pixel: 8 sprite levels
//  (Turbo's evaluation / DDR3 line caches, PR-1449 Y step), MPLB = char b7 | PR-1620 low nibble 0; MUX = PR-1450
//  {PLY1, /PLB0-7} nibble by PLY0 (0 while MPLB = 0); MUX3 picks CD (sprite level MUX0-2) or the char colour; PR-1419
//  {COL, MUX3, colour} -> 8-bit colour through the board's resistor DAC (as Turbo).
//  ROM banks: 1 port B = CPU (0x10000), 0 port B = fg tiles (0x0C000), 2 port A = PR-1419 (0x20000), 2 port B = PR-1450
//  (0x20500; PR-1449 0x20300 during the HBLANK evaluation); PROM blocks: 10 = PR-1620 (0x20200), 12 = PR-1454 (0x20920).
//  Sprite levels in DDR3 from 0x40000 as loaded (32K per level, empty sockets 0).
//  The monitor is seen in a mirror (FLIP_X): each line goes through a line buffer (pool block 13, 2 x 512) and comes
//  out mirrored one line later. The score LEDs (i8279) are an overlay, not mirrored.
//  RAM pool: 0 scratch 2K (port B = hiscore), 1 fix page 2K, 2 sprite position 1K, 3 sprite RAM 1K, 5-12 sprite level
//  line caches (2 x 128), 13 mirror line buffer.
//  Sound: Sound Board 834-0246 as three dsnd_engine programs (tools/dsnd_subroc.py, MRA index 5): sources = the four
//  14175 latch pairs (MISSILE / TORPEDO / FIGHTER / HIT DIS / DIR) and 8255 #1 port C; stereo.
//  CRT Flip: not available (sprite levels only run forwards; a flip needs a frame buffer), as Turbo.
//============================================================================

module subroc_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,        // IN0, IN1, DSW1, DSW2, DSW3

    output chip_pool_pkg::z80sed_i_t       z80sed_0_i,
    input  chip_pool_pkg::z80sed_o_t       z80sed_0_o,
    output chip_pool_pkg::i8279_i_t        i8279_0_i,
    input  chip_pool_pkg::i8279_o_t        i8279_0_o,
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
    output logic signed [15:0] audio_r,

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

wire sel_rom  = ca < 16'hA000;                                  // 0000-9FFF
wire sel_pos  = ca[15:10] == 6'b101000;                         // A000-A3FF
wire sel_spr  = ca[15:10] == 6'b101001;                         // A400-A7FF
wire sel_in   = ca[15:11] == 5'b10101;                          // A800-AFFF
wire sel_wram = ca[15:11] == 5'b10110;                          // B000-B7FF
wire sel_vram = ca[15:11] == 5'b11100;                          // E000-E7FF
wire sel_ppi0 = ca[15:11] == 5'b11101;                          // E800-EFFF
wire sel_ppi1 = ca[15:11] == 5'b11110;                          // F000-F7FF
wire sel_kbd  = ca[15:11] == 5'b11111;                          // F800-FFFF i8279

wire [7:0] in0  = in_ports[7:0];
wire [7:0] in1  = in_ports[15:8];
wire [7:0] dsw1 = in_ports[23:16];
wire [7:0] dsw2 = in_ports[31:24];
wire [7:0] dsw3 = in_ports[39:32];

// 8255s (mode 0 outputs): #0 = PLY0-3, coin meters / start lamp / FLIP, COL0-3; #1 = sound board A / B / C
logic [1:0][7:0] ppi_a, ppi_b, ppi_c;
logic            irq = 1'b0;
wire  [3:0]      ply  = ppi_a[0][3:0];
wire             flip = ppi_b[0][4];
wire  [3:0]      col  = ppi_c[0][3:0];

always_ff @(posedge clk) begin
    wr_d <= cpu_wr;
    rd_d <= cpu_rd;
    if (reset) begin
        ppi_a <= '0; ppi_b <= '0; ppi_c <= '0;
        irq <= 1'b0;
    end else begin
        if (wr_go && (sel_ppi0 || sel_ppi1)) begin : ppi_w
            logic n;
            n = sel_ppi1;
            case (ca[1:0])
                2'd0: ppi_a[n] <= cdo;
                2'd1: ppi_b[n] <= cdo;
                2'd2: ppi_c[n] <= cdo;
                default: if (cdo[7]) begin                      // mode set: outputs cleared
                             ppi_a[n] <= 8'd0; ppi_b[n] <= 8'd0; ppi_c[n] <= 8'd0;
                         end else
                             ppi_c[n][cdo[3:1]] <= cdo[0];
            endcase
        end
        if (pix_ce && h == 9'd319 && v == 9'd223) irq <= 1'b1;
        if (intak) irq <= 1'b0;
    end
end

logic [7:0] ppi_q, in_q;
always_comb begin
    case (ca[1:0])
        2'd0:    ppi_q = ppi_a[sel_ppi1];
        2'd1:    ppi_q = ppi_b[sel_ppi1];
        2'd2:    ppi_q = ppi_c[sel_ppi1];
        default: ppi_q = 8'hFF;
    endcase
    case (ca[1:0])
        2'd0:    in_q = in0;
        2'd1:    in_q = in1;
        2'd2:    in_q = dsw2;
        default: in_q = dsw3;
    endcase
end

logic [7:0] cpu_di;
always_comb begin
    if (intak)          cpu_di = 8'hFF;
    else if (sel_rom)   cpu_di = rom_d[1];
    else if (sel_pos)   cpu_di = pr_o[2].a_q;
    else if (sel_spr)   cpu_di = pr_o[3].a_q;
    else if (sel_in)    cpu_di = in_q;
    else if (sel_wram)  cpu_di = pr_o[0].a_q;
    else if (sel_vram)  cpu_di = pr_o[1].a_q;
    else if (sel_ppi0 || sel_ppi1) cpu_di = ppi_q;
    else if (sel_kbd)   cpu_di = i8279_0_o.dout;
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
wire  [7:0] xx = h[7:0];

// character layer: group g (pixels 8g .. 8g + 7) shows char column g, or PR-1454[g] while FLIP; fetched during group
// g - 1 (for g = 0: h 312-319 of the line before, for the next line's y)
wire  [8:0] yf  = (h >= 9'd312) ? ((v == 9'd263) ? 9'd0 : v + 9'd1) : v;
wire  [4:0] fgi = (h >= 9'd312) ? 5'd0 : h[7:3] + 5'd1;        // the group being fetched for
logic [7:0] fg_code_n, fg_p0_n, fg_p1_n, fg_code, fg_p0, fg_p1;
logic [4:0] fg_col;
logic [9:0] vram_a;
logic [15:0] fgt_a;
always_ff @(posedge clk) begin
    if (h[2:0] == 3'd0) begin
        case (div)
            3'd2: fg_col <= flip ? rom_d[12][4:0] : fgi;        // PR-1454 (address = fgi, set all the time)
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

// end of stage A: char pixel, x
logic [7:0] a_fore, a_xx;
logic       a_on;
always_ff @(posedge clk) if (pix_ce) begin
    a_fore <= foreraw_a;
    a_xx   <= xx;
    a_on   <= line_on && h < 9'd256;
end

// stage B (pixel xx = h - 1): PR-1620 (block 10 port B) by the char pixel, sprite position RAM at div 0 / 1
// (interleaved: byte 2x = enables 0-7, 2x + 1 = 8-15)
logic [9:0] pos_a;
always_comb pos_a = (div == 3'd0) ? {1'b0, a_xx, 1'b0} : {1'b0, a_xx, 1'b1};
logic [7:0] he_lo;
always_ff @(posedge clk) if (div == 3'd1) he_lo <= pr_o[2].b_q;
logic [7:0] b_forebits, b_he_lo, b_he_hi;
logic       b_fore7, b_on;
always_ff @(posedge clk) if (pix_ce) begin
    b_forebits <= rom_d[10];
    b_fore7    <= a_fore[7];
    b_he_lo    <= he_lo;
    b_he_hi    <= pr_o[2].b_q;
    b_on       <= a_on;
end

/////////////////////////////  sprites  /////////////////////////////

// 8.24 VCO step per sub-pixel by xscale (1.2K / 1.2K / 220 pF, fixed on this board), tabulated
function automatic [23:0] xstep(input [7:0] d);
    case (d)
        8'd0: xstep = 24'd907268; 8'd1: xstep = 24'd917027; 8'd2: xstep = 24'd926858; 8'd3: xstep = 24'd936760;
        8'd4: xstep = 24'd946733; 8'd5: xstep = 24'd956778; 8'd6: xstep = 24'd966895; 8'd7: xstep = 24'd977084;
        8'd8: xstep = 24'd987344; 8'd9: xstep = 24'd997676; 8'd10: xstep = 24'd1008080; 8'd11: xstep = 24'd1018555;
        8'd12: xstep = 24'd1029103; 8'd13: xstep = 24'd1039721; 8'd14: xstep = 24'd1050412; 8'd15: xstep = 24'd1061174;
        8'd16: xstep = 24'd1072007; 8'd17: xstep = 24'd1082912; 8'd18: xstep = 24'd1093888; 8'd19: xstep = 24'd1104936;
        8'd20: xstep = 24'd1116055; 8'd21: xstep = 24'd1127245; 8'd22: xstep = 24'd1138507; 8'd23: xstep = 24'd1149839;
        8'd24: xstep = 24'd1161242; 8'd25: xstep = 24'd1172716; 8'd26: xstep = 24'd1184260; 8'd27: xstep = 24'd1195875;
        8'd28: xstep = 24'd1207560; 8'd29: xstep = 24'd1219315; 8'd30: xstep = 24'd1231140; 8'd31: xstep = 24'd1243035;
        8'd32: xstep = 24'd1255000; 8'd33: xstep = 24'd1267034; 8'd34: xstep = 24'd1279137; 8'd35: xstep = 24'd1291309;
        8'd36: xstep = 24'd1303550; 8'd37: xstep = 24'd1315860; 8'd38: xstep = 24'd1328237; 8'd39: xstep = 24'd1340683;
        8'd40: xstep = 24'd1353196; 8'd41: xstep = 24'd1365777; 8'd42: xstep = 24'd1378425; 8'd43: xstep = 24'd1391140;
        8'd44: xstep = 24'd1403922; 8'd45: xstep = 24'd1416769; 8'd46: xstep = 24'd1429683; 8'd47: xstep = 24'd1442662;
        8'd48: xstep = 24'd1455707; 8'd49: xstep = 24'd1468816; 8'd50: xstep = 24'd1481990; 8'd51: xstep = 24'd1495228;
        8'd52: xstep = 24'd1508530; 8'd53: xstep = 24'd1521895; 8'd54: xstep = 24'd1535323; 8'd55: xstep = 24'd1548814;
        8'd56: xstep = 24'd1562367; 8'd57: xstep = 24'd1575981; 8'd58: xstep = 24'd1589657; 8'd59: xstep = 24'd1603394;
        8'd60: xstep = 24'd1617190; 8'd61: xstep = 24'd1631047; 8'd62: xstep = 24'd1644963; 8'd63: xstep = 24'd1658937;
        8'd64: xstep = 24'd1672970; 8'd65: xstep = 24'd1687061; 8'd66: xstep = 24'd1701209; 8'd67: xstep = 24'd1715413;
        8'd68: xstep = 24'd1729674; 8'd69: xstep = 24'd1743990; 8'd70: xstep = 24'd1758362; 8'd71: xstep = 24'd1772787;
        8'd72: xstep = 24'd1787267; 8'd73: xstep = 24'd1801799; 8'd74: xstep = 24'd1816384; 8'd75: xstep = 24'd1831021;
        8'd76: xstep = 24'd1845710; 8'd77: xstep = 24'd1860449; 8'd78: xstep = 24'd1875238; 8'd79: xstep = 24'd1890076;
        8'd80: xstep = 24'd1904963; 8'd81: xstep = 24'd1919898; 8'd82: xstep = 24'd1934880; 8'd83: xstep = 24'd1949908;
        8'd84: xstep = 24'd1964982; 8'd85: xstep = 24'd1980101; 8'd86: xstep = 24'd1995265; 8'd87: xstep = 24'd2010472;
        8'd88: xstep = 24'd2025721; 8'd89: xstep = 24'd2041013; 8'd90: xstep = 24'd2056346; 8'd91: xstep = 24'd2071719;
        8'd92: xstep = 24'd2087132; 8'd93: xstep = 24'd2102583; 8'd94: xstep = 24'd2118072; 8'd95: xstep = 24'd2133598;
        8'd96: xstep = 24'd2149161; 8'd97: xstep = 24'd2164759; 8'd98: xstep = 24'd2180391; 8'd99: xstep = 24'd2196057;
        8'd100: xstep = 24'd2211755; 8'd101: xstep = 24'd2227485; 8'd102: xstep = 24'd2243246; 8'd103: xstep = 24'd2259037;
        8'd104: xstep = 24'd2274857; 8'd105: xstep = 24'd2290705; 8'd106: xstep = 24'd2306580; 8'd107: xstep = 24'd2322482;
        8'd108: xstep = 24'd2338408; 8'd109: xstep = 24'd2354359; 8'd110: xstep = 24'd2370332; 8'd111: xstep = 24'd2386328;
        8'd112: xstep = 24'd2402345; 8'd113: xstep = 24'd2418383; 8'd114: xstep = 24'd2434439; 8'd115: xstep = 24'd2450513;
        8'd116: xstep = 24'd2466605; 8'd117: xstep = 24'd2482712; 8'd118: xstep = 24'd2498835; 8'd119: xstep = 24'd2514971;
        8'd120: xstep = 24'd2531120; 8'd121: xstep = 24'd2547281; 8'd122: xstep = 24'd2563452; 8'd123: xstep = 24'd2579633;
        8'd124: xstep = 24'd2595822; 8'd125: xstep = 24'd2612018; 8'd126: xstep = 24'd2628221; 8'd127: xstep = 24'd2644428;
        8'd128: xstep = 24'd2660639; 8'd129: xstep = 24'd2676853; 8'd130: xstep = 24'd2693069; 8'd131: xstep = 24'd2709285;
        8'd132: xstep = 24'd2725500; 8'd133: xstep = 24'd2741713; 8'd134: xstep = 24'd2757923; 8'd135: xstep = 24'd2774128;
        8'd136: xstep = 24'd2790328; 8'd137: xstep = 24'd2806522; 8'd138: xstep = 24'd2822707; 8'd139: xstep = 24'd2838883;
        8'd140: xstep = 24'd2855048; 8'd141: xstep = 24'd2871202; 8'd142: xstep = 24'd2887343; 8'd143: xstep = 24'd2903470;
        8'd144: xstep = 24'd2919582; 8'd145: xstep = 24'd2935677; 8'd146: xstep = 24'd2951754; 8'd147: xstep = 24'd2967812;
        8'd148: xstep = 24'd2983849; 8'd149: xstep = 24'd2999865; 8'd150: xstep = 24'd3015857; 8'd151: xstep = 24'd3031826;
        8'd152: xstep = 24'd3047769; 8'd153: xstep = 24'd3063685; 8'd154: xstep = 24'd3079573; 8'd155: xstep = 24'd3095431;
        8'd156: xstep = 24'd3111259; 8'd157: xstep = 24'd3127055; 8'd158: xstep = 24'd3142818; 8'd159: xstep = 24'd3158545;
        8'd160: xstep = 24'd3174237; 8'd161: xstep = 24'd3189892; 8'd162: xstep = 24'd3205508; 8'd163: xstep = 24'd3221084;
        8'd164: xstep = 24'd3236619; 8'd165: xstep = 24'd3252111; 8'd166: xstep = 24'd3267560; 8'd167: xstep = 24'd3282963;
        8'd168: xstep = 24'd3298320; 8'd169: xstep = 24'd3313629; 8'd170: xstep = 24'd3328889; 8'd171: xstep = 24'd3344098;
        8'd172: xstep = 24'd3359255; 8'd173: xstep = 24'd3374359; 8'd174: xstep = 24'd3389409; 8'd175: xstep = 24'd3404403;
        8'd176: xstep = 24'd3419339; 8'd177: xstep = 24'd3434217; 8'd178: xstep = 24'd3449036; 8'd179: xstep = 24'd3463793;
        8'd180: xstep = 24'd3478487; 8'd181: xstep = 24'd3493118; 8'd182: xstep = 24'd3507684; 8'd183: xstep = 24'd3522183;
        8'd184: xstep = 24'd3536614; 8'd185: xstep = 24'd3550976; 8'd186: xstep = 24'd3565268; 8'd187: xstep = 24'd3579487;
        8'd188: xstep = 24'd3593634; 8'd189: xstep = 24'd3607707; 8'd190: xstep = 24'd3621703; 8'd191: xstep = 24'd3635623;
        8'd192: xstep = 24'd3649464; 8'd193: xstep = 24'd3663226; 8'd194: xstep = 24'd3676907; 8'd195: xstep = 24'd3690505;
        8'd196: xstep = 24'd3704020; 8'd197: xstep = 24'd3717450; 8'd198: xstep = 24'd3730794; 8'd199: xstep = 24'd3744051;
        8'd200: xstep = 24'd3757220; 8'd201: xstep = 24'd3770298; 8'd202: xstep = 24'd3783285; 8'd203: xstep = 24'd3796180;
        8'd204: xstep = 24'd3808981; 8'd205: xstep = 24'd3821687; 8'd206: xstep = 24'd3834298; 8'd207: xstep = 24'd3846810;
        8'd208: xstep = 24'd3859225; 8'd209: xstep = 24'd3871539; 8'd210: xstep = 24'd3883753; 8'd211: xstep = 24'd3895864;
        8'd212: xstep = 24'd3907872; 8'd213: xstep = 24'd3919775; 8'd214: xstep = 24'd3931573; 8'd215: xstep = 24'd3943264;
        8'd216: xstep = 24'd3954846; 8'd217: xstep = 24'd3966319; 8'd218: xstep = 24'd3977682; 8'd219: xstep = 24'd3988934;
        8'd220: xstep = 24'd4000072; 8'd221: xstep = 24'd4011097; 8'd222: xstep = 24'd4022007; 8'd223: xstep = 24'd4032801;
        8'd224: xstep = 24'd4043478; 8'd225: xstep = 24'd4054037; 8'd226: xstep = 24'd4064477; 8'd227: xstep = 24'd4074796;
        8'd228: xstep = 24'd4084994; 8'd229: xstep = 24'd4095069; 8'd230: xstep = 24'd4105021; 8'd231: xstep = 24'd4114849;
        8'd232: xstep = 24'd4124551; 8'd233: xstep = 24'd4134127; 8'd234: xstep = 24'd4143575; 8'd235: xstep = 24'd4152895;
        8'd236: xstep = 24'd4162085; 8'd237: xstep = 24'd4171145; 8'd238: xstep = 24'd4180074; 8'd239: xstep = 24'd4188871;
        8'd240: xstep = 24'd4197534; 8'd241: xstep = 24'd4206064; 8'd242: xstep = 24'd4214459; 8'd243: xstep = 24'd4222717;
        8'd244: xstep = 24'd4230840; 8'd245: xstep = 24'd4238824; 8'd246: xstep = 24'd4246671; 8'd247: xstep = 24'd4254378;
        8'd248: xstep = 24'd4261945; 8'd249: xstep = 24'd4269372; 8'd250: xstep = 24'd4276657; 8'd251: xstep = 24'd4283799;
        8'd252: xstep = 24'd4290799; 8'd253: xstep = 24'd4297655; 8'd254: xstep = 24'd4304366; 8'd255: xstep = 24'd4310932;
        default: xstep = 24'd0;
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
wire         ev_start = ev == E_IDLE && pix_ce && h == 9'd262;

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
                    spr_addr <= 25'h40000 + {7'd0, fl, 15'd0} + {10'd0, f_nw, 3'd0};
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
            if (fidx < 15'd128) begin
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

// PR-1449 (Y step) bit for the evaluated sprite: address = {yscale b3, sum low byte}, bank 2 port B (0x20300) while the
// evaluation runs (HBLANK: the colour chain's PR-1450 reads on that port are idle)
wire [7:0] p96_q = rom_d[2];

always_ff @(posedge clk) begin
    sp_we   <= 1'b0;
    fill_go <= 1'b0;
    if (reset) begin
        ev <= E_IDLE;
    end else case (ev)
        E_IDLE:
            if (pix_ce && h == 9'd262) begin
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
// run backwards; a level steps when its fraction passes 0x800000; nibbles 3 / 15 end the row, PLB = not 0 / 3 / 12 / 15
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
logic [7:0]  t_forebits;
logic        t_mplb, t_on;
logic [7:0]  c_forebits;
logic        c_mplb, c_on;
always_ff @(posedge clk) if (pix_ce) begin
    c_forebits <= b_forebits; c_mplb <= b_fore7 || b_forebits[3:0] == 4'd0; c_on <= b_on;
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
                        s_plb[l]  <= !(nib == 4'h0 || nib == 4'h3 || nib == 4'hC || nib == 4'hF);
                        if (nib == 4'h3 || nib == 4'hF) lsn[l] = 1'b0;   // END: CDA = 1, CDA ^ CDB = 0, CDC ^ CDD = 0
                        s_off[l] <= s_off[l][16] ? s_off[l] - 17'd1 : s_off[l] + 17'd1;
                    end else
                        s_frac[l] <= f[23:0];
                end
            end
            lst <= lsn;
            t_forebits <= c_forebits; t_mplb <= c_mplb; t_on <= c_on;
        end
        if (sub_tick && !slot_c) t_on <= 1'b0;
    end
end


/////////////////////////////  picture: priority / colour (per sub-pixel)  /////////////////////////////

// P1 (one clk after the sprite step): /PLB0-7 -> PR-1450 address {PLY1, /PLB} (bank 2 port B); P2: MUX = its nibble by
// PLY0 (0 while MPLB = 0), CD = level MUX0-2's CDA-CDD, MUX3 picks CD or the char colour -> PR-1419 address {COL, MUX3,
// colour} (bank 2 port A); P3: PR-1419 = the colour
logic [7:0]  p1_plbn;
logic [31:0] p1_bits;
logic [3:0]  p1_fore;
logic        p1_mplb, p1_on;
logic [8:0]  p2_19a;
logic        p2_on;
logic [7:0]  p3_pal;
logic        p3_on;
always_ff @(posedge clk) begin
    if (div[1:0] == 2'd0) begin
        p1_plbn <= ~sprplb;
        p1_bits <= sprbits;
        p1_fore <= t_forebits[3:0];
        p1_mplb <= t_mplb;
        p1_on   <= t_on;
        p3_pal  <= rom_d2[2];
        p3_on   <= p2_on;
    end
    if (div[1:0] == 2'd2) begin : p2
        logic [3:0] mx, cd;
        mx = !p1_mplb ? 4'd0 : ply[0] ? rom_d[2][7:4] : rom_d[2][3:0];
        cd = {p1_bits[{2'd3, mx[2:0]}], p1_bits[{2'd2, mx[2:0]}], p1_bits[{2'd1, mx[2:0]}], p1_bits[{2'd0, mx[2:0]}]};
        p2_19a <= {col, mx[3], mx[3] ? cd : p1_fore};
        p2_on  <= p1_on;
    end
end

/////////////////////////////  score overlay  /////////////////////////////

function automatic [6:0] ls48(input [3:0] x);
    case (x)
        4'h0: ls48 = 7'h3F; 4'h1: ls48 = 7'h06; 4'h2: ls48 = 7'h5B; 4'h3: ls48 = 7'h4F;
        4'h4: ls48 = 7'h66; 4'h5: ls48 = 7'h6D; 4'h6: ls48 = 7'h7C; 4'h7: ls48 = 7'h07;
        4'h8: ls48 = 7'h7F; 4'h9: ls48 = 7'h67; 4'hA: ls48 = 7'h58; 4'hB: ls48 = 7'h4C;
        4'hC: ls48 = 7'h62; 4'hD: ls48 = 7'h69; 4'hE: ls48 = 7'h78; default: ls48 = 7'h00;
    endcase
endfunction

// player score = the panel's digits 4 5 2 3 0 1 (display RAM 2 lo, 2 hi, 1 lo, 1 hi, 0 lo, 0 hi), bottom left (the
// game draws its own score at the top), 8 x 11 cells
logic [9:0] ox;
wire  [8:0] oy = v - 9'd1;                                      // output line v shows render line v - 1
wire        in_dig = ox >= 10'd8 && ox < 10'd104 && oy >= 9'd212 && oy < 9'd223;
wire  [9:0] dxo = ox - 10'd8;
wire  [2:0] dn  = dxo[9:4] < 6'd6 ? dxo[6:4] : 3'd0;
wire  [2:0] px  = dxo[3:1];
wire  [3:0] py  = oy[3:0] - 4'd4;
always_comb led_a = 4'd2 - {2'd0, dn[2:1]};
wire  [3:0] nib = dn[0] ? i8279_0_o.disp_q[7:4] : i8279_0_o.disp_q[3:0];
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

// resistor DAC (as Turbo): R / G bits 0-2 / 3-5 (1K / 470R / 220R), B bits 6-7 (470R / 220R), 470R pull-downs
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

// mirror (FLIP_X): sub-pixel k of line v is written to buffer {v[0], k} and read back as {~v[0], 511 - k} during line
// v + 1 (block 13: port A write at the output tick, port B read address stable over the tick)
logic [9:0] hsub;
assign hsub = {h, div[2]};
wire  [9:0] kx    = hsub - 10'd7;                                // colour of pixel h at sub-pixel 7 + (PR-1419 stage)
wire        kx_on = hsub >= 10'd7 && hsub < 10'd519;
wire  [9:0] hs_at = 10'd560 + {{6{h_adj[3]}}, h_adj} * 10'd2;
wire  [8:0] vs_at = 9'd233 + {{5{v_adj[3]}}, v_adj};
wire  [7:0] mq    = pr_o[13].b_q;
always_ff @(posedge clk) begin
    ce_pix <= div[1:0] == 2'd3;
    if (div[1:0] == 2'd3) begin
        ox <= kx;
        if (seg_on) begin
            video_r <= 8'hFF; video_g <= 8'h30; video_b <= 8'h20;
        end else begin
            video_r <= lv3(mq[2:0]);
            video_g <= lv3(mq[5:3]);
            video_b <= lv2(mq[7:6]);
        end
        video_hblank <= !kx_on;
        video_vblank <= !(v >= 9'd1 && v < 9'd225);
        video_hs     <= hsub >= hs_at && hsub < hs_at + 10'd48;
        video_vs     <= v >= vs_at && v < vs_at + 9'd3;
    end
end

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[1]  = ca;                                             // CPU (0x10000)
    rom_a[0]  = fgt_a;                                          // fg tiles (0x0C000)
    rom_a[2]  = (ev != E_IDLE) ? 16'h0300 + {7'd0, er[3][3], esum[7:0]}     // PR-1449 (0x20300) while evaluating
                               : 16'h0500 + {7'd0, ply[1], p1_plbn};        // PR-1450 (0x20500)
    rom_a2[2] = {7'd0, p2_19a};                                 // PR-1419 (0x20000)
    rom_a[10] = {8'd0, a_fore};                                 // PR-1620 (0x20200)
    rom_a[12] = 16'h0120 + {11'd0, fgi};                        // PR-1454 (0x20920)
end

wire hs_vram = hs_address[15:11] == 5'b11100;                  // hiscore address in E000-E7FF

always_comb begin
    pr_i = '0;
    // 0: scratch B000-B7FF (port B = hiscore)
    pr_i[0].a_addr = {5'd0, ca[10:0]};
    pr_i[0].a_d    = cdo;
    pr_i[0].a_we   = cpu_wr && sel_wram;
    pr_i[0].b_addr = {5'd0, hs_address[10:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write && !hs_vram;
    // 1: fix page E000-E7FF (port B = character fetch)
    pr_i[1].a_addr = {5'd0, ca[10:0]};
    pr_i[1].a_d    = cdo;
    pr_i[1].a_we   = cpu_wr && sel_vram;
    pr_i[1].b_addr = (hs_access && hs_vram) ? {5'd0, hs_address[10:0]} : {6'd0, vram_a};
    pr_i[1].b_d    = hs_data_in;
    pr_i[1].b_we   = hs_write && hs_vram;
    // 2: sprite position A000-A3FF (port B = enables)
    pr_i[2].a_addr = {6'd0, ca[9:0]};
    pr_i[2].a_d    = cdo;
    pr_i[2].a_we   = cpu_wr && sel_pos;
    pr_i[2].b_addr = {6'd0, pos_a};
    // 3: sprite RAM A400-A7FF (port B = evaluation, offset write-back)
    pr_i[3].a_addr = {6'd0, ca[9:0]};
    pr_i[3].a_d    = cdo;
    pr_i[3].a_we   = cpu_wr && sel_spr;
    pr_i[3].b_addr = {6'd0, sp_ra};
    pr_i[3].b_d    = sp_wd;
    pr_i[3].b_we   = sp_we;
    // 5-12: sprite level line caches
    for (int l = 0; l < 8; l++) begin
        pr_i[5 + l].a_addr = {8'd0, c_wa};
        pr_i[5 + l].a_d    = c_wd;
        pr_i[5 + l].a_we   = c_we && c_wl == 3'(l);
        pr_i[5 + l].b_addr = {8'd0, c_ra[l]};
    end
    // 13: mirror line buffer
    pr_i[13].a_addr = {6'd0, v[0], kx[8:0]};
    pr_i[13].a_d    = p3_on ? p3_pal : 8'd0;
    pr_i[13].a_we   = div[1:0] == 2'd3 && kx_on;
    pr_i[13].b_addr = {6'd0, ~v[0], 9'd511 - kx[8:0]};
end

// hiscore port: B000-B7FF scratch (block 0 port B), E000-E7FF fix page (block 1 port B, switched over from the video
// fetch only while the hiscore module reads / writes, CPU paused)
assign hs_data_out = hs_vram ? pr_o[1].b_q : pr_o[0].b_q;

/////////////////////////////  sound  /////////////////////////////

// 8255 #1: PA = DIS0-3 / DIR0-2 (/ O/U CONT) into the 14175 pairs (7417 buffers), latched on PB0 / PB1 / PB2 / PB3
// rising = MISSILE / TORPEDO / FIGHTER / HIT; PC = triggers / selects / /PROLOGUE / /GAME START. Latches + PC ->
// dsnd_0 / 1 / 2 (one board over three engines, each sums its share), stereo
logic [7:0] snd_b_d = 8'd0;
logic [3:0][7:0] snd_lat = '0;
always_ff @(posedge clk) begin
    snd_b_d <= ppi_b[1];
    for (int k = 0; k < 4; k++)
        if (ppi_b[1][k] && !snd_b_d[k]) snd_lat[k] <= ppi_a[1];
end
assign dsnd_0_i.src = {24'd0, ppi_c[1], snd_lat[3], snd_lat[2], snd_lat[1], snd_lat[0]};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;
wire signed [17:0] mix_l = $signed({{2{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{2{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                         + $signed({{2{dsnd_2_o.out[15]}}, dsnd_2_o.out});
wire signed [17:0] mix_r = $signed({{2{dsnd_0_o.out_r[15]}}, dsnd_0_o.out_r}) + $signed({{2{dsnd_1_o.out_r[15]}}, dsnd_1_o.out_r})
                         + $signed({{2{dsnd_2_o.out_r[15]}}, dsnd_2_o.out_r});
assign audio   = (mix_l > 18'sd32767) ? 16'sd32767 : (mix_l < -18'sd32768) ? -16'sd32768 : mix_l[15:0];
assign audio_r = (mix_r > 18'sd32767) ? 16'sd32767 : (mix_r < -18'sd32768) ? -16'sd32768 : mix_r[15:0];

endmodule
