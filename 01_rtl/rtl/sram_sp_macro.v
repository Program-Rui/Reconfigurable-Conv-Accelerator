`default_nettype none

// One single-port SRAM macro of WORDS x BITS (docs/architecture_plan.md section 9).
//   default           : pin-compatible behavioral model in 01_rtl/sim_model/
//   `define ADFP_SRAM : the ADFP single-port (TS1N) macro of that size
//                         512x45 -> TS1N16ADFPCLLLVTA512X45M4SWSHOD
//                         128x64 -> TS1N16ADFPCLLLVTA128X64M4SWSHOD
//                       any other size instantiates a module that does not
//                       exist, so elaboration stops instead of silently
//                       building something else.
// Tie-offs: SLP / DSLP / SD = 0 (no power management), BWEB = 0 (whole-word
// writes), RTSEL / WTSEL from parameters (datasheet value not found yet),
// PUDELAY unconnected.
module sram_sp_macro #(
    parameter integer WORDS      = 512,
    parameter integer BITS       = 45,
    parameter integer ADDR_WIDTH = 9,
    parameter [1:0]   RTSEL_VAL  = 2'b01,
    parameter [1:0]   WTSEL_VAL  = 2'b01
) (
    input  wire                  clk,
    input  wire                  ceb,
    input  wire                  web,
    input  wire [ADDR_WIDTH-1:0] addr,
    input  wire [BITS-1:0]       d,
    output wire [BITS-1:0]       q
);
    wire pudelay_unused;

`define SRAM_SP_PINS \
        .SLP    (1'b0), \
        .DSLP   (1'b0), \
        .SD     (1'b0), \
        .PUDELAY(pudelay_unused), \
        .CLK    (clk), \
        .CEB    (ceb), \
        .WEB    (web), \
        .A      (addr), \
        .D      (d), \
        .BWEB   ({BITS{1'b0}}), \
        .RTSEL  (RTSEL_VAL), \
        .WTSEL  (WTSEL_VAL), \
        .Q      (q)

    generate
`ifdef ADFP_SRAM
        if (WORDS == 512 && BITS == 45) begin : M512X45
            TS1N16ADFPCLLLVTA512X45M4SWSHOD u_mem (`SRAM_SP_PINS);
        end else if (WORDS == 128 && BITS == 64) begin : M128X64
            TS1N16ADFPCLLLVTA128X64M4SWSHOD u_mem (`SRAM_SP_PINS);
        end else begin : NO_MACRO
            adfp_sram_size_not_available u_mem ();
        end
`else
        if (1) begin : MODEL
            sram_sp_model #(
                .WIDTH     (BITS),
                .DEPTH     (WORDS),
                .ADDR_WIDTH(ADDR_WIDTH)
            ) u_mem (`SRAM_SP_PINS);
        end
`endif
    endgenerate

`undef SRAM_SP_PINS
endmodule

`default_nettype wire
