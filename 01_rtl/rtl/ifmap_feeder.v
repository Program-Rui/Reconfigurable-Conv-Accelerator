`default_nettype none

// IFMAP feeder: drives the left edge of pe_array from the IFMAP SRAM
// (docs/architecture_plan.md section 4).
//
// Timing contract (T0 = cycle in which tile_start is high):
//   * row r presents reduction step s of the tile in cycle T0 + 4 + s + r,
//     first_left[r] is high together with step 0; outside its RED steps a row
//     presents 0 with first = 0.
//   * issue_valid is high in cycles T0+1 .. T0+RED (one SRAM slot per cycle),
//     issue_last in cycle T0+RED.
//   * the next tile_start may come in the issue_last cycle or any later idle cycle.
//
// Pipeline (u = issue index 0..RED-1 = 8*macro_step + row):
//   A  cycle T0+1+u : row q = u mod 8 of macro-step (cg, m, n): pixel coordinate,
//                     zero-padding check, SRAM address
//   B  cycle T0+2+u : registered SRAM address / CEB
//   C  cycle T0+3+u : SRAM Q valid, masked word loaded into row register q
//   row register    : shifts one byte per cycle, byte 0 drives the array
//
// Pixel coordinates of the 8 rows live in a rotating shift register (head =
// row being issued). On the first macro-step of a new pixel tile each row
// takes the coordinate after the previous row (no divider).
// Row data registers have no reset: after reset they shift in zeros, and any
// stale value reaching the array precedes the first flag of the next tile.
module ifmap_feeder (
    input  wire        clk,
    input  wire        rst_n,
    // static layer configuration (valid while a layer runs)
    input  wire        cfg_k3,         // 1: 3x3 kernel (STD / DW), 0: 1x1 (PW)
    input  wire        cfg_dw,         // depthwise: one channel group per tile
    input  wire        cfg_pad,        // zero padding 0 / 1
    input  wire [4:0]  cfg_h,          // input height 1..16
    input  wire [4:0]  cfg_w,          // input width 1..16
    input  wire [4:0]  cfg_oh,         // output height
    input  wire [4:0]  cfg_ow,         // output width
    input  wire [1:0]  cfg_cg_last,    // number of channel groups - 1
    input  wire [7:0]  cfg_last_mask,  // valid channel bytes of the last group
    // tile control
    input  wire        layer_start,    // the next pixel tile starts at output pixel 0
    input  wire        tile_start,
    input  wire        tile_new_pt,    // this tile starts a new pixel tile
    input  wire [1:0]  tile_cg,        // channel group of a DW tile (ignored otherwise)
    output reg         issue_valid,
    output wire        issue_last,
    // IFMAP SRAM read port
    output reg         sram_ceb,
    output reg  [9:0]  sram_addr,
    input  wire [63:0] sram_q,
    // array left edge (lane r = row r)
    output wire [63:0] ifmap_left,
    output wire [7:0]  first_left
);
    localparam integer N = 8;

    // ---------------------------------------------------------------- stage A
    reg  [2:0]  row_q;      // row being issued
    reg  [1:0]  n_q;        // kernel column
    reg  [1:0]  m_q;        // kernel row
    reg  [1:0]  cg_q;       // channel group
    reg         round0_q;   // first macro-step of the tile
    reg         new_pt_q;   // tile takes fresh pixel coordinates
    reg         restart_q;  // next fresh coordinate is pixel 0
    reg  [71:0] coord_q;    // 8 x {oy[4:0], ox[3:0]}, entry 0 = head

    wire [1:0]  k_last   = cfg_k3 ? 2'd2 : 2'd0;
    wire        row_end  = (row_q == 3'd7);
    wire        n_end    = (n_q == k_last);
    wire        m_end    = (m_q == k_last);
    wire        cg_end   = cfg_dw | (cg_q == cfg_cg_last);
    assign      issue_last = issue_valid & row_end & n_end & m_end & cg_end;

    // Coordinate of the row being issued.
    wire [8:0]  head     = coord_q[8:0];
    wire [8:0]  tail     = coord_q[71:63];
    wire [4:0]  tail_ox1 = {1'b0, tail[3:0]} + 5'd1;
    wire [8:0]  tail_inc = (tail_ox1 == cfg_ow) ? {tail[8:4] + 5'd1, 4'd0}
                                                : {tail[8:4], tail_ox1[3:0]};
    wire        fresh    = round0_q & new_pt_q;
    wire [8:0]  coord    = fresh ? (restart_q ? 9'd0 : tail_inc) : head;
    wire [4:0]  oy       = coord[8:4];
    wire [3:0]  ox       = coord[3:0];

    // Input coordinate = output coordinate + kernel offset - padding. A negative
    // value wraps to >= 16, so a single unsigned compare checks both borders.
    wire [4:0]  iy       = oy + {3'd0, m_q} - {4'd0, cfg_pad};
    wire [4:0]  ix       = {1'b0, ox} + {3'd0, n_q} - {4'd0, cfg_pad};
    wire        rd_en    = issue_valid & (oy < cfg_oh) & (iy < cfg_h) & (ix < cfg_w);
    wire [7:0]  ben_a    = rd_en ? ((cg_q == cfg_cg_last) ? cfg_last_mask : 8'hFF) : 8'h00;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            issue_valid <= 1'b0;
            row_q       <= 3'd0;
            n_q         <= 2'd0;
            m_q         <= 2'd0;
            cg_q        <= 2'd0;
            round0_q    <= 1'b0;
            new_pt_q    <= 1'b0;
        end else if (tile_start) begin
            issue_valid <= 1'b1;
            row_q       <= 3'd0;
            n_q         <= 2'd0;
            m_q         <= 2'd0;
            cg_q        <= cfg_dw ? tile_cg : 2'd0;
            round0_q    <= 1'b1;
            new_pt_q    <= tile_new_pt;
        end else if (issue_valid) begin
            row_q <= row_q + 3'd1;
            if (row_end) begin
                round0_q <= 1'b0;
                if (!n_end) begin
                    n_q <= n_q + 2'd1;
                end else begin
                    n_q <= 2'd0;
                    if (!m_end) begin
                        m_q <= m_q + 2'd1;
                    end else begin
                        m_q <= 2'd0;
                        if (cg_end)
                            issue_valid <= 1'b0;
                        else
                            cg_q <= cg_q + 2'd1;
                    end
                end
            end
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)
            restart_q <= 1'b1;
        else if (layer_start)
            restart_q <= 1'b1;
        else if (issue_valid & fresh)
            restart_q <= 1'b0;
    end

    // Coordinates rotate once per issued row (no reset needed: a layer starts
    // with restart_q set, which overrides the stored values).
    always @(posedge clk) begin
        if (issue_valid)
            coord_q <= {coord, coord_q[71:9]};
    end

    // ---------------------------------------------------------------- stage B
    reg  [7:0]  ben_b;
    reg  [2:0]  row_b;
    reg         load_b;
    reg         first_b;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            sram_ceb <= 1'b1;
            ben_b    <= 8'h00;
            row_b    <= 3'd0;
            load_b   <= 1'b0;
            first_b  <= 1'b0;
        end else begin
            sram_ceb <= ~rd_en;
            ben_b    <= ben_a;
            row_b    <= row_q;
            load_b   <= issue_valid;
            first_b  <= issue_valid & round0_q;
        end
    end

    always @(posedge clk) begin
        sram_addr <= {cg_q, iy[3:0], ix[3:0]};
    end

    // ---------------------------------------------------------------- stage C
    reg  [7:0]  ben_c;
    reg  [2:0]  row_c;
    reg         load_c;
    reg         first_c;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ben_c   <= 8'h00;
            row_c   <= 3'd0;
            load_c  <= 1'b0;
            first_c <= 1'b0;
        end else begin
            ben_c   <= ben_b;
            row_c   <= row_b;
            load_c  <= load_b;
            first_c <= first_b;
        end
    end

    // Masked SRAM word: padding / invalid pixels and channels >= Cin become 0.
    wire [63:0] word_c;
    genvar b;
    generate
        for (b = 0; b < N; b = b + 1) begin : MASK
            assign word_c[b*8 +: 8] = sram_q[b*8 +: 8] & {8{ben_c[b]}};
        end
    endgenerate

    // ---------------------------------------------------------------- row registers
    genvar r;
    generate
        for (r = 0; r < N; r = r + 1) begin : ROW
            wire       load_r = load_c & (row_c == r);
            reg [63:0] word_r;
            reg        first_r;

            always @(posedge clk) begin
                if (load_r)
                    word_r <= word_c;
                else
                    word_r <= {8'h00, word_r[63:8]};
            end

            always @(posedge clk or negedge rst_n) begin
                if (!rst_n)
                    first_r <= 1'b0;
                else
                    first_r <= load_r & first_c;
            end

            assign ifmap_left[r*8 +: 8] = word_r[7:0];
            assign first_left[r]        = first_r;
        end
    endgenerate
endmodule

`default_nettype wire
