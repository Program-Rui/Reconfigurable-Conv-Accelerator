`default_nettype none

// Behavioral model of the ADFP stdio bidirectional pad PDCDG_V (simulation
// only, not synthesized; GLS uses the ADFP stdio Verilog model).
//   PAD = OEN ? z : I       (OEN active low output enable)
//   C   = IE ? PAD : 0      (IE input enable)
module PDCDG_V (
    input  wire I,
    input  wire OEN,
    input  wire IE,
    output wire C,
    inout  wire PAD
);
    assign PAD = OEN ? 1'bz : I;
    assign C   = IE ? PAD : 1'b0;
endmodule

`default_nettype wire
