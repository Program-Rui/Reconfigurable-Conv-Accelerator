`default_nettype none

// Single-port SRAM wrapper. Every SRAM in the design is instantiated through
// this module so the memory implementation can be swapped in one place; the
// rest of the design only sees ceb / web / addr / d / q (active-low enables,
// one cycle read latency).
//
// The instance below uses the pin list of the ADFP TSMC N16 single-port
// macros (SLP, DSLP, SD, PUDELAY, CLK, CEB, WEB, A, D, BWEB, RTSEL, WTSEL, Q):
//   * SLP / DSLP / SD tied 0 : power management is not used
//   * BWEB tied 0            : every write updates the whole word
//   * RTSEL / WTSEL          : timing margin select, set by parameter
//                              (confirm the recommended value in the datasheet)
//   * PUDELAY                : left unconnected
// For now it maps to the pin-compatible behavioral model in
// 01_rtl/sim_model/; in P5 only the module name changes to the macro chosen
// for (DEPTH, WIDTH).
module sram_sp_wrapper #(
    parameter integer WIDTH      = 64,
    parameter integer DEPTH      = 1024,
    parameter integer ADDR_WIDTH = 10,
    parameter [1:0]   RTSEL_VAL  = 2'b01,
    parameter [1:0]   WTSEL_VAL  = 2'b01
) (
    input  wire                  clk,
    input  wire                  ceb,
    input  wire                  web,
    input  wire [ADDR_WIDTH-1:0] addr,
    input  wire [WIDTH-1:0]      d,
    output wire [WIDTH-1:0]      q
);
    wire pudelay_unused;

    sram_sp_model #(
        .WIDTH     (WIDTH),
        .DEPTH     (DEPTH),
        .ADDR_WIDTH(ADDR_WIDTH)
    ) u_mem (
        .SLP    (1'b0),
        .DSLP   (1'b0),
        .SD     (1'b0),
        .PUDELAY(pudelay_unused),
        .CLK    (clk),
        .CEB    (ceb),
        .WEB    (web),
        .A      (addr),
        .D      (d),
        .BWEB   ({WIDTH{1'b0}}),
        .RTSEL  (RTSEL_VAL),
        .WTSEL  (WTSEL_VAL),
        .Q      (q)
    );
endmodule

`default_nettype wire
