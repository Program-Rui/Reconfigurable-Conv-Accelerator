`default_nettype none

// Weight feeder: drives the top edge of pe_array from the WEIGHT SRAM
// (docs/architecture_plan.md section 5).
//
// Weights are stored in consumption order, so the read address is a plain
// counter:
//   STD / PW : step j of a tile reads word base + j        (column c = byte c)
//   DW       : step j of a tile reads word base + j/8 and only column j mod 8
//              keeps its byte (one-hot mask), the other columns get 0
//   base     : 0 when the tile starts a new pixel tile, otherwise the word
//              after the last word of the previous tile.
//
// Timing contract (T0 = cycle in which tile_start is high, step_valid high in
// cycles T0+1 .. T0+RED, i.e. connected to ifmap_feeder.issue_valid):
//   column c presents reduction step j in cycle T0 + 4 + j + c, 0 otherwise.
//
// Pipeline: step j is issued in cycle T0+1+j, the address register drives the
// SRAM in T0+2+j, Q is valid in T0+3+j and is registered (masked) so that no
// SRAM output path reaches the PE multipliers; column c adds c more registers.
// Data registers have no reset: they fill with zeros within 8 cycles.
module weight_feeder (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        cfg_dw,         // depthwise: one-hot column mask
    // tile control
    input  wire        tile_start,
    input  wire        tile_new_pt,    // this tile starts a new pixel tile
    input  wire        step_valid,     // one reduction step per cycle
    // WEIGHT SRAM read port
    output reg         sram_ceb,
    output reg  [10:0] sram_addr,
    input  wire [63:0] sram_q,
    // array top edge (lane c = column c)
    output wire [63:0] weight_top
);
    localparam integer N = 8;

    // ---------------------------------------------------------------- issue
    reg        first_step_q;   // the step issued this cycle is step 0 of a tile
    reg        new_pt_q;
    reg  [2:0] c_lo_q;         // step index mod 8 of the next step

    wire [2:0] c_lo     = first_step_q ? 3'd0 : c_lo_q;
    wire       addr_inc = first_step_q ? ~new_pt_q : (~cfg_dw | (c_lo == 3'd0));
    wire       addr_clr = first_step_q & new_pt_q;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            first_step_q <= 1'b0;
            new_pt_q     <= 1'b0;
            c_lo_q       <= 3'd0;
            sram_ceb     <= 1'b1;
            sram_addr    <= 11'd0;
        end else begin
            first_step_q <= tile_start;
            if (tile_start)
                new_pt_q <= tile_new_pt;
            sram_ceb <= ~step_valid;
            if (step_valid) begin
                c_lo_q <= c_lo + 3'd1;
                if (addr_clr)
                    sram_addr <= 11'd0;
                else if (addr_inc)
                    sram_addr <= sram_addr + 11'd1;
            end
        end
    end

    // ---------------------------------------------------------------- read data
    reg  [2:0] c_lo_b, c_lo_c;
    reg        rd_c;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_lo_b <= 3'd0;
            c_lo_c <= 3'd0;
            rd_c   <= 1'b0;
        end else begin
            c_lo_b <= c_lo;
            c_lo_c <= c_lo_b;
            rd_c   <= ~sram_ceb;
        end
    end

    // Byte enable: all columns (STD / PW) or only column c_lo (DW); 0 when idle.
    wire [7:0] onehot = 8'd1 << c_lo_c;
    wire [7:0] ben_c  = rd_c ? (cfg_dw ? onehot : 8'hFF) : 8'h00;

    // ---------------------------------------------------------------- column skew
    // Column c: stage-0 register followed by c delay registers (byte 0 of
    // pipe is the newest, byte c drives the array).
    genvar c;
    generate
        for (c = 0; c < N; c = c + 1) begin : COL
            wire [7:0]         byte_c = sram_q[c*8 +: 8] & {8{ben_c[c]}};
            reg  [8*(c+1)-1:0] pipe;

            if (c == 0) begin : NO_SKEW
                always @(posedge clk) begin
                    pipe <= byte_c;
                end
            end else begin : SKEW
                always @(posedge clk) begin
                    pipe <= {pipe[8*c-1:0], byte_c};
                end
            end

            assign weight_top[c*8 +: 8] = pipe[8*c +: 8];
        end
    endgenerate
endmodule

`default_nettype wire
