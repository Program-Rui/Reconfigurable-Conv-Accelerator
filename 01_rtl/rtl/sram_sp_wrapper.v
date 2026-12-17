`default_nettype none

// Single-port SRAM wrapper. Every SRAM in the design is instantiated through
// this module so the memory implementation can be swapped in one place.
// For now it maps to the behavioral model in 01_rtl/sim_model/; in P5 it will
// instantiate the ADFP SRAM macro for synthesis (port names follow the TSMC
// convention: CLK / CEB / WEB / A / D / Q, active-low enables, 1-cycle read).
module sram_sp_wrapper #(
    parameter integer WIDTH      = 64,
    parameter integer DEPTH      = 1024,
    parameter integer ADDR_WIDTH = 10
) (
    input  wire                  clk,
    input  wire                  ceb,
    input  wire                  web,
    input  wire [ADDR_WIDTH-1:0] addr,
    input  wire [WIDTH-1:0]      d,
    output wire [WIDTH-1:0]      q
);
    sram_sp_model #(
        .WIDTH     (WIDTH),
        .DEPTH     (DEPTH),
        .ADDR_WIDTH(ADDR_WIDTH)
    ) u_mem (
        .clk (clk),
        .ceb (ceb),
        .web (web),
        .addr(addr),
        .d   (d),
        .q   (q)
    );
endmodule

`default_nettype wire
