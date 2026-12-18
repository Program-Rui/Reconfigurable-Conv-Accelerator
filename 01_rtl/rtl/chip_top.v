`default_nettype none

// Chip top, level 3: pad ring around conv_acc_io (docs/chip_io_plan.md
// section 5). Structural only: ADFP stdio pads and the IO interface.
//
// Signal pads are PDCDG (bidirectional) used one way:
//   input  pad : OEN = 1, IE = 1, I = 0, C -> core
//   output pad : OEN = 0, IE = 0, I <- core, C unused
// Side and orientation (_H left / right, _V top / bottom, to be confirmed with
// the LEF sizes), 16 pads per side including one PVDD1CDGM (core VDD) and one
// PVDD2CDGM (IO VDDPST):
//   left   : clk, rst_n, start, in_valid, in_cmd[1:0], in_data[7:0]
//   bottom : in_data[15:8], busy, out_valid, out_data[3:0]
//   right  : out_data[17:4]
//   top    : out_data[31:18]
// Corner and filler cells are added in APR.
module chip_top (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,
    input  wire        in_valid,
    input  wire [1:0]  in_cmd,
    input  wire [15:0] in_data,
    output wire        busy,
    output wire        out_valid,
    output wire [31:0] out_data
);
    // core side of the pads
    wire        clk_c, rst_n_c, start_c, in_valid_c;
    wire [1:0]  in_cmd_c;
    wire [15:0] in_data_c;
    wire        busy_c, out_valid_c;
    wire [31:0] out_data_c;

    // ---------------------------------------------------------------- left
    PDCDG_H u_pad_clk      (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(clk_c),      .PAD(clk));
    PDCDG_H u_pad_rst_n    (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(rst_n_c),    .PAD(rst_n));
    PDCDG_H u_pad_start    (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(start_c),    .PAD(start));
    PDCDG_H u_pad_in_valid (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(in_valid_c), .PAD(in_valid));
    PDCDG_H u_pad_in_cmd_0 (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(in_cmd_c[0]), .PAD(in_cmd[0]));
    PDCDG_H u_pad_in_cmd_1 (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(in_cmd_c[1]), .PAD(in_cmd[1]));
    PVDD1CDGM_H u_pad_vdd_left    ();
    PVDD2CDGM_H u_pad_vddpst_left ();

    // ---------------------------------------------------------------- bottom
    PDCDG_V u_pad_busy      (.I(busy_c),      .OEN(1'b0), .IE(1'b0), .C(), .PAD(busy));
    PDCDG_V u_pad_out_valid (.I(out_valid_c), .OEN(1'b0), .IE(1'b0), .C(), .PAD(out_valid));
    PVDD1CDGM_V u_pad_vdd_bottom    ();
    PVDD2CDGM_V u_pad_vddpst_bottom ();

    // ---------------------------------------------------------------- right / top
    PVDD1CDGM_H u_pad_vdd_right    ();
    PVDD2CDGM_H u_pad_vddpst_right ();
    PVDD1CDGM_V u_pad_vdd_top      ();
    PVDD2CDGM_V u_pad_vddpst_top   ();

    // ---------------------------------------------------------------- buses
    genvar i;
    generate
        // in_data[7:0] left, in_data[15:8] bottom
        for (i = 0; i < 16; i = i + 1) begin : IN_DATA
            if (i < 8) begin : L
                PDCDG_H u_pad (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(in_data_c[i]), .PAD(in_data[i]));
            end else begin : B
                PDCDG_V u_pad (.I(1'b0), .OEN(1'b1), .IE(1'b1), .C(in_data_c[i]), .PAD(in_data[i]));
            end
        end

        // out_data[3:0] bottom, [17:4] right, [31:18] top
        for (i = 0; i < 32; i = i + 1) begin : OUT_DATA
            if (i < 4 || i >= 18) begin : V
                PDCDG_V u_pad (.I(out_data_c[i]), .OEN(1'b0), .IE(1'b0), .C(), .PAD(out_data[i]));
            end else begin : H
                PDCDG_H u_pad (.I(out_data_c[i]), .OEN(1'b0), .IE(1'b0), .C(), .PAD(out_data[i]));
            end
        end
    endgenerate

    // ---------------------------------------------------------------- IO interface + core
    conv_acc_io u_io (
        .clk      (clk_c),
        .rst_n    (rst_n_c),
        .start    (start_c),
        .in_valid (in_valid_c),
        .in_cmd   (in_cmd_c),
        .in_data  (in_data_c),
        .busy     (busy_c),
        .out_valid(out_valid_c),
        .out_data (out_data_c)
    );
endmodule

`default_nettype wire
