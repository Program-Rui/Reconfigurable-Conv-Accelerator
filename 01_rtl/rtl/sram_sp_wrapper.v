`default_nettype none

// Single-port SRAM wrapper built from several SRAM macros
// (docs/architecture_plan.md sections 9.1 and 9.1.1).
// Every SRAM in the design is instantiated through this module; the rest of
// the design only sees ceb / web / addr / d / q (active-low enables, one
// cycle read latency, q holds the last read word), whatever the tiling.
//
// Tiling:
//   main banks : MAIN_ROWS banks of COLS macros of MACRO_WORDS x MACRO_BITS,
//                side by side; unused top bits are written as 0 and dropped
//   tail bank  : optional (TAIL_WORDS > 0) bank number MAIN_ROWS made of
//                TAIL_COLS macros of TAIL_WORDS x TAIL_BITS, holding words
//                DEPTH-TAIL_WORDS .. DEPTH-1; requires
//                DEPTH - TAIL_WORDS = MAIN_ROWS * MACRO_WORDS and
//                TAIL_WORDS <= MACRO_WORDS
//   bank       : addr[ADDR_WIDTH-1:MACRO_ADDR_WIDTH]; only the addressed bank
//                is enabled, out-of-range addresses enable nothing
//   q          : Q of the bank read last (bank number registered on reads)
// Each macro is an sram_sp_macro (behavioral model, or the ADFP macro when
// ADFP_SRAM is defined).
module sram_sp_wrapper #(
    parameter integer WIDTH            = 64,
    parameter integer DEPTH            = 1024,
    parameter integer ADDR_WIDTH       = 10,
    parameter integer MACRO_WORDS      = 512,
    parameter integer MACRO_BITS       = 45,
    parameter integer MACRO_ADDR_WIDTH = 9,
    parameter integer TAIL_WORDS       = 0,
    parameter integer TAIL_BITS        = 64,
    parameter integer TAIL_ADDR_WIDTH  = 7,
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
    localparam integer HAS_TAIL  = (TAIL_WORDS > 0) ? 1 : 0;
    localparam integer MAIN_ROWS = HAS_TAIL ? (DEPTH - TAIL_WORDS) / MACRO_WORDS
                                            : (DEPTH + MACRO_WORDS - 1) / MACRO_WORDS;
    localparam integer ROWS      = MAIN_ROWS + HAS_TAIL;
    localparam integer COLS      = (WIDTH + MACRO_BITS - 1) / MACRO_BITS;
    localparam integer TAIL_COLS = (WIDTH + TAIL_BITS - 1) / TAIL_BITS;
    localparam integer BANK_BITS = ADDR_WIDTH - MACRO_ADDR_WIDTH;

    wire [ROWS*WIDTH-1:0] q_rows;     // bank i at [i*WIDTH +: WIDTH]
    wire [ROWS-1:0]       bank_ceb;

    genvar i, j;
    generate
        // ------------------------------------------------------------ bank select
        if (BANK_BITS == 0) begin : ONE_BANK
            assign bank_ceb = ceb;
            assign q        = q_rows[WIDTH-1:0];
        end else begin : BANKS
            wire [BANK_BITS-1:0] bank = addr[ADDR_WIDTH-1:MACRO_ADDR_WIDTH];
            reg  [BANK_BITS-1:0] bank_q;

            for (i = 0; i < MAIN_ROWS; i = i + 1) begin : SEL
                assign bank_ceb[i] = ceb | (bank != i);
            end

            if (HAS_TAIL) begin : TAIL_SEL
                wire tail_hit;
                if (TAIL_ADDR_WIDTH < MACRO_ADDR_WIDTH) begin : PART
                    assign tail_hit = (bank == MAIN_ROWS) &&
                                      (addr[MACRO_ADDR_WIDTH-1:TAIL_ADDR_WIDTH] == 0);
                end else begin : FULL
                    assign tail_hit = (bank == MAIN_ROWS);
                end
                assign bank_ceb[MAIN_ROWS] = ceb | ~tail_hit;
            end

            // Updated on reads only, so q holds like a single macro.
            always @(posedge clk) begin
                if (!ceb && web)
                    bank_q <= bank;
            end

            assign q = q_rows[bank_q*WIDTH +: WIDTH];
        end

        // ------------------------------------------------------------ main banks
        for (i = 0; i < MAIN_ROWS; i = i + 1) begin : ROW
            wire [COLS*MACRO_BITS-1:0] d_pad = d;
            wire [COLS*MACRO_BITS-1:0] q_pad;

            for (j = 0; j < COLS; j = j + 1) begin : COL
                sram_sp_macro #(
                    .WORDS     (MACRO_WORDS),
                    .BITS      (MACRO_BITS),
                    .ADDR_WIDTH(MACRO_ADDR_WIDTH),
                    .RTSEL_VAL (RTSEL_VAL),
                    .WTSEL_VAL (WTSEL_VAL)
                ) u_macro (
                    .clk (clk),
                    .ceb (bank_ceb[i]),
                    .web (web),
                    .addr(addr[MACRO_ADDR_WIDTH-1:0]),
                    .d   (d_pad[j*MACRO_BITS +: MACRO_BITS]),
                    .q   (q_pad[j*MACRO_BITS +: MACRO_BITS])
                );
            end

            assign q_rows[i*WIDTH +: WIDTH] = q_pad[WIDTH-1:0];
        end

        // ------------------------------------------------------------ tail bank
        if (HAS_TAIL) begin : TAIL
            wire [TAIL_COLS*TAIL_BITS-1:0] d_pad = d;
            wire [TAIL_COLS*TAIL_BITS-1:0] q_pad;

            for (j = 0; j < TAIL_COLS; j = j + 1) begin : COL
                sram_sp_macro #(
                    .WORDS     (TAIL_WORDS),
                    .BITS      (TAIL_BITS),
                    .ADDR_WIDTH(TAIL_ADDR_WIDTH),
                    .RTSEL_VAL (RTSEL_VAL),
                    .WTSEL_VAL (WTSEL_VAL)
                ) u_macro (
                    .clk (clk),
                    .ceb (bank_ceb[MAIN_ROWS]),
                    .web (web),
                    .addr(addr[TAIL_ADDR_WIDTH-1:0]),
                    .d   (d_pad[j*TAIL_BITS +: TAIL_BITS]),
                    .q   (q_pad[j*TAIL_BITS +: TAIL_BITS])
                );
            end

            assign q_rows[MAIN_ROWS*WIDTH +: WIDTH] = q_pad[WIDTH-1:0];
        end
    endgenerate
endmodule

`default_nettype wire
