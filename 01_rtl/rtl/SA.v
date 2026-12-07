`default_nettype none

module SA #(
    parameter integer ARRAY_SIZE  = 8, // 8x8 SA
    parameter integer DATA_WIDTH  = 8,
    parameter integer ACC_WIDTH   = 32,
    parameter integer CIN         = 8,
    parameter integer INDEX_WIDTH = (ARRAY_SIZE > 1) ? $clog2(ARRAY_SIZE) : 1
) (
    input  wire                                  clk,
    input  wire                                  reset_n,
    input  wire                                  start,
    input  wire [ARRAY_SIZE*DATA_WIDTH-1:0]        ifmap_stream,
    input  wire [ARRAY_SIZE*DATA_WIDTH-1:0]        weight_stream,
    output wire                                  busy,
    output reg                                   done,
    output wire                                  result_valid,
    output reg  signed [ACC_WIDTH-1:0]            result_data,
    output wire [INDEX_WIDTH-1:0]                 result_row,
    output wire [INDEX_WIDTH-1:0]                 result_col,
    output wire                                  result_last
);
    // HW2's 3*N-2 is the special case CIN == ARRAY_SIZE.
    localparam integer COMPUTE_CYCLES = CIN + 2*ARRAY_SIZE - 2;
    localparam integer OUTPUT_CYCLES  = ARRAY_SIZE * ARRAY_SIZE;
    // A 1x1 array with CIN=1 still needs one-bit counters and indices.
    localparam integer CYCLE_WIDTH = (COMPUTE_CYCLES > 1) ? $clog2(COMPUTE_CYCLES) : 1;
    localparam integer OUTPUT_WIDTH = (OUTPUT_CYCLES > 1) ? $clog2(OUTPUT_CYCLES) : 1;
    localparam integer MIN_INDEX_WIDTH = (ARRAY_SIZE > 1) ? $clog2(ARRAY_SIZE) : 1;
    localparam [1:0] IDLE = 2'd0, COMPUTE = 2'd1, OUTPUT = 2'd2;

    reg [1:0] state;
    reg [CYCLE_WIDTH-1:0] cycle_count;
    reg [OUTPUT_WIDTH-1:0] output_index;

    wire clear_pes;
    wire enable_pes;
    wire signed [DATA_WIDTH-1:0] ifmap_links [0:OUTPUT_CYCLES-1];
    wire signed [DATA_WIDTH-1:0] weight_links [0:OUTPUT_CYCLES-1];
    wire signed [ACC_WIDTH-1:0] acc_values [0:OUTPUT_CYCLES-1];

    assign busy = (state != IDLE);
    assign clear_pes = (state == IDLE) && start;
    assign enable_pes = (state == COMPUTE);
    assign result_valid = (state == OUTPUT);
    assign result_row = output_index / ARRAY_SIZE;
    assign result_col = output_index % ARRAY_SIZE;
    assign result_last = (state == OUTPUT) && (output_index == OUTPUT_CYCLES-1);

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            state        <= IDLE;
            cycle_count  <= {CYCLE_WIDTH{1'b0}};
            output_index <= {OUTPUT_WIDTH{1'b0}};
            done         <= 1'b0;
        end else begin
            done <= 1'b0;
            case (state)
                IDLE: begin
                    if (start) begin
                        state        <= COMPUTE;
                        cycle_count  <= {CYCLE_WIDTH{1'b0}};
                        output_index <= {OUTPUT_WIDTH{1'b0}};
                    end
                end
                COMPUTE: begin
                    if (cycle_count == COMPUTE_CYCLES-1) begin
                        state        <= OUTPUT;
                        output_index <= {OUTPUT_WIDTH{1'b0}};
                    end else begin
                        cycle_count <= cycle_count + 1'b1;
                    end
                end
                OUTPUT: begin
                    if (output_index == OUTPUT_CYCLES-1) begin
                        state        <= IDLE;
                        output_index <= {OUTPUT_WIDTH{1'b0}};
                        done         <= 1'b1;
                    end else begin
                        output_index <= output_index + 1'b1;
                    end
                end
                default: begin
                    state        <= IDLE;
                    cycle_count  <= {CYCLE_WIDTH{1'b0}};
                    output_index <= {OUTPUT_WIDTH{1'b0}};
                end
            endcase
        end
    end

    genvar row, col;
    generate
        for (row = 0; row < ARRAY_SIZE; row = row + 1) begin : ROW
            for (col = 0; col < ARRAY_SIZE; col = col + 1) begin : COL
                localparam integer IDX = row*ARRAY_SIZE + col;
                wire signed [DATA_WIDTH-1:0] ifmap_in;
                wire signed [DATA_WIDTH-1:0] weight_in;

                // Generate branches avoid out-of-range link indices at edges.
                if (col == 0) begin : LEFT_EDGE
                    assign ifmap_in = ifmap_stream[row*DATA_WIDTH +: DATA_WIDTH];
                end else begin : FROM_LEFT
                    assign ifmap_in = ifmap_links[IDX-1];
                end
                if (row == 0) begin : TOP_EDGE
                    assign weight_in = weight_stream[col*DATA_WIDTH +: DATA_WIDTH];
                end else begin : FROM_ABOVE
                    assign weight_in = weight_links[IDX-ARRAY_SIZE];
                end

                pe #(.DATA_WIDTH(DATA_WIDTH), .ACC_WIDTH(ACC_WIDTH)) PE (
                    .clk(clk),
                    .reset_n(reset_n),
                    .clear(clear_pes),
                    .enable(enable_pes),
                    .ifmap_in(ifmap_in),
                    .weight_in(weight_in),
                    .ifmap_out(ifmap_links[IDX]),
                    .weight_out(weight_links[IDX]),
                    .acc_out(acc_values[IDX])
                );
            end
        end
    endgenerate

    always @(*) begin
        if (state == OUTPUT)
            result_data = acc_values[output_index];
        else
            result_data = {ACC_WIDTH{1'b0}};
    end
endmodule

`default_nettype wire
