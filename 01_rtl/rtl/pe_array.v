`default_nettype none

// N x N output-stationary systolic array of pe instances.
//
//   ifmap_left / first_left : one lane per row, enters column 0, flows right
//   weight_top              : one lane per column, enters row 0, flows down
//   drain                   : shifts every accumulator one row down per cycle;
//                             acc_bottom shows row N-1, then N-2, ... row 0
//
// Lane i of a packed bus occupies bits [i*WIDTH +: WIDTH].
// Reduction step s injected on row r at cycle s+r and on column c at cycle s+c
// meets in PE(r,c) at cycle s+r+c (the caller provides the skew).
module pe_array #(
    parameter integer N          = 8,
    parameter integer DATA_WIDTH = 8,
    parameter integer ACC_WIDTH  = 32
) (
    input  wire                    clk,
    input  wire                    rst_n,
    input  wire [N*DATA_WIDTH-1:0] ifmap_left,
    input  wire [N-1:0]            first_left,
    input  wire [N*DATA_WIDTH-1:0] weight_top,
    input  wire                    drain,
    output wire [N*ACC_WIDTH-1:0]  acc_bottom
);
    // Outputs of PE(r,c) are stored at index r*N + c.
    wire [DATA_WIDTH-1:0] ifmap_link  [0:N*N-1];
    wire                  first_link  [0:N*N-1];
    wire [DATA_WIDTH-1:0] weight_link [0:N*N-1];
    wire [ACC_WIDTH-1:0]  acc_link    [0:N*N-1];

    genvar row, col;
    generate
        for (row = 0; row < N; row = row + 1) begin : ROW
            for (col = 0; col < N; col = col + 1) begin : COL
                localparam integer IDX = row * N + col;
                wire [DATA_WIDTH-1:0] ifmap_in;
                wire                  first_in;
                wire [DATA_WIDTH-1:0] weight_in;
                wire [ACC_WIDTH-1:0]  acc_in;

                if (col == 0) begin : LEFT_EDGE
                    assign ifmap_in = ifmap_left[row*DATA_WIDTH +: DATA_WIDTH];
                    assign first_in = first_left[row];
                end else begin : FROM_LEFT
                    assign ifmap_in = ifmap_link[IDX-1];
                    assign first_in = first_link[IDX-1];
                end

                if (row == 0) begin : TOP_EDGE
                    assign weight_in = weight_top[col*DATA_WIDTH +: DATA_WIDTH];
                    assign acc_in    = {ACC_WIDTH{1'b0}};
                end else begin : FROM_ABOVE
                    assign weight_in = weight_link[IDX-N];
                    assign acc_in    = acc_link[IDX-N];
                end

                pe #(
                    .DATA_WIDTH(DATA_WIDTH),
                    .ACC_WIDTH (ACC_WIDTH)
                ) u_pe (
                    .clk       (clk),
                    .rst_n     (rst_n),
                    .ifmap_in  (ifmap_in),
                    .first_in  (first_in),
                    .weight_in (weight_in),
                    .drain     (drain),
                    .acc_in    (acc_in),
                    .ifmap_out (ifmap_link[IDX]),
                    .first_out (first_link[IDX]),
                    .weight_out(weight_link[IDX]),
                    .acc_out   (acc_link[IDX])
                );

                if (row == N-1) begin : BOTTOM_EDGE
                    assign acc_bottom[col*ACC_WIDTH +: ACC_WIDTH] = acc_link[IDX];
                end
            end
        end
    endgenerate
endmodule

`default_nettype wire
