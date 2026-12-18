`default_nettype none

// Reconfigurable convolution accelerator core, level 1 of the chip
// (docs/architecture_plan.md sections 1, 6, 7; docs/chip_io_plan.md section 4).
//
//   host ports -> IFMAP / WEIGHT SRAM (written only while busy = 0)
//   start      -> conv_ctrl runs every tile of the layer:
//                 ifmap_feeder / weight_feeder -> pe_array (8x8, output stationary)
//   drain      -> output stream, one INT32 per cycle, no backpressure
//
// Output stream: out_data is one result when out_valid = 1, in the order
//   for pt, for ot (channel tile), for pixel 8*pt+7 down to 8*pt (< OH*OW),
//   for lane 0..L-1: y[pixel][8*ot + lane]   (pixel = oy * OW + ox)
// out_last marks the final result of the layer; done is high in the same cycle.
module conv_acc_core (
    input  wire         clk,
    input  wire         rst_n,
    // layer configuration (sampled with start)
    input  wire [1:0]   cfg_mode,          // 0 STD, 1 DW, 2 PW
    input  wire [4:0]   cfg_h,
    input  wire [4:0]   cfg_w,
    input  wire [5:0]   cfg_cin,
    input  wire [5:0]   cfg_cout,
    input  wire         cfg_pad,
    input  wire         start,
    output wire         busy,
    output wire         done,
    // host SRAM write ports (ignored while busy)
    input  wire         host_ifmap_we,
    input  wire [9:0]   host_ifmap_addr,
    input  wire [63:0]  host_ifmap_wdata,
    input  wire         host_weight_we,
    input  wire [10:0]  host_weight_addr,
    input  wire [63:0]  host_weight_wdata,
    // output stream
    output wire         out_valid,
    output reg  [31:0]  out_data,
    output wire         out_last
);
    // ---------------------------------------------------------------- controller
    wire       lc_k3, lc_dw, lc_pad;
    wire [4:0] lc_h, lc_w, lc_oh, lc_ow;
    wire [1:0] lc_cg_last;
    wire [7:0] lc_ch_mask;
    wire       layer_start, tile_start, tile_new_pt;
    wire [1:0] tile_cg;
    wire       issue_valid, issue_last;
    wire       drain;
    wire [2:0] out_lane;

    conv_ctrl u_ctrl (
        .clk          (clk),
        .rst_n        (rst_n),
        .cfg_mode     (cfg_mode),
        .cfg_h        (cfg_h),
        .cfg_w        (cfg_w),
        .cfg_cin      (cfg_cin),
        .cfg_cout     (cfg_cout),
        .cfg_pad      (cfg_pad),
        .start        (start),
        .busy         (busy),
        .done         (done),
        .lc_k3        (lc_k3),
        .lc_dw        (lc_dw),
        .lc_pad       (lc_pad),
        .lc_h         (lc_h),
        .lc_w         (lc_w),
        .lc_oh        (lc_oh),
        .lc_ow        (lc_ow),
        .lc_cg_last   (lc_cg_last),
        .lc_ch_mask   (lc_ch_mask),
        .layer_start  (layer_start),
        .tile_start   (tile_start),
        .tile_new_pt  (tile_new_pt),
        .tile_cg      (tile_cg),
        .issue_last   (issue_last),
        .drain        (drain),
        .out_lane     (out_lane),
        .out_valid    (out_valid),
        .out_last     (out_last)
    );

    // ---------------------------------------------------------------- IFMAP path
    wire        ifm_feed_ceb;
    wire [9:0]  ifm_feed_addr;
    wire [63:0] ifm_q;
    wire [63:0] ifmap_left;
    wire [7:0]  first_left;

    ifmap_feeder u_ifmap_feeder (
        .clk          (clk),
        .rst_n        (rst_n),
        .cfg_k3       (lc_k3),
        .cfg_dw       (lc_dw),
        .cfg_pad      (lc_pad),
        .cfg_h        (lc_h),
        .cfg_w        (lc_w),
        .cfg_oh       (lc_oh),
        .cfg_ow       (lc_ow),
        .cfg_cg_last  (lc_cg_last),
        .cfg_last_mask(lc_ch_mask),
        .layer_start  (layer_start),
        .tile_start   (tile_start),
        .tile_new_pt  (tile_new_pt),
        .tile_cg      (tile_cg),
        .issue_valid  (issue_valid),
        .issue_last   (issue_last),
        .sram_ceb     (ifm_feed_ceb),
        .sram_addr    (ifm_feed_addr),
        .sram_q       (ifm_q),
        .ifmap_left   (ifmap_left),
        .first_left   (first_left)
    );

    // The host owns the port while idle, the feeder while busy.
    // 64 x 1024 = 2 x 2 macros of 512 x 45 (docs/architecture_plan.md 9.1.1).
    sram_sp_wrapper #(
        .WIDTH           (64),
        .DEPTH           (1024),
        .ADDR_WIDTH      (10),
        .MACRO_WORDS     (512),
        .MACRO_BITS      (45),
        .MACRO_ADDR_WIDTH(9)
    ) u_ifmap_sram (
        .clk (clk),
        .ceb (busy ? ifm_feed_ceb  : ~host_ifmap_we),
        .web (busy ? 1'b1          : ~host_ifmap_we),
        .addr(busy ? ifm_feed_addr : host_ifmap_addr),
        .d   (host_ifmap_wdata),
        .q   (ifm_q)
    );

    // ---------------------------------------------------------------- WEIGHT path
    wire        wgt_feed_ceb;
    wire [10:0] wgt_feed_addr;
    wire [63:0] wgt_q;
    wire [63:0] weight_top;

    weight_feeder u_weight_feeder (
        .clk        (clk),
        .rst_n      (rst_n),
        .cfg_dw     (lc_dw),
        .tile_start (tile_start),
        .tile_new_pt(tile_new_pt),
        .step_valid (issue_valid),
        .sram_ceb   (wgt_feed_ceb),
        .sram_addr  (wgt_feed_addr),
        .sram_q     (wgt_q),
        .weight_top (weight_top)
    );

    // 64 x 1152 = 2 x 2 macros of 512 x 45 (words 0..1023)
    //           + 1 macro of 128 x 64 (words 1024..1151)
    sram_sp_wrapper #(
        .WIDTH           (64),
        .DEPTH           (1152),
        .ADDR_WIDTH      (11),
        .MACRO_WORDS     (512),
        .MACRO_BITS      (45),
        .MACRO_ADDR_WIDTH(9),
        .TAIL_WORDS      (128),
        .TAIL_BITS       (64),
        .TAIL_ADDR_WIDTH (7)
    ) u_weight_sram (
        .clk (clk),
        .ceb (busy ? wgt_feed_ceb  : ~host_weight_we),
        .web (busy ? 1'b1          : ~host_weight_we),
        .addr(busy ? wgt_feed_addr : host_weight_addr),
        .d   (host_weight_wdata),
        .q   (wgt_q)
    );

    // ---------------------------------------------------------------- PE array
    wire [255:0] acc_bottom;

    pe_array #(
        .N         (8),
        .DATA_WIDTH(8),
        .ACC_WIDTH (32)
    ) u_pe_array (
        .clk       (clk),
        .rst_n     (rst_n),
        .ifmap_left(ifmap_left),
        .first_left(first_left),
        .weight_top(weight_top),
        .drain     (drain),
        .acc_bottom(acc_bottom)
    );

    // ---------------------------------------------------------------- output (PISO)
    // 8:1 lane select of the bottom row, registered (no reset: qualified by
    // out_valid, which conv_ctrl registers in the same cycle).
    always @(posedge clk) begin
        out_data <= acc_bottom[out_lane*32 +: 32];
    end
endmodule

`default_nettype wire
