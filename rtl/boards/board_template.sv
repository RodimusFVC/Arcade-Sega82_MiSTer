//============================================================================
//  board_template.sv - Sega82 board template (NOT in files.qip, never compiled).
//  Copyright (C) 2026 Rodimus
//
//  Boards never instantiate a CPU, sound chip, ROM store or board RAM. Drive the pool ports. Copy this file to start a board.
//  Pools: rtl/sega82_dispatcher.sv (chip_pool_pkg slots, Shared ROM blocks, Shared RAM pool rpool).
//  Boards go in rtl/boards/<board>/; replace the board's tie-off in the dispatcher.
//  Keep only the chip slots the board uses (zaxxon: z80sed_0/1, mcs48_0, sn76489_0/1, dsnd_0/1/2, sega_decrypt_0;
//  turbo: z80sed_0/1, sega_decrypt_0; stactics: t8080se_0, sn76477_0; monacogp: none). Idle value of an unused slot = '0 (resets asserted).
//  rom_a[b] / rom_d[b] = ROM bank b port B; rom_a2[b] / rom_d2[b] = port A (readable once reset is low); bank-relative, data one clock later.
//  pr_i[n] / pr_o[n] = RAM pool block n (block 0 port B is the hiscore's while the board shares it).
//  CRT Flip is mandatory: crt_flip mirrors the picture 180 degrees inside the board (HDMI follows).
//============================================================================

module board_template
(
    input  logic        clk,
    input  logic        reset,
    input  logic        pause,
    output logic        ce_pix,

    input  logic [47:0] in_ports,

    output chip_pool_pkg::z80sed_i_t  z80sed_0_i,
    input  chip_pool_pkg::z80sed_o_t  z80sed_0_o,
    output chip_pool_pkg::z80sed_i_t  z80sed_1_i,
    input  chip_pool_pkg::z80sed_o_t  z80sed_1_o,
    output chip_pool_pkg::mcs48_i_t   mcs48_0_i,
    input  chip_pool_pkg::mcs48_o_t   mcs48_0_o,
    output chip_pool_pkg::t8080se_i_t t8080se_0_i,
    input  chip_pool_pkg::t8080se_o_t t8080se_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_0_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_0_o,
    output chip_pool_pkg::sn76489_i_t sn76489_1_i,
    input  chip_pool_pkg::sn76489_o_t sn76489_1_o,
    output chip_pool_pkg::sn76477_i_t sn76477_0_i,
    input  chip_pool_pkg::sn76477_o_t sn76477_0_o,
    output chip_pool_pkg::dsnd_i_t    dsnd_0_i,
    input  chip_pool_pkg::dsnd_o_t    dsnd_0_o,
    output chip_pool_pkg::sega_decrypt_i_t sega_decrypt_0_i,
    input  chip_pool_pkg::sega_decrypt_o_t sega_decrypt_0_o,

    output logic [3:0][15:0] rom_a,
    input  logic [3:0][7:0]  rom_d,
    output logic [3:0][15:0] rom_a2,
    input  logic [3:0][7:0]  rom_d2,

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

assign ce_pix       = 1'b0;
assign z80sed_0_i   = '0;
assign z80sed_1_i   = '0;
assign mcs48_0_i    = '0;
assign t8080se_0_i  = '0;
assign sn76489_0_i  = '0;
assign sn76489_1_i  = '0;
always_comb begin
    sn76477_0_i       = '0;
    sn76477_0_i.reset = 1'b1;
end
assign rom_a        = '0;
assign rom_a2       = '0;
assign video_r      = 8'd0;
assign video_g      = 8'd0;
assign video_b      = 8'd0;
assign video_hs     = 1'b0;
assign video_vs     = 1'b0;
assign video_hblank = 1'b1;
assign video_vblank = 1'b1;
assign audio        = 16'sd0;
assign hs_data_out  = 8'd0;
assign pr_i         = '0;

endmodule
