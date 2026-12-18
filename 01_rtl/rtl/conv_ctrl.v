`default_nettype none

// Layer controller (docs/architecture_plan.md section 7,
// docs/chip_io_plan.md section 4: paced drain, option A).
//
// * start (while idle) latches the configuration and derives the static
//   values used by the feeders; busy stays high until the done pulse.
// * Tile loop: pixel tiles (pt) outer, channel tiles (ot = cot, or cg for DW)
//   inner. The feeders sequence the reduction of a tile by themselves; the
//   controller only issues tile_start and waits for ifmap_feeder.issue_last.
// * Per tile (T0 = tile_start cycle, pc = cycles after issue_last at T0+RED):
//     pc 17 : the last step updates PE(7,7) (T0 + 4 + RED-1 + 14); from the
//             next cycle on the bottom row holds final results
//   then the drain phase (state S_DRAIN), rows d = 0..7 (array row 7 - d,
//   pixel 8*pt + 7 - d) one after the other:
//     valid row   (pixel < OH*OW): lanes 0..L-1 are put out one per cycle
//                 (out_lane selects the lane); drain is high in the cycle of
//                 lane L-1 and shifts the array down by one row
//     invalid row : one cycle with drain high, no output
//   L = valid lanes of the channel tile (8, or (Cout-1) mod 8 + 1 for the last
//   one; Cin for DW). While the array waits it holds its results by itself:
//   the feeders stream zero operands between tiles (acc <= acc + 0).
//   The cycle after the last drain starts the next tile (its first step
//   reaches PE(0,0) four cycles later) or ends the layer with done.
//   A tile takes RED + 18 + N_drain cycles, N_drain = valid rows * L +
//   invalid rows; a layer takes the sum over the tiles + 1 cycles from start
//   to done.
// * Output: out_valid / out_last are registered; conv_acc_core registers
//   acc_bottom lane out_lane in the same cycle, so the value appears together
//   with out_valid. Order: pt, ot, row 7..0 (pixel descending), lane 0..L-1.
module conv_ctrl (
    input  wire       clk,
    input  wire       rst_n,
    // layer configuration, sampled with start
    input  wire [1:0] cfg_mode,       // 0 STD, 1 DW, 2 PW
    input  wire [4:0] cfg_h,          // 1..16
    input  wire [4:0] cfg_w,          // 1..16
    input  wire [5:0] cfg_cin,        // 1..32
    input  wire [5:0] cfg_cout,       // 1..32 (ignored for DW)
    input  wire       cfg_pad,        // 0 / 1 (0 for PW)
    input  wire       start,
    output reg        busy,
    output reg        done,
    // static values for the feeders
    output reg        lc_k3,
    output reg        lc_dw,
    output reg        lc_pad,
    output reg  [4:0] lc_h,
    output reg  [4:0] lc_w,
    output reg  [4:0] lc_oh,
    output reg  [4:0] lc_ow,
    output reg  [1:0] lc_cg_last,
    output reg  [7:0] lc_ch_mask,
    // tile control
    output reg        layer_start,
    output reg        tile_start,
    output reg        tile_new_pt,
    output reg  [1:0] tile_cg,
    input  wire       issue_last,
    // array drain and output stream control
    output reg        drain,
    output reg  [2:0] out_lane,       // lane of acc_bottom to register this cycle
    output reg        out_valid,
    output reg        out_last
);
    localparam [1:0] S_IDLE  = 2'd0;
    localparam [1:0] S_FEED  = 2'd1;
    localparam [1:0] S_POST  = 2'd2;
    localparam [1:0] S_DRAIN = 2'd3;

    // ---------------------------------------------------------------- configuration
    wire       k3_n   = (cfg_mode != 2'd2);
    wire       dw_n   = (cfg_mode == 2'd1);
    wire [5:0] cin_m1 = cfg_cin - 6'd1;
    wire [5:0] ocn    = dw_n ? cfg_cin : cfg_cout;
    wire [5:0] ocn_m1 = ocn - 6'd1;

    reg  [1:0] ot_last;       // number of channel tiles - 1
    reg  [2:0] oc_lane_last;  // last valid lane of the last channel tile
    reg  [8:0] num_pix;       // OH * OW

    always @(posedge clk) begin
        if (start && !busy) begin
            lc_k3      <= k3_n;
            lc_dw      <= dw_n;
            lc_pad     <= cfg_pad;
            lc_h       <= cfg_h;
            lc_w       <= cfg_w;
            lc_oh      <= cfg_h + {3'd0, cfg_pad, 1'b0} - {3'd0, k3_n, 1'b0};
            lc_ow      <= cfg_w + {3'd0, cfg_pad, 1'b0} - {3'd0, k3_n, 1'b0};
            lc_cg_last <= cin_m1[4:3];
            lc_ch_mask <= (cfg_cin[2:0] == 3'd0) ? 8'hFF : ((8'h01 << cfg_cin[2:0]) - 8'h01);
            ot_last      <= ocn_m1[4:3];
            oc_lane_last <= ocn_m1[2:0];
        end
    end

    // Only needed from the first drain on, so one register stage after the
    // latched OH / OW is enough (no multiplier on any address path).
    always @(posedge clk) begin
        num_pix <= lc_oh * lc_ow;
    end

    // ---------------------------------------------------------------- tile loop
    reg  [1:0] state;
    reg  [4:0] pc;
    reg  [4:0] pt;
    reg  [1:0] ot;
    reg  [2:0] row;           // drain row d (array row 7 - d)

    wire       ot_end    = (ot == ot_last);
    wire [5:0] pt_inc    = {1'b0, pt} + 6'd1;
    wire       pt_end    = ({pt_inc, 3'b000} >= num_pix);
    wire       last_tile = ot_end & pt_end;
    wire [1:0] ot_next   = ot_end ? 2'd0 : ot + 2'd1;
    wire [2:0] lane_last = ot_end ? oc_lane_last : 3'd7;

    // Drain phase: current row / lane, and the ones of the next cycle (drain
    // is registered, so it is decided one cycle ahead).
    wire       in_drain  = (state == S_DRAIN);
    wire       row_ok    = ({1'b0, pt, ~row} < num_pix);
    wire       row_end   = (row == 3'd7);
    wire [2:0] row_nx    = in_drain ? (drain ? row + 3'd1 : row) : 3'd0;
    wire [2:0] lane_nx   = (in_drain & ~drain) ? out_lane + 3'd1 : 3'd0;
    wire       row_ok_nx = ({1'b0, pt, ~row_nx} < num_pix);
    wire       drain_nx  = ((state == S_POST && pc == 5'd17) || (in_drain && !(drain && row_end)))
                         & (~row_ok_nx | (lane_nx == lane_last));

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state       <= S_IDLE;
            busy        <= 1'b0;
            done        <= 1'b0;
            pc          <= 5'd0;
            pt          <= 5'd0;
            ot          <= 2'd0;
            layer_start <= 1'b0;
            tile_start  <= 1'b0;
            tile_new_pt <= 1'b0;
            tile_cg     <= 2'd0;
            row         <= 3'd0;
            out_lane    <= 3'd0;
            drain       <= 1'b0;
            out_valid   <= 1'b0;
            out_last    <= 1'b0;
        end else begin
            done        <= 1'b0;
            layer_start <= 1'b0;
            tile_start  <= 1'b0;
            drain       <= drain_nx;
            row         <= row_nx;
            out_lane    <= lane_nx;
            out_valid   <= in_drain & row_ok;
            out_last    <= in_drain & row_ok & last_tile & row_end & (out_lane == lane_last);

            case (state)
                S_IDLE: begin
                    if (start) begin
                        busy        <= 1'b1;
                        state       <= S_FEED;
                        pt          <= 5'd0;
                        ot          <= 2'd0;
                        layer_start <= 1'b1;
                        tile_start  <= 1'b1;
                        tile_new_pt <= 1'b1;
                        tile_cg     <= 2'd0;
                    end
                end
                S_FEED: begin
                    if (issue_last) begin
                        state <= S_POST;
                        pc    <= 5'd1;
                    end
                end
                S_POST: begin
                    pc <= pc + 5'd1;
                    if (pc == 5'd17)
                        state <= S_DRAIN;
                end
                default: begin   // S_DRAIN
                    if (drain && row_end) begin
                        if (last_tile) begin
                            state <= S_IDLE;
                            busy  <= 1'b0;
                            done  <= 1'b1;
                        end else begin
                            state       <= S_FEED;
                            tile_start  <= 1'b1;
                            tile_new_pt <= ot_end;
                            tile_cg     <= ot_next;
                            ot          <= ot_next;
                            if (ot_end)
                                pt <= pt + 5'd1;
                        end
                    end
                end
            endcase
        end
    end
endmodule

`default_nettype wire
