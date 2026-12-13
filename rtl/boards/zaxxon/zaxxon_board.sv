//============================================================================
//  zaxxon_board.sv - Sega Zaxxon hardware (834-0214 IC Board A + 834-0211 IC Board B)
//  Copyright (C) 2026 Rodimus
//
//  Based on MAME zaxxon.cpp / zaxxon_v.cpp (Nicola Salmoria, Stephane Humbert, BSD-3-Clause)
//
//  clk = 48.66 MHz (X1). Pixel = clk / 8, main Z80 = 1H = clk / 16. Raster 384 x 264, visible x 0-255, y 16-239.
//  ROM banks (Shared ROM blocks): bank 0 port B = sprite gfx, port A = char gfx (0xC000); bank 1 port B = main CPU,
//  port A = bg gfx (0x5000; congo: tilemap 0x8000); bank 2 port B = tilemap (congo: bg gfx); bank 3 port B = palette
//  PROM, port A = char colour codes (0x100). RAM pool: block 0 work RAM (port B = hiscore), block 1 video RAM (port B =
//  fg fetch), block 3 sprite RAM (port B = sprite engine), block 5 sprite line buffer 2 x 256 (A = render, B = display).
//  core_byte (game-ID byte 2, by driver init): [0] zaxxonj ROM decryption (init_zaxxonj tables, decoded on read).
//  flags2 (game-ID byte 3, by machine): [0] 128 sprites (else 64), [2:1] flip-X bit (0 code bit 6, 1 code bit 7,
//  2 colour bit 7), [3] congo, [4] no bg skew, [6:5] CPU encryption (1 315-5013, 2 315-5061, 3 315-5098), [7] Sega
//  Universal Sound Board instead of the discrete 8255 board (razmataz: [6:5] = 3, ixion: [6:5] = 1).
//  USB sets (razmataz_state): host port E03C (status / data), 8035 on mcs48_0, program ROM bank 4 port B, work RAM
//  pool block 4. razmataz: dials SW00 / SW08, extra ports SW04 / SW0C, counter C80A, fg colour by tile code. ixion: dial
//  SW00, fg under the sprites, no game flip.
//============================================================================

module zaxxon_board
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,
    input  logic [15:0] dial,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] flags2,

    output chip_pool_pkg::z80sed_i_t  z80sed_0_i,
    input  chip_pool_pkg::z80sed_o_t  z80sed_0_o,
    output chip_pool_pkg::z80sed_i_t  z80sed_1_i,
    input  chip_pool_pkg::z80sed_o_t  z80sed_1_o,
    output chip_pool_pkg::mcs48_i_t   mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t   mcs48_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_0_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_1_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_1_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_1_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_1_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_2_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_2_o,
    output chip_pool_pkg::sega_decrypt_i_t sega_decrypt_0_i,
    input  chip_pool_pkg::sega_decrypt_o_t sega_decrypt_0_o,

    output logic [4:0][15:0] rom_a,
    input  logic [4:0][7:0]  rom_d,
    output logic [4:0][15:0] rom_a2,
    input  logic [4:0][7:0]  rom_d2,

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

    output ram_pool_pkg::pram_i_t [5:0] pr_i,
    input  ram_pool_pkg::pram_o_t [5:0] pr_o
);

/////////////////////////////  timing  /////////////////////////////

logic [2:0] div = 3'd0;
logic [8:0] h = 9'd0, v = 9'd0;
wire        pix_ce = div == 3'd7;
wire        cpu_ce = pix_ce & h[0] & ~pause;

always_ff @(posedge clk) begin
    div <= div + 3'd1;
    if (pix_ce) begin
        if (h == 9'd383) begin
            h <= 9'd0;
            v <= (v == 9'd263) ? 9'd0 : v + 9'd1;
        end else
            h <= h + 9'd1;
    end
end

/////////////////////////////  main CPU  /////////////////////////////

wire [15:0] ca    = z80sed_0_o.a;
wire  [7:0] dout  = z80sed_0_o.dout;
wire        mreq  = ~z80sed_0_o.mreq_n;
wire        wr    = ~z80sed_0_o.wr_n;
wire        intak = ~z80sed_0_o.m1_n & ~z80sed_0_o.iorq_n;
wire        congo = flags2[3];
wire        usb   = flags2[7];                                  // razmataz / ixion: Universal Sound Board
wire        razz  = usb && flags2[6:5] == 2'd3;
wire        ixion = usb && flags2[6:5] == 2'd1;
wire  [7:0] usb_status;
wire [11:0] usb_rom_a;
wire signed [15:0] usb_audio;
ram_pool_pkg::pram_i_t usb_pr_i;

// congo sprite custom (C030-C033): on a write of 1 to the 4th register, copies count + 1 four-byte entries from CPU
// space (entry = dest index, 4 bytes; source step 0x20) into sprite RAM while the CPU waits (undocumented chip: the driver's model)
logic        dma_busy = 1'b0;
logic [15:0] dma_a = 16'd0;
wire  [15:0] a = dma_busy ? dma_a : ca;

wire sel_rom  = congo ? !a[15] : a[15:13] <= 3'd2;                         // 0000-7FFF / 0000-5FFF
wire sel_wram = congo ? a[15:12] == 4'h8 : a[15:12] == 4'h6;               // 8000-8FFF / 6000-6FFF
wire sel_vram = congo ? a[15:13] == 3'b101 && !a[10] : a[15:13] == 3'b100; // A000-A3FF m1800 / 8000-83FF m1C00
wire sel_cram = congo && a[15:13] == 3'b101 && a[10];                      // A400-A7FF m1800
wire sel_spr  = !congo && a[15:13] == 3'b101;                              // A000-A0FF m1F00
wire sel_io   = a[15:13] == 3'b110 && (congo ? a[5:4] == 2'b00 : a[10:9] == 2'b00);
wire sel_ctl  = !congo && a[15:13] == 3'b111 && a[7:4] == 4'hF && !a[2];   // E0F0-E0F3, E0F8-E0FB m1F00
wire sel_ppi  = !congo && !usb && a[15:13] == 3'b111 && a[7:2] == 6'b001111; // E03C-E03F m1F00 (sound 8255)
wire sel_usb  = usb && a[15:13] == 3'b111 && a[7:0] == 8'h3C;               // E03C m1F00 (USB status / data)
wire sel_cnt  = razz && a == 16'hC80A;                                       // razmataz counter
wire io_sw100 = congo ? a[3] : a[8];
wire cpu_wr   = mreq && wr && !dma_busy;

logic [7:0] latch1 = 8'd0, latch2 = 8'd0;                       // zaxxon U55 / U56, congo U52 / U53 (LS259)
logic [10:0] bg_position = 11'd0;
logic [2:0] coin_status = 3'd0, coin_d = 3'd0;
logic       int_pend = 1'b0;
logic [3:0][7:0] custom = '0;
logic [7:0] soundlatch = 8'd0;
logic [7:0] ppi_pa = 8'hFF, ppi_pb = 8'hFF, ppi_pc = 8'hFF;   // zaxxon sound 8255 (mode 0 outputs, active-low triggers)

wire [7:0] sw00  = in_ports[7:0];
wire [7:0] sw01  = in_ports[15:8];
wire [7:0] sw100 = in_ports[23:16];
wire [2:0] coins = in_ports[26:24];
wire [7:0] dsw02 = in_ports[39:32];
wire [7:0] dsw03 = in_ports[47:40];

wire       inton   = congo ? latch1[7] : latch2[0];             // INTON
wire       bg_en   = congo ? latch1[5] : latch2[7];             // BEN
wire       bg_bank = congo ? latch2[3] : latch2[6];             // CREF 3
wire       fg_bank = latch2[1];                                 // CREF 1
wire       cbank   = congo & latch2[7];                         // congo CBS: top palette bit

always_ff @(posedge clk) begin
    if (reset) begin
        latch1 <= 8'd0;
        latch2 <= 8'd0;
        bg_position <= 11'd0;
        custom <= '0;
        soundlatch <= 8'd0;
        ppi_pa <= 8'hFF;                                        // 8255 ports are inputs after reset: pulled up
        ppi_pb <= 8'hFF;
        ppi_pc <= 8'hFF;
    end else if (cpu_wr) begin
        if (!congo) begin
            if (sel_ppi) case (a[1:0])
                2'd0: ppi_pa <= dout;
                2'd1: ppi_pb <= dout;
                2'd2: ppi_pc <= dout;
                default: if (dout[7]) {ppi_pa, ppi_pb, ppi_pc} <= 24'd0;   // mode set clears the output latches
                         else ppi_pc[dout[3:1]] <= dout[0];                // port C bit set / reset
            endcase
            if (sel_io && !a[8]) latch1[a[2:0]] <= dout[0];
            if (sel_ctl) begin
                latch2[{a[3], a[1:0]}] <= dout[0];
                if (a[3] && !a[1]) begin
                    if (!a[0]) bg_position[7:0]  <= dout;
                    else       bg_position[10:8] <= dout[2:0];
                end
            end
        end else if (a[15:13] == 3'b110) begin
            case (a[5:3])
                3'd3: latch1[a[2:0]] <= dout[0];
                3'd4: latch2[a[2:0]] <= dout[0];
                3'd5: if (!a[1]) begin
                          if (!a[0]) bg_position[7:0]  <= dout;
                          else       bg_position[10:8] <= dout[2:0];
                      end
                3'd6: custom[a[1:0]] <= dout;
                3'd7: soundlatch <= dout;
                default: ;
            endcase
        end
    end
    coin_d <= coins;
    for (int n = 0; n < 3; n = n + 1) begin
        if (!latch1[n])                       coin_status[n] <= 1'b0;
        else if (coins[n] && !coin_d[n])      coin_status[n] <= 1'b1;
    end
    if (pix_ce && h == 9'd383 && v == 9'd239 && inton) int_pend <= 1'b1;
    if (!inton || reset) int_pend <= 1'b0;
end

wire       game_flip = ~latch1[6] & ~ixion;                     // FLIP: low = flipped (ixion: not wired)
wire       flip      = game_flip ^ crt_flip;
wire [7:0] fm        = {8{flip}};

// razmataz / ixion dials (razmataz_dial_r, per read): count -= |delta|, bit 0 = 1 unless the dial moved left.
// in_ports for razmataz = SW04, SW0C, SW100, COIN, DSW02, DSW03 (gen_mra PORTS_BY_MACHINE).
logic [7:0] dl_prev[2], dl_cnt[2], dl_q[2];
logic [15:0] razz_cnt = 16'd0;
logic  [7:0] razz_q = 8'd0;
logic        rd_d = 1'b0;
wire         cpu_rd  = mreq && ~z80sed_0_o.rd_n && !dma_busy;
wire         rd_go   = cpu_rd && !rd_d;
wire  [1:0]  dl_n    = razz ? ((a[3:2] == 2'd2) ? 2'd1 : (a[3:0] == 4'd0) ? 2'd0 : 2'd2)   // SW08 / SW00
                           : ((a[1:0] == 2'd0) ? 2'd0 : 2'd2);                               // ixion SW00 m18FC
always_ff @(posedge clk) begin
    rd_d <= cpu_rd;
    if (reset) begin
        dl_prev[0] <= dial[7:0];  dl_cnt[0] <= 8'd0;  dl_q[0] <= 8'd1;
        dl_prev[1] <= dial[15:8]; dl_cnt[1] <= 8'd0;  dl_q[1] <= 8'd1;
        razz_cnt <= 16'd0;
    end else if (rd_go && sel_cnt) begin
        razz_q   <= razz_cnt[15:8];
        razz_cnt <= razz_cnt + 16'd1;
    end else if (rd_go && usb && sel_io && !io_sw100 && dl_n != 2'd2) begin : dl_upd
        logic [7:0] dd, nc;
        dd = (dl_n[0] ? dial[15:8] : dial[7:0]) - dl_prev[dl_n[0]];
        nc = dd[7] ? dl_cnt[dl_n[0]] + dd : dl_cnt[dl_n[0]] - dd;
        dl_prev[dl_n[0]] <= dl_n[0] ? dial[15:8] : dial[7:0];
        dl_cnt[dl_n[0]]  <= nc;
        dl_q[dl_n[0]]    <= {nc[6:0], ~dd[7]};
    end
end

logic [7:0] io_q;
always_comb begin
    if (io_sw100) io_q = {coin_status, sw100[4:0]};
    else if (razz && a[3:2] == 2'd1) io_q = sw00;               // SW04
    else if (razz && a[3:2] == 2'd2) io_q = dl_q[1];            // SW08 (P2 dial)
    else if (razz && a[3:2] == 2'd3) io_q = sw01;               // SW0C
    else case (a[1:0])
        2'd0: io_q = usb ? dl_q[0] : sw00;                      // SW00 (usb sets: P1 dial)
        2'd1: io_q = razz ? 8'hFF : sw01;
        2'd2: io_q = dsw02;
        default: io_q = dsw03;
    endcase
end

logic [7:0] mem_q;
always_comb begin
    if (sel_rom)        mem_q = rom_d[1];                       // 5000-5FFF: maincpu image (00 where a set loads nothing)
    else if (sel_cnt)   mem_q = razz_q;
    else if (sel_usb)   mem_q = usb_status;
    else if (sel_wram)  mem_q = pr_o[0].a_q;
    else if (sel_vram)  mem_q = pr_o[1].a_q;
    else if (sel_cram)  mem_q = pr_o[2].a_q;
    else if (sel_spr)   mem_q = pr_o[3].a_q;
    else if (sel_io)    mem_q = io_q;
    else                mem_q = 8'hFF;
end

// sprite DMA: 3 clocks per source byte (address -> RAM -> data), 4 sprite RAM writes per entry
logic        dma_go_d = 1'b0;
logic [15:0] dma_src;
logic  [7:0] dma_cnt, dma_dst, dma_wa, dma_wd;
logic  [2:0] dma_k;
logic  [1:0] dma_t;
logic        dma_we;
// raw CPU write (not gated by busy): WAIT stretches this write cycle past the DMA, so only its first clock starts one
wire         dma_go = mreq && wr && congo && ca[15:13] == 3'b110 && ca[5:3] == 3'd6 && ca[1:0] == 2'd3 && dout == 8'h01;
always_ff @(posedge clk) begin
    dma_go_d <= dma_go;
    dma_we   <= 1'b0;
    if (reset) dma_busy <= 1'b0;
    else if (!dma_busy) begin
        if (dma_go && !dma_go_d) begin
            dma_busy <= 1'b1;
            dma_src  <= {custom[1], custom[0]};
            dma_a    <= {custom[1], custom[0]};
            dma_cnt  <= custom[2];
            dma_k    <= 3'd0;
            dma_t    <= 2'd0;
        end
    end else begin
        dma_t <= dma_t + 2'd1;
        if (dma_t == 2'd2) begin
            dma_t <= 2'd0;
            if (dma_k == 3'd0) dma_dst <= {mem_q[5:0], 2'b00};
            else begin
                dma_wa <= dma_dst + {6'd0, dma_k[1:0] - 2'd1};
                dma_wd <= mem_q;
                dma_we <= 1'b1;
            end
            if (dma_k == 3'd4) begin
                dma_k   <= 3'd0;
                dma_src <= dma_src + 16'h0020;
                dma_a   <= dma_src + 16'h0020;
                dma_cnt <= dma_cnt - 8'd1;
                if (dma_cnt == 8'd0) dma_busy <= 1'b0;
            end else begin
                dma_k <= dma_k + 3'd1;
                dma_a <= dma_src + {13'd0, dma_k + 3'd1};
            end
        end
    end
end

// zaxxonj / zaxxonb: data and opcode XOR tables picked by address bits and source bits 5, 3, 1 (inverted when bit 7)
wire       zj_en = core_byte[0];
wire [7:0] zj_s  = rom_d[1][7] ? ~rom_d[1] : rom_d[1];
wire [2:0] zj_j  = {zj_s[5], zj_s[3], zj_s[1]};
wire [2:0] zj_ii = {a[8], a[4], a[0]};
logic [7:0] zj_x;
always_comb begin
    if (z80sed_0_o.m1_n) begin
        case ({a[0], zj_j})
            4'h0, 4'h1: zj_x = 8'h0A;   4'h2, 4'h3: zj_x = 8'h22;   4'h4, 4'h5: zj_x = 8'hAA;   4'h6, 4'h7: zj_x = 8'h82;
            4'h8: zj_x = 8'hA0;  4'h9: zj_x = 8'hAA;  4'hA: zj_x = 8'h28;  4'hB: zj_x = 8'h22;
            4'hC: zj_x = 8'hA0;  4'hD: zj_x = 8'hAA;  4'hE: zj_x = 8'h28;  default: zj_x = 8'h22;
        endcase
    end else begin
        case (zj_ii)
            3'd0, 3'd2: case (zj_j) 3'd0, 3'd1, 3'd4, 3'd5: zj_x = 8'h8A; default: zj_x = 8'h02; endcase
            3'd1, 3'd5: case (zj_j) 3'd0, 3'd1: zj_x = 8'h80; 3'd2, 3'd3: zj_x = 8'h08; 3'd4, 3'd5: zj_x = 8'hA8;
                                    default: zj_x = 8'h20; endcase
            3'd3, 3'd7: case (zj_j) 3'd0: zj_x = 8'h02; 3'd1: zj_x = 8'h08; 3'd2: zj_x = 8'h2A; 3'd3: zj_x = 8'h20;
                                    3'd4: zj_x = 8'h20; 3'd5: zj_x = 8'h2A; 3'd6: zj_x = 8'h08; default: zj_x = 8'h02; endcase
            default:    case (zj_j) 3'd0, 3'd2: zj_x = 8'h88; 3'd1, 3'd3: zj_x = 8'h0A; 3'd4, 3'd6: zj_x = 8'hAA;
                                    default: zj_x = 8'h28; endcase
        endcase
    end
end

// szaxxon / ixion 315-5013, futspy 315-5061, razmataz 315-5098 (flags2[6:5]): chips repo sega_decrypt, decoded on
// read through pool slot sega_decrypt_0 (only A15 = 0; opcode vs data table by M1). Its output is one clock behind
// mem_q; the CPU samples many clocks later.
logic [4:0] crypt_chip;
always_comb begin
    case (flags2[6:5])
        2'd1:    crypt_chip = 5'd25;                            // 315-5013
        2'd2:    crypt_chip = 5'd27;                            // 315-5061
        2'd3:    crypt_chip = 5'd9;                             // 315-5098
        default: crypt_chip = 5'd0;
    endcase
end
always_comb begin
    sega_decrypt_0_i      = '0;
    sega_decrypt_0_i.chip = crypt_chip;
    sega_decrypt_0_i.op   = ~z80sed_0_o.m1_n;
    sega_decrypt_0_i.a    = a;
    sega_decrypt_0_i.din  = mem_q;
end
wire [7:0] crypt_q = sega_decrypt_0_o.dout;

always_comb begin
    z80sed_0_i         = '0;
    z80sed_0_i.reset_n = ~reset;
    z80sed_0_i.ce      = cpu_ce;
    z80sed_0_i.wait_n  = ~dma_busy;
    z80sed_0_i.int_n   = ~int_pend;
    z80sed_0_i.nmi_n   = 1'b1;
    if (intak)              z80sed_0_i.di = 8'hFF;
    else if (sel_rom && zj_en) z80sed_0_i.di = mem_q ^ zj_x;
    else if (sel_rom && crypt_chip != 5'd0 && !dma_busy) z80sed_0_i.di = crypt_q;
    else                    z80sed_0_i.di = mem_q;
end

/////////////////////////////  foreground  /////////////////////////////

// tile fetch for the next 8 screen pixels, one step every 3 clocks of the 64-clock tile period
wire [5:0] fc = {h[2:0], div};
logic [8:0] nx, nv;
always_comb begin
    nx = h + 9'd8;
    nv = v;
    if (nx >= 9'd384) begin
        nx = nx - 9'd384;
        nv = (v == 9'd263) ? 9'd0 : v + 9'd1;
    end
end
wire [7:0] hfn = nx[7:0] ^ fm;
wire [7:0] vfn = nv[7:0] ^ fm;

logic [9:0] vram_a;
logic [7:0] col_a, code, chr_a_lo;
logic [4:0] fg_col_n, fg_col;
logic [7:0] pl0_n, pl1_n, pl0, pl1;
logic [2:0] fy;
logic       chr_hi;

always_ff @(posedge clk) begin
    case (fc)
        6'd0: begin
            vram_a <= {vfn[7:3], hfn[7:3]};
            col_a  <= {vfn[7:5], hfn[7:3]};
            fy     <= vfn[2:0];
        end
        6'd3: begin
            code     <= pr_o[1].b_q;
            fg_col_n <= congo ? pr_o[2].b_q[4:0] : {1'b0, rom_d2[3][3:0]};
            chr_hi   <= 1'b0;
        end
        6'd6: begin
            pl0_n  <= rom_d2[0];
            chr_hi <= 1'b1;
        end
        6'd8: if (razz) fg_col_n <= {1'b0, rom_d2[3][3:0]};    // razmataz: colour code PROM by tile code
        6'd9: pl1_n <= rom_d2[0];
        default: ;
    endcase
    if (pix_ce && h[2:0] == 3'd7) begin
        pl0    <= pl0_n;
        pl1    <= pl1_n;
        fg_col <= fg_col_n;
    end
end

wire [7:0] hf      = h[7:0] ^ fm;
wire [2:0] bit_i   = 3'd7 - hf[2:0];
wire [1:0] fg_pix  = {pl1[bit_i], pl0[bit_i]};
wire [8:0] fg_idx  = congo ? {cbank, 8'd0} + {1'b0, fg_bank, 7'd0} + {1'b0, fg_col, 3'd0} + {7'd0, fg_pix}
                           : {1'b0, fg_bank, fg_col[3:0], 1'b0, fg_pix};

/////////////////////////////  background  /////////////////////////////

wire        spr128  = flags2[0];
wire  [1:0] fx_sel  = flags2[2:1];
wire        noskew  = flags2[4];

// target pixel two ahead (line wrap)
logic [8:0] bx, bv;
always_comb begin
    bx = h + 9'd2;
    bv = v;
    if (bx >= 9'd384) begin
        bx = bx - 9'd384;
        bv = (v == 9'd263) ? 9'd0 : v + 9'd1;
    end
end
wire [7:0]  bvf   = bv[7:0] ^ fm;
wire [11:0] srcy  = {4'd0, bvf} - {bg_position, 1'b0};
wire [7:0]  srcx  = (bx[7:0] ^ fm) + (noskew ? 8'd0 : (8'd0 - {1'b0, bvf[7:1]}) + 8'h3F);
wire [13:0] tidx  = congo ? {1'b0, srcy[10:3], srcx[7:3]} : {srcy[11:3], srcx[7:3]};

logic [15:0] tm_a, gx_a;
logic [13:0] tidx_r;
logic  [2:0] fine_r, sx0_r, sx1_r;
logic  [7:0] tm_lo;
logic  [3:0] bcol_r, bcol1;
logic  [9:0] bcode;
logic  [7:0] gp0, gp1, gp2;
logic  [6:0] bg_next;                                           // {colour, pixel}

wire  [7:0] tm_q = congo ? rom_d2[1] : rom_d[2];
wire  [7:0] gx_q = congo ? rom_d[2]  : rom_d2[1];
wire [15:0] gx_base = congo ? 16'h0000 : 16'h6000;

always_ff @(posedge clk) begin
    case (div)
        3'd0: begin
            tidx_r <= tidx;
            fine_r <= srcy[2:0];
            sx0_r  <= srcx[2:0];
            tm_a   <= congo ? {3'b100, tidx[12:0]} : {2'b00, tidx};
            gp2    <= gx_q;
            sx1_r  <= sx0_r;
            bcol1  <= bcol_r;
        end
        3'd2: begin
            tm_lo <= tm_q;
            tm_a  <= congo ? {3'b101, tidx_r[12:0]} : {2'b01, tidx_r};
        end
        3'd4: begin
            bcode  <= {tm_q[1:0], tm_lo};
            bcol_r <= tm_q[7:4];
            gx_a   <= gx_base + {3'b000, tm_q[1:0], tm_lo, fine_r};
        end
        3'd5: gx_a <= gx_a + 16'h2000;
        3'd6: begin
            gp0  <= gx_q;
            gx_a <= gx_a + 16'h2000;
        end
        3'd7: gp1 <= gx_q;
        default: ;
    endcase
    if (div == 3'd1) bg_next <= {bcol1, gp2[3'd7 - sx1_r], gp1[3'd7 - sx1_r], gp0[3'd7 - sx1_r]};
end

/////////////////////////////  sprites  /////////////////////////////

// line engine: during line L, sprites hit by VF(L) are drawn into line buffer half (L + 1) & 1, shown on line L + 1
typedef enum logic [2:0] {SP_IDLE, SP_ATTR, SP_TEST, SP_GFX, SP_DRAW, SP_NEXT} sp_state_t;
sp_state_t   sp_st = SP_IDLE;
logic  [4:0] sp_n;                                              // sprite 31 .. 0 (offs = n * 4)
logic  [3:0] sp_k;
logic  [7:0] sp_y, sp_code, sp_col, sp_x;
logic  [7:0] sp_vf;
logic        sp_half;
logic [11:0][7:0] sp_g;                                         // {plane2 b3..b0, plane1 .., plane0 ..}
logic  [7:0] sp_ra;
logic [15:0] sp_ga;
logic  [5:0] sp_i;
logic  [8:0] lb_wa;
logic  [7:0] lb_wd;
logic        lb_we;

wire  [8:0] sp_sum  = {1'b0, sp_y} + (flip ? 9'h0EF : 9'h0F1) + 9'd1 + {1'b0, sp_vf};
wire        sp_hit  = sp_sum[7:5] == 3'b111;
// Y flip = the code bit alone: in screen flip VF counts down, so sum[4:0] already runs the sprite's rows backwards.
// A whole-sprite renderer drawing from a computed top line has to XOR the flip in; this line engine on the hardware
// sum must not, or every sprite comes out upside down in flip (Future Spy always, Zaxxon with Flip Screen).
// X keeps the XOR: the engine writes the line forward where the hardware writes it backwards in flip.
wire        sp_fy   = sp_code[7];
wire        sp_fx   = ((fx_sel == 2'd0) ? sp_code[6] : (fx_sel == 2'd1) ? sp_code[7] : sp_col[7]) ^ flip;
wire  [4:0] sp_row  = sp_sum[4:0] ^ {5{sp_fy}};
wire  [6:0] sp_cd   = spr128 ? sp_code[6:0] : {1'b0, sp_code[5:0]};
wire [15:0] sp_pl   = spr128 ? 16'h4000 : 16'h2000;
wire  [7:0] sp_sx   = flip ? ((sp_x + 8'hF0) ^ 8'hFF) - 8'd31 : sp_x + 8'hF0;
wire  [4:0] sp_c    = sp_i[4:0] ^ {5{sp_fx}};
wire  [2:0] sp_b    = 3'd7 - sp_c[2:0];
wire  [2:0] sp_pix  = {sp_g[{2'd2, sp_c[4:3]}][sp_b], sp_g[{2'd1, sp_c[4:3]}][sp_b], sp_g[{2'd0, sp_c[4:3]}][sp_b]};

always_ff @(posedge clk) begin
    lb_we <= 1'b0;
    if (pix_ce && h == 9'd383) begin                            // line start: render for the coming line
        sp_st   <= SP_ATTR;
        sp_n    <= 5'd31;
        sp_k    <= 4'd0;
        sp_vf   <= ((v == 9'd263) ? 8'd0 : v[7:0] + 8'd1) ^ fm;
        sp_half <= v[0];
    end else case (sp_st)
        SP_ATTR: begin                                          // 4 reads, data 2 clocks after the address
            sp_k <= sp_k + 4'd1;
            sp_ra <= {1'b0, sp_n, sp_k[1:0]};
            case (sp_k)
                4'd2: sp_y    <= pr_o[3].b_q;
                4'd3: sp_code <= pr_o[3].b_q;
                4'd4: sp_col  <= pr_o[3].b_q;
                4'd5: begin sp_x <= pr_o[3].b_q; sp_st <= SP_TEST; end
                default: ;
            endcase
        end
        SP_TEST: begin
            sp_k <= 4'd0;
            sp_st <= sp_hit ? SP_GFX : SP_NEXT;
        end
        SP_GFX: begin                                           // 12 reads: plane p, column byte b
            sp_k <= sp_k + 4'd1;
            sp_ga <= ((sp_k[3:2] == 2'd0) ? 16'h0000 : (sp_k[3:2] == 2'd1) ? sp_pl : {sp_pl[14:0], 1'b0})
                   + {2'b00, sp_cd, sp_row[4:3], sp_k[1:0], sp_row[2:0]};
            if (sp_k >= 4'd2) sp_g[sp_k - 4'd2] <= rom_d[0];
            if (sp_k == 4'd13) begin sp_st <= SP_DRAW; sp_i <= 6'd0; end
        end
        SP_DRAW: begin                                          // 32 pixels, pen 0 transparent
            sp_i  <= sp_i + 6'd1;
            lb_wa <= {sp_half, sp_sx + {3'd0, sp_i[4:0]}};
            lb_wd <= {sp_col[4:0], sp_pix};
            lb_we <= sp_pix != 3'd0;
            if (sp_i == 6'd31) sp_st <= SP_NEXT;
        end
        SP_NEXT: begin
            sp_k  <= 4'd0;
            sp_n  <= sp_n - 5'd1;
            sp_st <= (sp_n == 5'd0) ? SP_IDLE : SP_ATTR;
        end
        default: ;
    endcase
end

// display side: read pixel h + 1 of this line's half, then clear it
logic [8:0] dx, dv;
always_comb begin
    dx = h + 9'd1;
    dv = v;
    if (dx >= 9'd384) begin
        dx = 9'd0;
        dv = (v == 9'd263) ? 9'd0 : v + 9'd1;
    end
end
logic [8:0] lb_ra;
logic [7:0] spr_next;
always_ff @(posedge clk) begin
    if (div == 3'd0) lb_ra <= {dv[0], dx[7:0]};
    if (div == 3'd2) spr_next <= pr_o[5].b_q;
end
wire lb_clr = div == 3'd3;

/////////////////////////////  colour out  /////////////////////////////

// palette PROM read for the pixel of this period (address at div 0, data well before pix_ce)
logic [8:0] pal_a;
logic       pal_on;
always_ff @(posedge clk) if (div == 3'd0) begin
    if (ixion && spr_next[2:0] != 3'd0) begin pal_a <= {cbank, spr_next};       pal_on <= 1'b1;  end   // ixion: sprites over fg
    else if (fg_pix != 2'd0)        begin pal_a <= fg_idx;                       pal_on <= 1'b1;  end
    else if (spr_next[2:0] != 3'd0) begin pal_a <= {cbank, spr_next};            pal_on <= 1'b1;  end
    else                            begin pal_a <= {cbank, bg_bank, bg_next};    pal_on <= bg_en; end
end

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

wire hblank_n = h < 9'd256;
wire vblank_n = v >= 9'd16 && v < 9'd240;
wire [8:0] hs_at = 9'd296 + {{5{h_adj[3]}}, h_adj};
wire [8:0] vs_at = 9'd244 + {{5{v_adj[3]}}, v_adj};

always_ff @(posedge clk) begin
    ce_pix <= pix_ce;
    if (pix_ce) begin
        video_r      <= pal_on ? lv3(rom_d[3][2:0]) : 8'd0;
        video_g      <= pal_on ? lv3(rom_d[3][5:3]) : 8'd0;
        video_b      <= pal_on ? lv2(rom_d[3][7:6]) : 8'd0;
        video_hblank <= ~hblank_n;
        video_vblank <= ~vblank_n;
        video_hs     <= h >= hs_at && h < hs_at + 9'd32;
        video_vs     <= v >= vs_at && v < vs_at + 9'd4;
    end
end

/////////////////////////////  pool ports  /////////////////////////////

always_comb begin
    rom_a  = '0;
    rom_a2 = '0;
    rom_a[0]  = sp_ga;
    rom_a[1]  = {1'b0, a[14:0]};
    rom_a2[1] = congo ? tm_a : gx_a;
    rom_a[2]  = congo ? gx_a : tm_a;
    rom_a2[0] = {4'hC, chr_hi, code, fy};
    rom_a2[3] = {7'd0, 1'b1, (razz && fc >= 6'd4) ? code : col_a};
    rom_a[4]  = {4'd0, usb_rom_a};
    rom_a[3]  = {7'd0, pal_a};
    rom_a2[2] = congo ? {3'b011, sa[12:0]} : 16'd0;
end

always_comb begin
    pr_i = '0;
    pr_i[0].a_addr = {4'd0, a[11:0]};
    pr_i[0].a_d    = dout;
    pr_i[0].a_we   = cpu_wr & sel_wram;
    pr_i[0].b_addr = {4'd0, hs_address[11:0]};
    pr_i[0].b_d    = hs_data_in;
    pr_i[0].b_we   = hs_write;
    pr_i[1].a_addr = {6'd0, a[9:0]};
    pr_i[1].a_d    = dout;
    pr_i[1].a_we   = cpu_wr & sel_vram;
    pr_i[1].b_addr = {6'd0, vram_a};
    pr_i[2].a_addr = {6'd0, a[9:0]};
    pr_i[2].a_d    = dout;
    pr_i[2].a_we   = cpu_wr & sel_cram;
    pr_i[2].b_addr = {6'd0, vram_a};
    pr_i[3].a_addr = {8'd0, dma_busy ? dma_wa : a[7:0]};
    pr_i[3].a_d    = dma_busy ? dma_wd : dout;
    pr_i[3].a_we   = dma_busy ? dma_we : cpu_wr & sel_spr;
    pr_i[4].a_addr = {5'd0, sa[10:0]};
    pr_i[4].a_d    = z80sed_1_o.dout;
    pr_i[4].a_we   = s_mreq & s_wr & s_sel_ram;
    if (usb) pr_i[4] = usb_pr_i;
    pr_i[3].b_addr = {8'd0, 1'b0, sp_ra[6:0]};
    pr_i[5].a_addr = {7'd0, lb_wa};
    pr_i[5].a_d    = lb_wd;
    pr_i[5].a_we   = lb_we;
    pr_i[5].b_addr = {7'd0, lb_ra};
    pr_i[5].b_d    = 8'd0;
    pr_i[5].b_we   = lb_clr;
end

assign hs_data_out = pr_o[0].b_q;
/////////////////////////////  Universal Sound Board (razmataz, ixion)  /////////////////////////////

logic       usb_wr_d = 1'b0;
always_ff @(posedge clk) usb_wr_d <= cpu_wr & sel_usb;

sega_usb_rom #(.CLK_HZ(48_660_000)) usbsnd
(
    .clk(clk), .reset(reset | ~usb),
    .mcs48_i(mcs48_0_i), .mcs48_o(mcs48_0_o), .work_pr_i(usb_pr_i), .work_pr_o(pr_o[4]),
    .rom_a(usb_rom_a), .rom_d(rom_d[4]),
    .data_wr(cpu_wr & sel_usb & ~usb_wr_d), .din(dout), .status(usb_status),
    .audio(usb_audio)
);

/////////////////////////////  congo sound board  /////////////////////////////

// Z80 at 4 MHz (z80sed_1), SN76489A at 4 MHz (sn76489_0) and 1 MHz (sn76489_1); 8255 port A = sound latch; IRQ at
// 4 MHz / 16384. 4 MHz from 48.66 MHz by a phase accumulator (average exact, +-1 clock jitter).
logic [16:0] snd_acc = 17'd0;
logic        ce4 = 1'b0, ce1 = 1'b0;
logic  [1:0] ce1_div = 2'd0;
always_ff @(posedge clk) begin
    ce4 <= 1'b0;
    ce1 <= 1'b0;
    if (snd_acc + 17'd4000 >= 17'd48660) begin
        snd_acc <= snd_acc + 17'd4000 - 17'd48660;
        ce4     <= 1'b1;
        ce1_div <= ce1_div + 2'd1;
        ce1     <= ce1_div == 2'd3;
    end else
        snd_acc <= snd_acc + 17'd4000;
end

wire [15:0] sa        = z80sed_1_o.a;
wire        s_mreq    = ~z80sed_1_o.mreq_n;
wire        s_wr      = ~z80sed_1_o.wr_n;
wire        s_intak   = ~z80sed_1_o.m1_n & ~z80sed_1_o.iorq_n;
wire        s_sel_rom = sa[15:13] == 3'b000;                    // 0000-1FFF
wire        s_sel_ram = sa[15:13] == 3'b010;                    // 4000-47FF m1800
wire        s_sel_sn1 = sa[15:13] == 3'b011;                    // 6000 m1FFF
wire        s_sel_ppi = sa[15:13] == 3'b100;                    // 8000-8003 m1FFC
wire        s_sel_sn2 = sa[15:13] == 3'b101;                    // A000 m1FFF

logic [13:0] s_irq_cnt = 14'd0;
logic        s_irq = 1'b0;
logic  [7:0] ppi_b = 8'd0, ppi_c = 8'd0;
always_ff @(posedge clk) begin
    if (reset || !congo) begin
        s_irq_cnt <= 14'd0;
        s_irq     <= 1'b0;
        ppi_b     <= 8'd0;
        ppi_c     <= 8'd0;
    end else begin
        if (ce4) begin
            s_irq_cnt <= s_irq_cnt + 14'd1;
            if (s_irq_cnt == 14'h3FFF) s_irq <= 1'b1;
        end
        if (s_intak) s_irq <= 1'b0;
        if (s_mreq && s_wr && s_sel_ppi) begin
            if (sa[1:0] == 2'd1) ppi_b <= z80sed_1_o.dout;
            if (sa[1:0] == 2'd2) ppi_c <= z80sed_1_o.dout;
        end
    end
end

always_comb begin
    z80sed_1_i         = '0;
    z80sed_1_i.reset_n = ~reset & congo;
    z80sed_1_i.ce      = ce4 & ~pause;
    z80sed_1_i.wait_n  = 1'b1;
    z80sed_1_i.int_n   = ~s_irq;
    z80sed_1_i.nmi_n   = 1'b1;
    if (s_intak)                         z80sed_1_i.di = 8'hFF;
    else if (s_sel_rom)                  z80sed_1_i.di = rom_d2[2];
    else if (s_sel_ram)                  z80sed_1_i.di = pr_o[4].a_q;
    else if (s_sel_ppi && sa[1:0] == 0)  z80sed_1_i.di = soundlatch;
    else                                 z80sed_1_i.di = 8'hFF;
end

always_comb begin
    sn76489_0_i      = '0;
    sn76489_0_i.rst  = reset | ~congo;
    sn76489_0_i.ce   = ce4;
    sn76489_0_i.cs_n = ~(s_mreq & s_wr & s_sel_sn1);
    sn76489_0_i.wr_n = ~(s_mreq & s_wr & s_sel_sn1);
    sn76489_0_i.din  = z80sed_1_o.dout;
    sn76489_1_i      = '0;
    sn76489_1_i.rst  = reset | ~congo;
    sn76489_1_i.ce   = ce1;
    sn76489_1_i.cs_n = ~(s_mreq & s_wr & s_sel_sn2);
    sn76489_1_i.wr_n = ~(s_mreq & s_wr & s_sel_sn2);
    sn76489_1_i.din  = z80sed_1_o.dout;
end

// discrete sounds on dsnd_0 / dsnd_1 / dsnd_2 (one board split over three engines): sources 0-2 = zaxxon 8255
// PA / PB / PC, congo: sound 8255 PB / PC
assign dsnd_0_i.src = congo ? {48'd0, ppi_c, ppi_b} : {40'd0, ppi_pc, ppi_pb, ppi_pa};
assign dsnd_1_i.src = dsnd_0_i.src;
assign dsnd_2_i.src = dsnd_0_i.src;
wire [11:0] sn_sum = {1'b0, sn76489_0_o.sound} + {1'b0, sn76489_1_o.sound};
wire signed [17:0] mix = (congo ? $signed({3'b000, sn_sum[10:0], 4'd0}) : 18'sd0)
                       + (usb ? $signed({usb_audio, 2'b00}) : 18'sd0)       // x4 as SegaG80 (USB_GAIN_LOG2 2)
                       + $signed({{2{dsnd_0_o.out[15]}}, dsnd_0_o.out}) + $signed({{2{dsnd_1_o.out[15]}}, dsnd_1_o.out})
                       + $signed({{2{dsnd_2_o.out[15]}}, dsnd_2_o.out});
assign audio = (mix > 18'sd32767) ? 16'sd32767 : (mix < -18'sd32768) ? -16'sd32768 : mix[15:0];

endmodule
