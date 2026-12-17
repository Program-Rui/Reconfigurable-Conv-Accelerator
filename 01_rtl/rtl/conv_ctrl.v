`default_nettype none

// Layer controller (docs/architecture_plan.md section 7).
//
// * start (while idle) latches the configuration and derives the static
//   values used by the feeders; busy stays high until the done pulse.
// * Tile loop: pixel tiles (pt) outer, channel tiles (ot = cot, or cg for DW)
//   inner. The feeders sequence the reduction of a tile by themselves; the
//   controller only issues tile_start and waits for ifmap_feeder.issue_last.
// * Per tile (T0 = tile_start cycle, pc = cycles after issue_last at T0+RED):
//     pc 17     : the last step updates PE(7,7)   (T0 + 4 + RED-1 + 14)
//     pc 18..25 : drain, one output beat per cycle (row 7 first)
//     pc 22     : tile_start of the next tile; its first step reaches
//                 PE(0,0) at pc 26, after the drain
//     pc 25     : next tile, or the done pulse in the following cycle
//   so a tile takes RED + 22 cycles and a layer tiles * (RED + 22) + 5 cycles
//   from start to done.
// * Output beat of drain cycle d: pixel 8*pt + 7 - d, valid when < OH*OW;
//   lanes j with 8*ot + j < Cout (Cin for DW).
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
    output reg        out_valid,
    output reg  [7:0] out_pixel,
    output reg  [5:0] out_oc_base,
    output reg  [7:0] out_lane_mask,
    output reg        out_last
);
    localparam [1:0] S_IDLE = 2'd0;
    localparam [1:0] S_FEED = 2'd1;
    localparam [1:0] S_POST = 2'd2;

    // ---------------------------------------------------------------- configuration
    wire       k3_n   = (cfg_mode != 2'd2);
    wire       dw_n   = (cfg_mode == 2'd1);
    wire [5:0] cin_m1 = cfg_cin - 6'd1;
    wire [5:0] ocn    = dw_n ? cfg_cin : cfg_cout;
    wire [5:0] ocn_m1 = ocn - 6'd1;

    reg  [1:0] ot_last;       // number of channel tiles - 1
    reg  [7:0] oc_mask;       // valid lanes of the last channel tile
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
            ot_last    <= ocn_m1[4:3];
            oc_mask    <= (ocn[2:0] == 3'd0) ? 8'hFF : ((8'h01 << ocn[2:0]) - 8'h01);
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

    wire       ot_end    = (ot == ot_last);
    wire [5:0] pt_inc    = {1'b0, pt} + 6'd1;
    wire       pt_end    = ({pt_inc, 3'b000} >= num_pix);
    wire       last_tile = ot_end & pt_end;
    wire [1:0] ot_next   = ot_end ? 2'd0 : ot + 2'd1;

    // Drain beat d = pc - 17 is prepared in cycle pc (17..24) and presented in pc + 1.
    wire       beat      = (state == S_POST) && (pc >= 5'd17) && (pc <= 5'd24);
    wire [2:0] beat_d    = pc[2:0] - 3'd1;
    wire [7:0] beat_pix  = {pt, ~beat_d};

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
            drain       <= 1'b0;
            out_valid   <= 1'b0;
            out_last    <= 1'b0;
        end else begin
            done        <= 1'b0;
            layer_start <= 1'b0;
            tile_start  <= 1'b0;
            drain       <= beat;
            out_valid   <= beat & ({1'b0, beat_pix} < num_pix);
            out_last    <= beat & last_tile & (beat_d == 3'd7);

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
                default: begin   // S_POST
                    pc <= pc + 5'd1;
                    if (pc == 5'd21 && !last_tile) begin
                        tile_start  <= 1'b1;
                        tile_new_pt <= ot_end;
                        tile_cg     <= ot_next;
                    end
                    if (pc == 5'd25) begin
                        if (last_tile) begin
                            state <= S_IDLE;
                            busy  <= 1'b0;
                            done  <= 1'b1;
                        end else begin
                            state <= S_FEED;
                            ot    <= ot_next;
                            if (ot_end)
                                pt <= pt + 5'd1;
                        end
                    end
                end
            endcase
        end
    end

    // Output beat side information (data registers, qualified by out_valid).
    always @(posedge clk) begin
        out_pixel     <= beat_pix;
        out_oc_base   <= {1'b0, ot, 3'b000};
        out_lane_mask <= ot_end ? oc_mask : 8'hFF;
    end
endmodule

`default_nettype wire
