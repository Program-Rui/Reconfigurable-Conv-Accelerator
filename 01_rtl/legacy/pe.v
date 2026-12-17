`default_nettype none

module pe #(
    parameter integer DATA_WIDTH = 8,
    parameter integer ACC_WIDTH  = 32
) (
    input  wire                         clk,
    input  wire                         reset_n,
    input  wire                         clear,
    input  wire                         enable,
    input  wire signed [DATA_WIDTH-1:0]  ifmap_in,
    input  wire signed [DATA_WIDTH-1:0]  weight_in,
    output reg  signed [DATA_WIDTH-1:0]  ifmap_out,
    output reg  signed [DATA_WIDTH-1:0]  weight_out,
    output wire signed [ACC_WIDTH-1:0]   acc_out
);
    localparam integer PRODUCT_WIDTH = 2 * DATA_WIDTH;

    wire signed [PRODUCT_WIDTH-1:0] product;
    wire signed [ACC_WIDTH-1:0] product_extended;
    reg  signed [ACC_WIDTH-1:0] acc_reg;

    assign product = ifmap_in * weight_in;
    // A signed source is sign-extended to the wider destination.
    assign product_extended = product;
    assign acc_out = acc_reg;

    always @(posedge clk or negedge reset_n) begin
        if (!reset_n) begin
            ifmap_out  <= {DATA_WIDTH{1'b0}};
            weight_out <= {DATA_WIDTH{1'b0}};
            acc_reg    <= {ACC_WIDTH{1'b0}};
        end else if (clear) begin
            ifmap_out  <= {DATA_WIDTH{1'b0}};
            weight_out <= {DATA_WIDTH{1'b0}};
            acc_reg    <= {ACC_WIDTH{1'b0}};
        end else if (enable) begin
            ifmap_out  <= ifmap_in;
            weight_out <= weight_in;
            acc_reg    <= acc_reg + product_extended;
        end
    end
endmodule

`default_nettype wire
