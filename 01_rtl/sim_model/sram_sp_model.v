`default_nettype none

// Behavioral single-port SRAM (simulation only, never synthesized).
// Pin-compatible with the ADFP TSMC N16 single-port macros
// (e.g. TS1N16ADFPCLLLVTA512X45M4SWSHOD), so sram_sp_wrapper only has to
// change the module name when the real macro is used.
//   SLP / DSLP / SD : light sleep / deep sleep / shut down (active high);
//                     any of them blocks access and Q becomes X
//   PUDELAY         : power-up delay chain output (modeled as SD)
//   CEB = 0, WEB = 0: write D into word A, bits with BWEB = 0 only (Q holds)
//   CEB = 0, WEB = 1: Q <= word A (one cycle read latency)
//   CEB = 1         : idle, Q holds
//   RTSEL / WTSEL   : read / write timing margin select (ignored here)
// Unwritten words read as X; an out-of-range access returns X.
module sram_sp_model #(
    parameter integer WIDTH      = 64,
    parameter integer DEPTH      = 1024,
    parameter integer ADDR_WIDTH = 10
) (
    input  wire                  SLP,
    input  wire                  DSLP,
    input  wire                  SD,
    output wire                  PUDELAY,
    input  wire                  CLK,
    input  wire                  CEB,
    input  wire                  WEB,
    input  wire [ADDR_WIDTH-1:0] A,
    input  wire [WIDTH-1:0]      D,
    input  wire [WIDTH-1:0]      BWEB,
    input  wire [1:0]            RTSEL,
    input  wire [1:0]            WTSEL,
    output reg  [WIDTH-1:0]      Q
);
    reg [WIDTH-1:0] mem [0:DEPTH-1];

    assign PUDELAY = SD;

    always @(posedge CLK) begin
        if ((SLP | DSLP | SD) !== 1'b0) begin
            Q <= {WIDTH{1'bx}};
        end else if (CEB === 1'b0) begin
            if (WEB === 1'b0) begin
                if (A < DEPTH)
                    mem[A] <= (mem[A] & BWEB) | (D & ~BWEB);
            end else begin
                Q <= (A < DEPTH) ? mem[A] : {WIDTH{1'bx}};
            end
        end else if (CEB !== 1'b1) begin
            Q <= {WIDTH{1'bx}};
        end
    end
endmodule

`default_nettype wire
