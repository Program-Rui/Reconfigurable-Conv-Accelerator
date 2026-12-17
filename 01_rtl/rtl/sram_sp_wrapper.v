`default_nettype none

// Single-port SRAM wrapper built from several identical SRAM macros.
// Every SRAM in the design is instantiated through this module; the rest of
// the design only sees ceb / web / addr / d / q (active-low enables, one
// cycle read latency, q holds the last read word), whatever the tiling.
//
// Tiling (docs/architecture_plan.md section 9.1):
//   COLS = ceil(WIDTH / MACRO_BITS)  macros side by side; the unused top bits
//                                    are written as 0 and dropped on read
//   ROWS = ceil(DEPTH / MACRO_WORDS) banks selected by the upper address bits;
//                                    only the addressed bank is enabled
//   q    = Q of the bank read last (bank number registered on every read)
//
// Macro pins follow the ADFP TSMC N16 single-port macros
// (SLP, DSLP, SD, PUDELAY, CLK, CEB, WEB, A, D, BWEB, RTSEL, WTSEL, Q):
//   SLP / DSLP / SD tied 0 (no power management), BWEB tied 0 (whole-word
//   writes), RTSEL / WTSEL from parameters (confirm with the datasheet),
//   PUDELAY unconnected.
// Each macro is the pin-compatible behavioral model in 01_rtl/sim_model/ for
// now; in P5 the module name becomes the ADFP macro of size
// MACRO_WORDS x MACRO_BITS (512x45, 128x64 or 128x32 are available).
module sram_sp_wrapper #(
    parameter integer WIDTH            = 64,
    parameter integer DEPTH            = 1024,
    parameter integer ADDR_WIDTH       = 10,
    parameter integer MACRO_WORDS      = 512,
    parameter integer MACRO_BITS       = 45,
    parameter integer MACRO_ADDR_WIDTH = 9,
    parameter [1:0]   RTSEL_VAL        = 2'b01,
    parameter [1:0]   WTSEL_VAL        = 2'b01
) (
    input  wire                  clk,
    input  wire                  ceb,
    input  wire                  web,
    input  wire [ADDR_WIDTH-1:0] addr,
    input  wire [WIDTH-1:0]      d,
    output wire [WIDTH-1:0]      q
);
    localparam integer COLS      = (WIDTH + MACRO_BITS - 1) / MACRO_BITS;
    localparam integer ROWS      = (DEPTH + MACRO_WORDS - 1) / MACRO_WORDS;
    localparam integer ROW_WIDTH = COLS * MACRO_BITS;
    localparam integer BANK_BITS = ADDR_WIDTH - MACRO_ADDR_WIDTH;

    wire [ROW_WIDTH-1:0]        d_pad;   // zero-extended write data
    wire [ROWS*ROW_WIDTH-1:0]   q_all;   // Q of every bank, bank i at [i*ROW_WIDTH +: ROW_WIDTH]
    wire [ROWS-1:0]             bank_ceb;
    wire [MACRO_ADDR_WIDTH-1:0] a_low = addr[MACRO_ADDR_WIDTH-1:0];

    assign d_pad = d;

    genvar i, j;
    generate
        if (BANK_BITS == 0) begin : ONE_BANK
            assign bank_ceb = ceb;
            assign q        = q_all[WIDTH-1:0];
        end else begin : BANKS
            wire [BANK_BITS-1:0] bank = addr[ADDR_WIDTH-1:MACRO_ADDR_WIDTH];
            reg  [BANK_BITS-1:0] bank_q;

            for (i = 0; i < ROWS; i = i + 1) begin : SEL
                assign bank_ceb[i] = ceb | (bank != i);
            end

            // Updated on reads only, so q holds like a single macro.
            always @(posedge clk) begin
                if (!ceb && web)
                    bank_q <= bank;
            end

            assign q = q_all[bank_q*ROW_WIDTH +: WIDTH];
        end

        for (i = 0; i < ROWS; i = i + 1) begin : ROW
            for (j = 0; j < COLS; j = j + 1) begin : COL
                wire pudelay_unused;

                sram_sp_model #(
                    .WIDTH     (MACRO_BITS),
                    .DEPTH     (MACRO_WORDS),
                    .ADDR_WIDTH(MACRO_ADDR_WIDTH)
                ) u_mem (
                    .SLP    (1'b0),
                    .DSLP   (1'b0),
                    .SD     (1'b0),
                    .PUDELAY(pudelay_unused),
                    .CLK    (clk),
                    .CEB    (bank_ceb[i]),
                    .WEB    (web),
                    .A      (a_low),
                    .D      (d_pad[j*MACRO_BITS +: MACRO_BITS]),
                    .BWEB   ({MACRO_BITS{1'b0}}),
                    .RTSEL  (RTSEL_VAL),
                    .WTSEL  (WTSEL_VAL),
                    .Q      (q_all[i*ROW_WIDTH + j*MACRO_BITS +: MACRO_BITS])
                );
            end
        end
    endgenerate
endmodule

`default_nettype wire
