//============================================================================
//  sega82_dispatcher - Sega82 shared pools and board select
//  Copyright (C) 2026 Rodimus
//
//  Variant byte (MRA index 1, byte 0): 0 test card, 1 zaxxon, 2 turbo, 3 stactics, 4 monacogp.
//============================================================================

module sega82_dispatcher
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    input  logic  [7:0] variant,
    input  logic  [7:0] core_byte,
    input  logic  [7:0] game_flags2,
    output logic        ce_pix,

    input  logic [47:0] in_ports,
    input  logic [15:0] dial,            // {P2, P1} IPT_DIAL positions (ctl_dial_mame): razmataz, ixion; turbo / monacogp {pedal, wheel}

    output logic        spr_req,         // off-chip ROM (DDR3, ddr_rom row port): turbo family sprite levels
    output logic [24:0] spr_addr,
    input  logic [63:0] spr_q,
    input  logic        spr_rdy,

    input  logic [24:0] ioctl_addr,
    input  logic  [7:0] ioctl_dout,
    input  logic        ioctl_wr0,
    input  logic        ioctl_wr1,
    input  logic        ioctl_wr5,       // discrete sound programs (dsnd_0 at 0, dsnd_1 at 8 KB, dsnd_2 at 16 KB)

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

    output logic signed [15:0] audio_l,
    output logic signed [15:0] audio_r,

    input  logic [15:0] hs_address,
    input  logic  [7:0] hs_data_in,
    output logic  [7:0] hs_data_out,
    input  logic        hs_write,
    input  logic        hs_access          // the hiscore module is reading / writing game RAM (CPU paused)
);

wire is_tc  = variant == 8'd0;
wire is_zax = variant == 8'd1;
wire is_trb = variant == 8'd2;
wire is_stx = variant == 8'd3;
wire is_mgp = variant == 8'd4;
wire is_br  = variant == 8'd5;
wire is_sr  = variant == 8'd6;

/////////////////////////////  Shared CPU / sound chip pool  /////////////////////////////

// z80sed_0: main Z80 (t80sv_T80sed, WAIT_n used): zaxxon (every set), turbo (turbo, subroc3d, buckrog)
chip_pool_pkg::z80sed_i_t z80sed_0_i;
chip_pool_pkg::z80sed_o_t z80sed_0_o;
t80sv_z80sed z80sed_0 (.clk(clk), .i(z80sed_0_i), .o(z80sed_0_o));

// z80sed_1: second Z80: zaxxon congo / tiptop sound CPU, turbo buckrog sub CPU
chip_pool_pkg::z80sed_i_t z80sed_1_i;
chip_pool_pkg::z80sed_o_t z80sed_1_o;
t80sv_z80sed z80sed_1 (.clk(clk), .i(z80sed_1_i), .o(z80sed_1_o));

// mcs48_0: 8035 (64 B internal RAM): zaxxon razmataz / ixion Universal Sound Board
chip_pool_pkg::mcs48_i_t mcs48_0_i;
chip_pool_pkg::mcs48_o_t mcs48_0_o;
t48sv_mcs48_pool #(.RAM_AW(6)) mcs48_0 (.clk(clk), .i(mcs48_0_i), .o(mcs48_0_o));

// t8080se_0: 8080A: stactics
chip_pool_pkg::t8080se_i_t t8080se_0_i;
chip_pool_pkg::t8080se_o_t t8080se_0_o;
logic [15:0] t8080se_0_a;
logic  [7:0] t8080se_0_dout;
logic        t8080se_0_wr_n, t8080se_0_sync, t8080se_0_dbin, t8080se_0_inte, t8080se_0_vait, t8080se_0_hlda;
t80sv_T8080se t8080se_0
(
    .RESET_n(t8080se_0_i.reset_n), .CLK(clk), .CLKEN(t8080se_0_i.clken), .READY(t8080se_0_i.ready),
    .HOLD(t8080se_0_i.hold), .INT(t8080se_0_i.intr), .INTE(t8080se_0_inte), .DBIN(t8080se_0_dbin),
    .SYNC(t8080se_0_sync), .VAIT(t8080se_0_vait), .HLDA(t8080se_0_hlda), .WR_n(t8080se_0_wr_n),
    .A(t8080se_0_a), .DI(t8080se_0_i.di), .DO(t8080se_0_dout)
);
assign t8080se_0_o.a    = t8080se_0_a;
assign t8080se_0_o.dout = t8080se_0_dout;
assign t8080se_0_o.wr_n = t8080se_0_wr_n;
assign t8080se_0_o.sync = t8080se_0_sync;
assign t8080se_0_o.dbin = t8080se_0_dbin;
assign t8080se_0_o.inte = t8080se_0_inte;
assign t8080se_0_o.vait = t8080se_0_vait;
assign t8080se_0_o.hlda = t8080se_0_hlda;

// sn76489_0 / sn76489_1: SN76489A (sn76489sv VARIANT 1): zaxxon congo / tiptop sound board (4 MHz and 1 MHz)
chip_pool_pkg::sn76489_i_t sn76489_0_i, sn76489_1_i;
chip_pool_pkg::sn76489_o_t sn76489_0_o, sn76489_1_o;
logic signed [10:0] sn76489_0_sound, sn76489_1_sound;
logic               sn76489_0_ready, sn76489_1_ready;
sn76489sv #(.VARIANT(1)) sn76489_0
(
    .rst(sn76489_0_i.rst), .clk(clk), .ce(sn76489_0_i.ce), .wr_n(sn76489_0_i.wr_n), .cs_n(sn76489_0_i.cs_n),
    .din(sn76489_0_i.din), .sound(sn76489_0_sound), .ready(sn76489_0_ready)
);
sn76489sv #(.VARIANT(1)) sn76489_1
(
    .rst(sn76489_1_i.rst), .clk(clk), .ce(sn76489_1_i.ce), .wr_n(sn76489_1_i.wr_n), .cs_n(sn76489_1_i.cs_n),
    .din(sn76489_1_i.din), .sound(sn76489_1_sound), .ready(sn76489_1_ready)
);
assign sn76489_0_o.sound = sn76489_0_sound;
assign sn76489_0_o.ready = sn76489_0_ready;
assign sn76489_1_o.sound = sn76489_1_sound;
assign sn76489_1_o.ready = sn76489_1_ready;

// sn76477_0: SN76477 (part values as per-sample steps): reserved for the stactics sound board IC13, which is modelled in
// dsnd_2 instead (its output feeds a dsnd MB4391); held in reset
chip_pool_pkg::sn76477_i_t sn76477_0_i;
chip_pool_pkg::sn76477_o_t sn76477_0_o;
logic [31:0] sn76477_0_vout;
sn76477 sn76477_0
(
    .clk(clk), .reset(sn76477_0_i.reset), .step(sn76477_0_i.step), .enable(sn76477_0_i.enable),
    .vco_sel(sn76477_0_i.vco_sel), .mixer(sn76477_0_i.mixer), .env(sn76477_0_i.env), .vco_v(sn76477_0_i.vco_v),
    .os_c(sn76477_0_i.os_c), .os_d(sn76477_0_i.os_d), .slf_c(sn76477_0_i.slf_c), .slf_d(sn76477_0_i.slf_d),
    .vco_c(sn76477_0_i.vco_c), .vco_d(sn76477_0_i.vco_d), .nf_c(sn76477_0_i.nf_c), .nf_d(sn76477_0_i.nf_d),
    .ad_c(sn76477_0_i.ad_c), .ad_d(sn76477_0_i.ad_d), .noise_f(sn76477_0_i.noise_f), .fs(sn76477_0_i.fs),
    .vout(sn76477_0_vout)
);
assign sn76477_0_o.vout = sn76477_0_vout;

// sega_decrypt_0: Sega 315-xxxx security CPU decryption (one clocked M10K table): zaxxon szaxxon / ixion (315-5013),
// futspy (315-5061), razmataz (315-5098); turbo buckrog / zoom909 (315-5014)
chip_pool_pkg::sega_decrypt_i_t sega_decrypt_0_i;
chip_pool_pkg::sega_decrypt_o_t sega_decrypt_0_o;
sega_decrypt sega_decrypt_0
(
    .clk(clk), .chip(sega_decrypt_0_i.chip), .op(sega_decrypt_0_i.op), .a(sega_decrypt_0_i.a),
    .din(sega_decrypt_0_i.din), .dout(sega_decrypt_0_o.dout)
);

// i8279_0: Intel 8279 keyboard / display interface: turbo family (score / timer LEDs, DIP switch 1 scan)
chip_pool_pkg::i8279_i_t i8279_0_i;
chip_pool_pkg::i8279_o_t i8279_0_o;
i8279 i8279_0
(
    .clk(clk), .reset(i8279_0_i.reset), .ce(i8279_0_i.ce), .cs(i8279_0_i.cs), .a0(i8279_0_i.a0), .rd(i8279_0_i.rd),
    .wr(i8279_0_i.wr), .din(i8279_0_i.din), .dout(i8279_0_o.dout), .rl(i8279_0_i.rl), .shift(i8279_0_i.shift),
    .ctrl(i8279_0_i.ctrl), .sl(i8279_0_o.sl), .disp(i8279_0_o.disp), .irq(i8279_0_o.irq),
    .disp_a(i8279_0_i.disp_a), .disp_q(i8279_0_o.disp_q)
);

// dsnd_0 / dsnd_1 / dsnd_2: discrete sound engines (programs = MRA index 5, engine n at n x 8 KB; TICK 1014:
// 47.99 kHz at 48.66 MHz, 39.38 kHz at the turbo clock set 39.936 MHz): zaxxon (all three), congo drums, turbo (all
// three, stereo), buckrog (all three, mono), subroc3d (all three, stereo), stactics
// (all three, mono; 45.76 kHz at its 46.40544 MHz set). An engine plays only once its own program slot was
// written (ds_on).
chip_pool_pkg::dsnd_i_t dsnd_0_i, dsnd_1_i, dsnd_2_i;
chip_pool_pkg::dsnd_o_t dsnd_0_o, dsnd_1_o, dsnd_2_o;
logic signed [15:0] dsnd_0_out, dsnd_0_out_r, dsnd_1_out, dsnd_1_out_r, dsnd_2_out, dsnd_2_out_r;
logic               dsnd_0_sample, dsnd_1_sample, dsnd_2_sample;
logic         [2:0] ds_on = 3'b000;
always_ff @(posedge clk) begin
    if (ioctl_wr5 && ioctl_addr[14:13] != 2'd3) ds_on[ioctl_addr[14:13]] <= 1'b1;
    else if (ioctl_wr1)                         ds_on <= 3'b000;
end
// Trigger stretch: the game CPUs pulse the 74123 / 4538 one-shot triggers low for 3-5 us (zaxxon CANNON, S-EXP,
// M-EXP, SHOT; congo GORILLA), but an engine reads its sources once per 20.8 us sample, so most pulses were never seen
// (a 74123 catches any edge). A low seen during one sample period is held through the whole next one, so every read
// in that period sees it (each engine's own sample strobe; sources are read after it). Longer levels pass unchanged.
logic [2:0][63:0] ds_raw, ds_src, ds_pend = '0, ds_hold = '0;
wire  [2:0]       ds_tick = {dsnd_2_sample, dsnd_1_sample, dsnd_0_sample};
assign ds_raw = {dsnd_2_i.src, dsnd_1_i.src, dsnd_0_i.src};
always_ff @(posedge clk) begin
    for (int n = 0; n < 3; n++) begin
        if (ds_tick[n]) begin
            ds_hold[n] <= ds_pend[n] | ~ds_raw[n];
            ds_pend[n] <= '0;
        end else
            ds_pend[n] <= ds_pend[n] | ~ds_raw[n];
    end
end
assign ds_src = ds_raw & ~ds_hold;
dsnd_engine #(.TICK(1014)) dsnd_0
(
    .clk(clk), .reset(reset), .pause(pause),
    .prog_wr(ioctl_wr5 && ioctl_addr[14:13] == 2'd0), .prog_addr(ioctl_addr[12:0]), .prog_data(ioctl_dout),
    .src(ds_src[0]), .out(dsnd_0_out), .out_r(dsnd_0_out_r), .sample(dsnd_0_sample)
);
assign dsnd_0_o.out    = ds_on[0] ? dsnd_0_out : 16'sd0;
assign dsnd_0_o.out_r  = ds_on[0] ? dsnd_0_out_r : 16'sd0;
assign dsnd_0_o.sample = dsnd_0_sample;
dsnd_engine #(.TICK(1014)) dsnd_1
(
    .clk(clk), .reset(reset), .pause(pause),
    .prog_wr(ioctl_wr5 && ioctl_addr[14:13] == 2'd1), .prog_addr(ioctl_addr[12:0]), .prog_data(ioctl_dout),
    .src(ds_src[1]), .out(dsnd_1_out), .out_r(dsnd_1_out_r), .sample(dsnd_1_sample)
);
assign dsnd_1_o.out    = ds_on[1] ? dsnd_1_out : 16'sd0;
assign dsnd_1_o.out_r  = ds_on[1] ? dsnd_1_out_r : 16'sd0;
assign dsnd_1_o.sample = dsnd_1_sample;
dsnd_engine #(.TICK(1014)) dsnd_2
(
    .clk(clk), .reset(reset), .pause(pause),
    .prog_wr(ioctl_wr5 && ioctl_addr[14:13] == 2'd2), .prog_addr(ioctl_addr[12:0]), .prog_data(ioctl_dout),
    .src(ds_src[2]), .out(dsnd_2_out), .out_r(dsnd_2_out_r), .sample(dsnd_2_sample)
);
assign dsnd_2_o.out    = ds_on[2] ? dsnd_2_out : 16'sd0;
assign dsnd_2_o.out_r  = ds_on[2] ? dsnd_2_out_r : 16'sd0;
assign dsnd_2_o.sample = dsnd_2_sample;

/////////////////////////////  Shared ROM blocks  /////////////////////////////

//   bank  index 0           size  chunks      zaxxon, szaxxon, futspy   congo, tiptop              turbo family (BRAM part)        stactics        monacogp
//   0     0x00000-0x0CFFF   52K   32K 16K 4K  00000 gfx_spr             00000 gfx_spr              00000 subcpu / unkproms          0C000 beam      00000 roms
//                                             0C000 gfx_tx              0C000 gfx_tx               0C000 fgtiles
//   1     0x10000-0x1BFFF   48K   32K 16K     10000 maincpu             10000 maincpu              10000 maincpu                    10000 maincpu   -
//                                             16000 gfx_bg              18000 tilemap_dat          16000 road / 18000 bgcolor
//   2     0x20000-0x27FFF   32K   32K         20000 tilemap_dat         20000 gfx_bg               20000 proms                      20000 proms     -
//                                                                       26000 audiocpu
//   3     0x28000-0x283FF    1K   1K          28000 proms               28000 proms                -                                -               -
//   4     0x29000-0x29FFF    4K   4K          29000 usbcpu (razmataz, ixion: USB 8035 program, ROM_PARALLEL)
//   5-13  0x20000-0x20FFF  PROM blocks, one per turbo PROM at its own offset of the proms region (each read every pixel
//         or sub-pixel): 5 PR-1114 20000 (32), 6 PR-1115 20020 (32), 7 PR-1116 20040 (32), 8 PR-1117 20060 (32),
//         9 PR-1118 20100 (256), 10 PR-1119 20200 (512), 11 PR-1121 20600 (512), 12 PR-1122 20800 (1K), 13 PR-1123 20C00 (1K)
//   14-26 0x00000-0x04FFF  PROM blocks, one per Monaco GP PROM read every pixel at its own 1K slot of the roms region:
//         14 PR-125 00000, 15 PR-126 00400, 16 PR-131 00800, 17 PR-132 01C00, 18 PR-140 02800, 19 PR-141 02C00,
//         20 PR-138 03000, 21 PR-139 03400, 22 PR-133 03800, 23 PR-136 03C00, 24 PR-135 04000, 25 PR-134 04400,
//         26 PR-137 04800 (512 each; the car PROMs PR-127-130 and PR-38 / PR-39 are read through bank 0)
//   DDR3  0x40000-                            -                         -                          sprites (ROM_OFFCHIP)            -               -
//   bank port B = rom_a[b] / rom_d[b]; port A = rom_a2[b] / rom_d2[b] (ioctl load while reset, board read after); bank-relative, data one clock later
localparam int ROM_BANKS  = 27;
localparam int ROM_CHUNKS = 30;
localparam int ROM_AWMAX  = 16;

function automatic int ck_bank(input int n);
    case (n)
        0, 1, 2: ck_bank = 0;
        3, 4:    ck_bank = 1;
        5:       ck_bank = 2;
        6:       ck_bank = 3;
        7:       ck_bank = 4;
        default: ck_bank = n - 3;                               // 8-29: PROM blocks 5-26
    endcase
endfunction

function automatic int ck_aw(input int n);
    case (n)
        0, 3, 5: ck_aw = 15;
        1, 4:    ck_aw = 14;
        2, 7:    ck_aw = 12;
        8, 9, 10, 11: ck_aw = 5;
        12:      ck_aw = 8;
        13, 14:  ck_aw = 9;
        15, 16:  ck_aw = 10;
        default: ck_aw = 9;                                     // 17-29: Monaco GP PROMs (512 each)
    endcase
endfunction

function automatic logic [24:0] ck_base(input int n);
    case (n)
        0:       ck_base = 25'h00000;
        1:       ck_base = 25'h08000;
        2:       ck_base = 25'h0C000;
        3:       ck_base = 25'h10000;
        4:       ck_base = 25'h18000;
        5:       ck_base = 25'h20000;
        6:       ck_base = 25'h28000;
        7:       ck_base = 25'h29000;
        8:       ck_base = 25'h20000;
        9:       ck_base = 25'h20020;
        10:      ck_base = 25'h20040;
        11:      ck_base = 25'h20060;
        12:      ck_base = 25'h20100;
        13:      ck_base = 25'h20200;
        14:      ck_base = 25'h20600;
        15:      ck_base = 25'h20800;
        16:      ck_base = 25'h20C00;
        17:      ck_base = 25'h00000;                           // PR-125
        18:      ck_base = 25'h00400;                           // PR-126
        19:      ck_base = 25'h00800;                           // PR-131
        20:      ck_base = 25'h01C00;                           // PR-132
        21:      ck_base = 25'h02800;                           // PR-140
        22:      ck_base = 25'h02C00;                           // PR-141
        23:      ck_base = 25'h03000;                           // PR-138
        24:      ck_base = 25'h03400;                           // PR-139
        25:      ck_base = 25'h03800;                           // PR-133
        26:      ck_base = 25'h03C00;                           // PR-136
        27:      ck_base = 25'h04000;                           // PR-135
        28:      ck_base = 25'h04400;                           // PR-134
        default: ck_base = 25'h04800;                           // PR-137
    endcase
endfunction

function automatic logic [24:0] bank_base(input int b);
    case (b)
        0:       bank_base = 25'h00000;
        1:       bank_base = 25'h10000;
        2:       bank_base = 25'h20000;
        3:       bank_base = 25'h28000;
        4:       bank_base = 25'h29000;
        default: bank_base = ck_base(b + 3);                    // PROM blocks: one chunk each
    endcase
endfunction

logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] rom_a, rom_a2;
logic [ROM_BANKS-1:0][7:0]           rom_d, rom_d2;
logic [ROM_CHUNKS-1:0][7:0]          ck_g, ck_g2;

genvar cn;
generate
    for (cn = 0; cn < ROM_CHUNKS; cn = cn + 1) begin : rck
        localparam int          AW   = ck_aw(cn);
        localparam int          BK   = ck_bank(cn);
        localparam logic [24:0] BASE = ck_base(cn);
        localparam logic [24:0] OFF  = ck_base(cn) - bank_base(ck_bank(cn));
        wire [ROM_AWMAX-1:0] ra  = rom_a[BK];
        wire [ROM_AWMAX-1:0] ra2 = rom_a2[BK];
        wire          we  = ioctl_wr0 && (ioctl_addr[24:AW] == BASE[24:AW]);
        wire [AW-1:0] aa  = reset ? ioctl_addr[AW-1:0] : ra2[AW-1:0];
        wire    [7:0] q, q2;
        logic         s_q = 1'b0, s2_q = 1'b0;
        always_ff @(posedge clk) begin
            s_q  <= ra[ROM_AWMAX-1:AW]  == OFF[ROM_AWMAX-1:AW];
            s2_q <= ra2[ROM_AWMAX-1:AW] == OFF[ROM_AWMAX-1:AW];
        end
        dpram_dc #(.widthad_a(AW)) rom
        (
            .clock_a(clk), .address_a(aa), .data_a(ioctl_dout), .wren_a(we), .q_a(q2),
            .clock_b(clk), .address_b(ra[AW-1:0]), .data_b(8'd0), .wren_b(1'b0), .q_b(q)
        );
        assign ck_g[cn]  = s_q  ? q  : 8'd0;
        assign ck_g2[cn] = s2_q ? q2 : 8'd0;
    end
endgenerate

assign rom_d[0]  = ck_g[0]  | ck_g[1]  | ck_g[2];
assign rom_d[1]  = ck_g[3]  | ck_g[4];
assign rom_d[2]  = ck_g[5];
assign rom_d[3]  = ck_g[6];
assign rom_d[4]  = ck_g[7];
generate for (cn = 8; cn < ROM_CHUNKS; cn = cn + 1) begin : rprom
    assign rom_d[cn - 3]  = ck_g[cn];
    assign rom_d2[cn - 3] = ck_g2[cn];
end endgenerate
assign rom_d2[0] = ck_g2[0] | ck_g2[1] | ck_g2[2];
assign rom_d2[1] = ck_g2[3] | ck_g2[4];
assign rom_d2[2] = ck_g2[5];
assign rom_d2[3] = ck_g2[6];
assign rom_d2[4] = ck_g2[7];

/////////////////////////////  Shared RAM pool  /////////////////////////////

//   block   size   zaxxon                         turbo                                stactics
//   0       4K     work RAM (congo 8000-8FFF)     work / scratch RAM 2K                work RAM 256 B
//                  port B = hiscore
//   1       4K     video RAM 1K                   video (fix page) RAM 2K              video RAM page B 4K
//   2       4K     congo colour RAM 1K            sprite position RAM 1K               video RAM page D 4K
//   3       4K     sprite RAM 256 B               sprite RAM 256 B / 1K                video RAM page E 4K
//   4       4K     congo sound RAM 2K / USB 1K    buckrog sub CPU RAM 2K               video RAM page F 4K
//   5       512    sprite line buffer 2 x 256     sprite level 0 line cache 2 x 128    -
//   6-12    256    -                              sprite level 1-7 line caches 2 x 128 -
//   13      8K     -                              buckrog star bitmap 224 x 256 x 1 (bit-packed, 7K)   subroc3d mirror line buffer
//   stactics: 13 = the sound board's MN3005 delay line (2048 x 16 bit, port A).
//   subroc3d: 0 scratch 2K, 1 fix page 2K, 2 sprite position 1K, 3 sprite RAM 1K, 5-12 as turbo, 13 line buffer (2 x 512).
//   buckrog: 0 scratch 2K, 1 fix page 2K, 2 sprite position 1K, 3 sprite RAM 1K, 4 sub CPU RAM 2K, 5-12 as turbo, 13.
//   monacogp: block 0 = score table (256 x 4 BCD digits, the score board's 5101 RAMs).
localparam int RAM_BLOCKS = 14;                                 // zaxxon / monacogp use 0-5, stactics 0-4 + 13, turbo 0-12, buckrog 0-13

ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] pool_i;
ram_pool_pkg::pram_o_t [RAM_BLOCKS-1:0] pool_o;

function automatic int ram_aw(input int n);
    ram_aw = (n == 13) ? 13 : (n == 5) ? 9 : (n > 5) ? 8 : 12;
endfunction

genvar pn;
generate
    for (pn = 0; pn < RAM_BLOCKS; pn = pn + 1) begin : rpool
        localparam int AW = ram_aw(pn);
        dpram_dc #(.widthad_a(AW)) ram
        (
            .clock_a(clk), .address_a(pool_i[pn].a_addr[AW-1:0]), .data_a(pool_i[pn].a_d), .wren_a(pool_i[pn].a_we),
            .q_a(pool_o[pn].a_q),
            .clock_b(clk), .address_b(pool_i[pn].b_addr[AW-1:0]), .data_b(pool_i[pn].b_d), .wren_b(pool_i[pn].b_we),
            .q_b(pool_o[pn].b_q)
        );
    end
endgenerate

/////////////////////////////  Boards  /////////////////////////////

logic        tc_ce, tc_hs, tc_vs, tc_hb, tc_vb;
logic  [7:0] tc_r, tc_g, tc_b, tc_hs_d;
logic signed [15:0] tc_audio;
logic [11:0] tc_rom_a12;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] tc_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] tc_rom_a, tc_rom_a2;

testcard_board testcard
(
    .clk(clk),
    .reset(reset | ~is_tc),
    .pause(pause),
    .ce_pix(tc_ce),
    .in_ports(in_ports),
    .rom_a(tc_rom_a12),
    .rom_d(rom_d[0]),
    .crt_flip(crt_flip),
    .h_adj(h_adj),
    .v_adj(v_adj),
    .video_r(tc_r),
    .video_g(tc_g),
    .video_b(tc_b),
    .video_hs(tc_hs),
    .video_vs(tc_vs),
    .video_hblank(tc_hb),
    .video_vblank(tc_vb),
    .audio(tc_audio),
    .hs_address(hs_address),
    .hs_data_in(hs_data_in),
    .hs_data_out(tc_hs_d),
    .hs_write(hs_write),
    .pr_i(tc_pr_i[0:0]),
    .pr_o(pool_o[0:0])
);

assign tc_pr_i[RAM_BLOCKS-1:1] = '0;
always_comb begin
    tc_rom_a = '0;
    tc_rom_a[0] = {4'hC, tc_rom_a12};
end
assign tc_rom_a2 = '0;

// zaxxon board (variant 1): z80sed_0, z80sed_1, mcs48_0, sn76489_0, sn76489_1, dsnd_0, dsnd_1, dsnd_2, sega_decrypt_0
chip_pool_pkg::z80sed_i_t  zax_z80sed_0_i, zax_z80sed_1_i;
chip_pool_pkg::sega_decrypt_i_t zax_sega_decrypt_0_i;
chip_pool_pkg::mcs48_i_t   zax_mcs48_0_i;
chip_pool_pkg::sn76489_i_t zax_sn76489_0_i, zax_sn76489_1_i;
chip_pool_pkg::dsnd_i_t    zax_dsnd_0_i, zax_dsnd_1_i, zax_dsnd_2_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] zax_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] zax_rom_a, zax_rom_a2;
logic        zax_ce, zax_hs, zax_vs, zax_hb, zax_vb;
logic  [7:0] zax_r, zax_g, zax_b, zax_hs_d;
logic signed [15:0] zax_audio;

zaxxon_board zaxxon
(
    .clk(clk), .reset(reset | ~is_zax), .pause(pause), .ce_pix(zax_ce), .in_ports(in_ports), .dial(dial),
    .core_byte(core_byte), .flags2(game_flags2),
    .z80sed_0_i(zax_z80sed_0_i), .z80sed_0_o(z80sed_0_o), .z80sed_1_i(zax_z80sed_1_i), .z80sed_1_o(z80sed_1_o),
    .mcs48_0_i(zax_mcs48_0_i), .mcs48_0_o(mcs48_0_o),
    .sn76489_0_i(zax_sn76489_0_i), .sn76489_0_o(sn76489_0_o), .sn76489_1_i(zax_sn76489_1_i), .sn76489_1_o(sn76489_1_o),
    .dsnd_0_i(zax_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(zax_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(zax_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .sega_decrypt_0_i(zax_sega_decrypt_0_i), .sega_decrypt_0_o(sega_decrypt_0_o),
    .rom_a(zax_rom_a[4:0]), .rom_d(rom_d[4:0]), .rom_a2(zax_rom_a2[4:0]), .rom_d2(rom_d2[4:0]),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(zax_r), .video_g(zax_g), .video_b(zax_b), .video_hs(zax_hs), .video_vs(zax_vs),
    .video_hblank(zax_hb), .video_vblank(zax_vb), .audio(zax_audio),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(zax_hs_d), .hs_write(hs_write),
    .pr_i(zax_pr_i[5:0]), .pr_o(pool_o[5:0])
);

// turbo board (variant 2): z80sed_0, z80sed_1, dsnd_0, dsnd_1, dsnd_2
chip_pool_pkg::z80sed_i_t  trb_z80sed_0_i, trb_z80sed_1_i;
chip_pool_pkg::dsnd_i_t    trb_dsnd_0_i, trb_dsnd_1_i, trb_dsnd_2_i;
logic        trb_spr_req, br_spr_req, sr_spr_req;
logic [24:0] trb_spr_addr, br_spr_addr, sr_spr_addr;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] trb_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] trb_rom_a, trb_rom_a2;
logic        trb_ce, trb_hs, trb_vs, trb_hb, trb_vb;
logic  [7:0] trb_r, trb_g, trb_b, trb_hs_d;
logic signed [15:0] trb_audio, trb_audio_r;

assign zax_rom_a[ROM_BANKS-1:5]  = '0;
assign zax_rom_a2[ROM_BANKS-1:5] = '0;
assign stx_rom_a[ROM_BANKS-1:5]  = '0;
assign stx_rom_a2[ROM_BANKS-1:5] = '0;
chip_pool_pkg::i8279_i_t trb_i8279_0_i;
turbo_board turbo
(
    .clk(clk), .reset(reset | ~is_trb), .pause(pause), .ce_pix(trb_ce), .in_ports(in_ports), .dial(dial),
    .core_byte(core_byte),
    .z80sed_0_i(trb_z80sed_0_i), .z80sed_0_o(z80sed_0_o), .i8279_0_i(trb_i8279_0_i), .i8279_0_o(i8279_0_o),
    .dsnd_0_i(trb_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(trb_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(trb_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .rom_a(trb_rom_a[13:0]), .rom_d(rom_d[13:0]), .rom_a2(trb_rom_a2[13:0]), .rom_d2(rom_d2[13:0]),
    .spr_req(trb_spr_req), .spr_addr(trb_spr_addr), .spr_q(spr_q), .spr_rdy(spr_rdy),
    .h_adj(h_adj), .v_adj(v_adj),
    .video_r(trb_r), .video_g(trb_g), .video_b(trb_b), .video_hs(trb_hs), .video_vs(trb_vs),
    .video_hblank(trb_hb), .video_vblank(trb_vb), .audio(trb_audio), .audio_r(trb_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(trb_hs_d), .hs_write(hs_write), .hs_access(hs_access),
    .pr_i(trb_pr_i[12:0]), .pr_o(pool_o[12:0])
);
assign trb_z80sed_1_i = '0;
assign trb_pr_i[RAM_BLOCKS-1:13] = '0;
assign trb_rom_a[ROM_BANKS-1:14]  = '0;
assign trb_rom_a2[ROM_BANKS-1:14] = '0;
assign spr_req  = (is_trb & trb_spr_req) | (is_br & br_spr_req) | (is_sr & sr_spr_req);
assign spr_addr = is_br ? br_spr_addr : is_sr ? sr_spr_addr : trb_spr_addr;

// buckrog board (variant 5, turbo clock set): z80sed_0, z80sed_1, sega_decrypt_0 (buckrog / zoom909 315-5014)
chip_pool_pkg::z80sed_i_t       br_z80sed_0_i, br_z80sed_1_i;
chip_pool_pkg::i8279_i_t        br_i8279_0_i;
chip_pool_pkg::sega_decrypt_i_t br_sega_decrypt_0_i;
chip_pool_pkg::dsnd_i_t         br_dsnd_0_i, br_dsnd_1_i, br_dsnd_2_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] br_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] br_rom_a, br_rom_a2;
logic        br_ce, br_hs, br_vs, br_hb, br_vb;
logic  [7:0] br_r, br_g, br_b, br_hs_d;
logic signed [15:0] br_audio;
buckrog_board buckrog
(
    .clk(clk), .reset(reset | ~is_br), .pause(pause), .ce_pix(br_ce), .in_ports(in_ports), .dial(dial),
    .flags2(game_flags2),
    .z80sed_0_i(br_z80sed_0_i), .z80sed_0_o(z80sed_0_o), .z80sed_1_i(br_z80sed_1_i), .z80sed_1_o(z80sed_1_o),
    .i8279_0_i(br_i8279_0_i), .i8279_0_o(i8279_0_o),
    .sega_decrypt_0_i(br_sega_decrypt_0_i), .sega_decrypt_0_o(sega_decrypt_0_o),
    .dsnd_0_i(br_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(br_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(br_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .rom_a(br_rom_a[13:0]), .rom_d(rom_d[13:0]), .rom_a2(br_rom_a2[13:0]), .rom_d2(rom_d2[13:0]),
    .spr_req(br_spr_req), .spr_addr(br_spr_addr), .spr_q(spr_q), .spr_rdy(spr_rdy),
    .h_adj(h_adj), .v_adj(v_adj),
    .video_r(br_r), .video_g(br_g), .video_b(br_b), .video_hs(br_hs), .video_vs(br_vs),
    .video_hblank(br_hb), .video_vblank(br_vb), .audio(br_audio),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(br_hs_d), .hs_write(hs_write), .hs_access(hs_access),
    .pr_i(br_pr_i[13:0]), .pr_o(pool_o[13:0])
);
assign br_rom_a[ROM_BANKS-1:14]  = '0;
assign br_rom_a2[ROM_BANKS-1:14] = '0;

// subroc3d board (variant 6, turbo clock set): z80sed_0, i8279_0, dsnd_0-2
chip_pool_pkg::z80sed_i_t       sr_z80sed_0_i;
chip_pool_pkg::i8279_i_t        sr_i8279_0_i;
chip_pool_pkg::dsnd_i_t         sr_dsnd_0_i, sr_dsnd_1_i, sr_dsnd_2_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] sr_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] sr_rom_a, sr_rom_a2;
logic        sr_ce, sr_hs, sr_vs, sr_hb, sr_vb;
logic  [7:0] sr_r, sr_g, sr_b, sr_hs_d;
logic signed [15:0] sr_audio, sr_audio_r;
subroc_board subroc
(
    .clk(clk), .reset(reset | ~is_sr), .pause(pause), .ce_pix(sr_ce), .in_ports(in_ports),
    .z80sed_0_i(sr_z80sed_0_i), .z80sed_0_o(z80sed_0_o), .i8279_0_i(sr_i8279_0_i), .i8279_0_o(i8279_0_o),
    .dsnd_0_i(sr_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(sr_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(sr_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .rom_a(sr_rom_a[13:0]), .rom_d(rom_d[13:0]), .rom_a2(sr_rom_a2[13:0]), .rom_d2(rom_d2[13:0]),
    .spr_req(sr_spr_req), .spr_addr(sr_spr_addr), .spr_q(spr_q), .spr_rdy(spr_rdy),
    .h_adj(h_adj), .v_adj(v_adj),
    .video_r(sr_r), .video_g(sr_g), .video_b(sr_b), .video_hs(sr_hs), .video_vs(sr_vs),
    .video_hblank(sr_hb), .video_vblank(sr_vb), .audio(sr_audio), .audio_r(sr_audio_r),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(sr_hs_d), .hs_write(hs_write), .hs_access(hs_access),
    .pr_i(sr_pr_i[13:0]), .pr_o(pool_o[13:0])
);
assign sr_rom_a[ROM_BANKS-1:14]  = '0;
assign sr_rom_a2[ROM_BANKS-1:14] = '0;

// stactics board (variant 3): t8080se_0, sn76477_0 (held in reset: IC13 is in dsnd_2), dsnd_0-2; RAM blocks 0-4 + 13
chip_pool_pkg::t8080se_i_t stx_t8080se_0_i;
chip_pool_pkg::sn76477_i_t stx_sn76477_0_i;
chip_pool_pkg::dsnd_i_t    stx_dsnd_0_i, stx_dsnd_1_i, stx_dsnd_2_i;
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] stx_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] stx_rom_a, stx_rom_a2;
logic        stx_ce, stx_hs, stx_vs, stx_hb, stx_vb;
logic  [7:0] stx_r, stx_g, stx_b, stx_hs_d;
logic signed [15:0] stx_audio;

stactics_board stactics
(
    .clk(clk), .reset(reset | ~is_stx), .pause(pause), .ce_pix(stx_ce), .in_ports(in_ports),
    .t8080se_0_i(stx_t8080se_0_i), .t8080se_0_o(t8080se_0_o), .sn76477_0_i(stx_sn76477_0_i),
    .dsnd_0_i(stx_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(stx_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(stx_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .rom_a(stx_rom_a[4:0]), .rom_d(rom_d[4:0]), .rom_a2(stx_rom_a2[4:0]),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(stx_r), .video_g(stx_g), .video_b(stx_b), .video_hs(stx_hs), .video_vs(stx_vs),
    .video_hblank(stx_hb), .video_vblank(stx_vb), .audio(stx_audio),
    .hs_address(hs_address), .hs_data_in(hs_data_in), .hs_data_out(stx_hs_d), .hs_write(hs_write), .hs_access(hs_access),
    .pr_i(stx_pr_i[13:0]), .pr_o(pool_o[13:0])
);

// monacogp board (variant 4): TTL board, no pooled chip; ROM blocks 0 and 14-26, RAM pool block 0 (score table)
ram_pool_pkg::pram_i_t [RAM_BLOCKS-1:0] mgp_pr_i;
logic [ROM_BANKS-1:0][ROM_AWMAX-1:0] mgp_rom_a, mgp_rom_a2;
logic        mgp_ce, mgp_hs, mgp_vs, mgp_hb, mgp_vb;
logic  [7:0] mgp_r, mgp_g, mgp_b;
logic signed [15:0] mgp_audio;
chip_pool_pkg::dsnd_i_t    mgp_dsnd_0_i, mgp_dsnd_1_i, mgp_dsnd_2_i;

logic mgp_reset = 1'b1;                                         // registered board reset
always_ff @(posedge clk) mgp_reset <= reset | ~is_mgp;

monacogp_board monacogp
(
    .clk(clk), .reset(mgp_reset), .pause(pause), .ce_pix(mgp_ce), .in_ports(in_ports), .dial(dial),
    .rom_a(mgp_rom_a), .rom_d(rom_d), .rom_a2(mgp_rom_a2), .rom_d2(rom_d2),
    .crt_flip(crt_flip), .h_adj(h_adj), .v_adj(v_adj),
    .video_r(mgp_r), .video_g(mgp_g), .video_b(mgp_b), .video_hs(mgp_hs), .video_vs(mgp_vs),
    .video_hblank(mgp_hb), .video_vblank(mgp_vb), .audio(mgp_audio),
    .dsnd_0_i(mgp_dsnd_0_i), .dsnd_0_o(dsnd_0_o), .dsnd_1_i(mgp_dsnd_1_i), .dsnd_1_o(dsnd_1_o),
    .dsnd_2_i(mgp_dsnd_2_i), .dsnd_2_o(dsnd_2_o),
    .pr_i(mgp_pr_i[5:0]), .pr_o(pool_o[5:0])
);

assign z80sed_0_i  = is_zax ? zax_z80sed_0_i : is_trb ? trb_z80sed_0_i : is_br ? br_z80sed_0_i : is_sr ? sr_z80sed_0_i : '0;
assign z80sed_1_i  = is_zax ? zax_z80sed_1_i : is_trb ? trb_z80sed_1_i : is_br ? br_z80sed_1_i : '0;
assign mcs48_0_i   = is_zax ? zax_mcs48_0_i : '0;
assign t8080se_0_i = is_stx ? stx_t8080se_0_i : '0;
assign sn76489_0_i = is_zax ? zax_sn76489_0_i : '0;
assign sn76489_1_i = is_zax ? zax_sn76489_1_i : '0;
assign dsnd_0_i    = is_zax ? zax_dsnd_0_i : is_trb ? trb_dsnd_0_i : is_br ? br_dsnd_0_i : is_sr ? sr_dsnd_0_i : is_stx ? stx_dsnd_0_i : is_mgp ? mgp_dsnd_0_i : '0;
assign dsnd_1_i    = is_zax ? zax_dsnd_1_i : is_trb ? trb_dsnd_1_i : is_br ? br_dsnd_1_i : is_sr ? sr_dsnd_1_i : is_stx ? stx_dsnd_1_i : is_mgp ? mgp_dsnd_1_i : '0;
assign dsnd_2_i    = is_zax ? zax_dsnd_2_i : is_trb ? trb_dsnd_2_i : is_br ? br_dsnd_2_i : is_sr ? sr_dsnd_2_i : is_stx ? stx_dsnd_2_i : is_mgp ? mgp_dsnd_2_i : '0;
assign sega_decrypt_0_i = is_zax ? zax_sega_decrypt_0_i : is_br ? br_sega_decrypt_0_i : '0;
always_comb begin
    i8279_0_i       = '0;
    i8279_0_i.reset = 1'b1;
    if (is_trb) i8279_0_i = trb_i8279_0_i;
    if (is_br)  i8279_0_i = br_i8279_0_i;
    if (is_sr)  i8279_0_i = sr_i8279_0_i;
end
always_comb begin
    sn76477_0_i       = '0;
    sn76477_0_i.reset = 1'b1;
    if (is_stx) sn76477_0_i = stx_sn76477_0_i;
end

assign rom_a  = is_tc ? tc_rom_a  : is_zax ? zax_rom_a  : is_trb ? trb_rom_a  : is_stx ? stx_rom_a  : is_mgp ? mgp_rom_a  : is_br ? br_rom_a  : is_sr ? sr_rom_a  : '0;
assign rom_a2 = is_tc ? tc_rom_a2 : is_zax ? zax_rom_a2 : is_trb ? trb_rom_a2 : is_stx ? stx_rom_a2 : is_mgp ? mgp_rom_a2 : is_br ? br_rom_a2 : is_sr ? sr_rom_a2 : '0;
assign zax_pr_i[RAM_BLOCKS-1:6] = '0;
assign mgp_pr_i[RAM_BLOCKS-1:6] = '0;
assign pool_i = is_tc ? tc_pr_i   : is_zax ? zax_pr_i   : is_trb ? trb_pr_i   : is_stx ? stx_pr_i   : is_mgp ? mgp_pr_i : is_br ? br_pr_i : is_sr ? sr_pr_i : '0;

assign ce_pix       = is_tc ? tc_ce    : is_zax ? zax_ce    : is_trb ? trb_ce    : is_stx ? stx_ce    : is_mgp ? mgp_ce    : is_br ? br_ce : is_sr ? sr_ce : 1'b0;
assign video_r      = is_tc ? tc_r     : is_zax ? zax_r     : is_trb ? trb_r     : is_stx ? stx_r     : is_mgp ? mgp_r     : is_br ? br_r  : is_sr ? sr_r  : 8'd0;
assign video_g      = is_tc ? tc_g     : is_zax ? zax_g     : is_trb ? trb_g     : is_stx ? stx_g     : is_mgp ? mgp_g     : is_br ? br_g  : is_sr ? sr_g  : 8'd0;
assign video_b      = is_tc ? tc_b     : is_zax ? zax_b     : is_trb ? trb_b     : is_stx ? stx_b     : is_mgp ? mgp_b     : is_br ? br_b  : is_sr ? sr_b  : 8'd0;
assign video_hs     = is_tc ? tc_hs    : is_zax ? zax_hs    : is_trb ? trb_hs    : is_stx ? stx_hs    : is_mgp ? mgp_hs    : is_br ? br_hs : is_sr ? sr_hs : 1'b0;
assign video_vs     = is_tc ? tc_vs    : is_zax ? zax_vs    : is_trb ? trb_vs    : is_stx ? stx_vs    : is_mgp ? mgp_vs    : is_br ? br_vs : is_sr ? sr_vs : 1'b0;
assign video_hblank = is_tc ? tc_hb    : is_zax ? zax_hb    : is_trb ? trb_hb    : is_stx ? stx_hb    : is_mgp ? mgp_hb    : is_br ? br_hb : is_sr ? sr_hb : 1'b1;
assign video_vblank = is_tc ? tc_vb    : is_zax ? zax_vb    : is_trb ? trb_vb    : is_stx ? stx_vb    : is_mgp ? mgp_vb    : is_br ? br_vb : is_sr ? sr_vb : 1'b1;
assign audio_l      = is_tc ? tc_audio : is_zax ? zax_audio : is_trb ? trb_audio : is_stx ? stx_audio : is_mgp ? mgp_audio : is_br ? br_audio : is_sr ? sr_audio : 16'sd0;
assign audio_r      = is_trb ? trb_audio_r : is_sr ? sr_audio_r : audio_l;
assign hs_data_out  = is_tc ? tc_hs_d  : is_zax ? zax_hs_d  : is_trb ? trb_hs_d  : is_stx ? stx_hs_d  : is_br ? br_hs_d : is_sr ? sr_hs_d : 8'd0;

endmodule
