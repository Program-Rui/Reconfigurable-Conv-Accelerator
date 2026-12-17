`default_nettype none

// Behavioral single-port SRAM (simulation only, never synthesized).
// Active-low chip enable / write enable in the style of the TSMC macros:
//   ceb = 0, web = 0 : mem[addr] <= d          (q holds its value)
//   ceb = 0, web = 1 : q <= mem[addr]          (one cycle read latency)
//   ceb = 1          : idle, q holds its value
// Unwritten words read as X; an out-of-range read returns X.
module sram_sp_model #(
    parameter integer WIDTH      = 64,
    parameter integer DEPTH      = 1024,
    parameter integer ADDR_WIDTH = 10
) (
    input  wire                  clk,
    input  wire                  ceb,
    input  wire                  web,
    input  wire [ADDR_WIDTH-1:0] addr,
    input  wire [WIDTH-1:0]      d,
    output reg  [WIDTH-1:0]      q
);
    reg [WIDTH-1:0] mem [0:DEPTH-1];

    always @(posedge clk) begin
        if (ceb === 1'b0) begin
            if (web === 1'b0) begin
                if (addr < DEPTH)
                    mem[addr] <= d;
            end else begin
                q <= (addr < DEPTH) ? mem[addr] : {WIDTH{1'bx}};
            end
        end else if (ceb !== 1'b1) begin
            q <= {WIDTH{1'bx}};
        end
    end
endmodule

`default_nettype wire
