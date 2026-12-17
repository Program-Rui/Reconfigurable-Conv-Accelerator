`default_nettype none

// Single-stage output-stationary processing element.
//
// Every cycle the PE forwards its operands to the neighbours (ifmap and the
// first flag to the right, weight downward) and updates its accumulator:
//   drain    : acc <= acc_in                    (shift results toward the bottom edge)
//   first_in : acc <= ifmap_in * weight_in      (start a new output, replaces a global clear)
//   else     : acc <= acc + ifmap_in * weight_in
// Operand registers have no enable: idle cycles simply stream zeros.
// The accumulator has no reset because the first flag always overwrites it.
module pe #(
    parameter integer DATA_WIDTH = 8,
    parameter integer ACC_WIDTH  = 32
) (
    input  wire                         clk,
    input  wire                         rst_n,
    input  wire signed [DATA_WIDTH-1:0] ifmap_in,
    input  wire                         first_in,
    input  wire signed [DATA_WIDTH-1:0] weight_in,
    input  wire                         drain,
    input  wire signed [ACC_WIDTH-1:0]  acc_in,
    output reg  signed [DATA_WIDTH-1:0] ifmap_out,
    output reg                          first_out,
    output reg  signed [DATA_WIDTH-1:0] weight_out,
    output reg  signed [ACC_WIDTH-1:0]  acc_out
);
    localparam integer PRODUCT_WIDTH = 2 * DATA_WIDTH;

    wire signed [PRODUCT_WIDTH-1:0] product;
    wire signed [ACC_WIDTH-1:0]     product_ext;

    assign product     = ifmap_in * weight_in;
    assign product_ext = {{(ACC_WIDTH-PRODUCT_WIDTH){product[PRODUCT_WIDTH-1]}}, product};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ifmap_out  <= {DATA_WIDTH{1'b0}};
            first_out  <= 1'b0;
            weight_out <= {DATA_WIDTH{1'b0}};
        end else begin
            ifmap_out  <= ifmap_in;
            first_out  <= first_in;
            weight_out <= weight_in;
        end
    end

    always @(posedge clk) begin
        if (drain)
            acc_out <= acc_in;
        else if (first_in)
            acc_out <= product_ext;
        else
            acc_out <= acc_out + product_ext;
    end
endmodule

`default_nettype wire
