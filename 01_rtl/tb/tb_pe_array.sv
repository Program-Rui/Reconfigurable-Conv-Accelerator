`timescale 1ns/1ps

// Unit test for pe_array: tiles of C[N][N] = A[N][RED] x B[RED][N].
// Run: cd 01_rtl && bash run_rtl.sh pe_array
// Feeding follows docs/architecture_plan.md: row r receives reduction step s
// at cycle s+r together with its first flag (s == 0), column c receives step s
// at cycle s+c. After the last step reaches PE(N-1,N-1), drain is held for N
// cycles and acc_bottom shows rows N-1 .. 0, one per cycle.
// Each case prints one PASS/FAIL line (plus up to 3 mismatches); the last line
// is the summary banner.

module array_case #(
    parameter string  NAME      = "arr",
    parameter integer N         = 8,
    parameter integer DW        = 8,
    parameter integer AW        = 32,
    parameter integer RED       = 8,     // reduction length per tile
    parameter integer TILES     = 3,
    parameter integer KIND      = 0,     // 0: random, 1: INT extremes only
    parameter integer MID_RESET = 0,     // 1: abort the first tile with an async reset
    parameter integer SEED      = 1
) (
    input  logic clk,
    input  logic start,
    output logic done,
    output logic pass
);
    logic                  rst_n, drain;
    logic [N*DW-1:0]       ifmap_left, weight_top;
    logic [N-1:0]          first_left;
    wire  [N*AW-1:0]       acc_bottom;

    pe_array #(.N(N), .DATA_WIDTH(DW), .ACC_WIDTH(AW)) dut (
        .clk(clk), .rst_n(rst_n),
        .ifmap_left(ifmap_left), .first_left(first_left),
        .weight_top(weight_top), .drain(drain),
        .acc_bottom(acc_bottom)
    );

    logic signed [DW-1:0] a_mem [0:N-1][0:RED-1];
    logic signed [DW-1:0] b_mem [0:RED-1][0:N-1];
    logic signed [AW-1:0] c_exp [0:N-1][0:N-1];

    integer seed, mismatches, cycles, tiles_checked;
    string  msgs [0:2];

    function automatic logic signed [DW-1:0] rand_data(inout integer s);
        integer r;
        r = $random(s);
        if (KIND == 1)
            rand_data = r[0] ? {1'b0, {(DW-1){1'b1}}} : {1'b1, {(DW-1){1'b0}}};
        else
            rand_data = r[DW-1:0];
    endfunction

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    task automatic make_tile;
        integer r, c, k;
        longint sum;
        for (r = 0; r < N; r = r + 1)
            for (k = 0; k < RED; k = k + 1)
                a_mem[r][k] = rand_data(seed);
        for (k = 0; k < RED; k = k + 1)
            for (c = 0; c < N; c = c + 1)
                b_mem[k][c] = rand_data(seed);
        for (r = 0; r < N; r = r + 1)
            for (c = 0; c < N; c = c + 1) begin
                sum = 0;
                for (k = 0; k < RED; k = k + 1)
                    sum = sum + longint'(a_mem[r][k]) * longint'(b_mem[k][c]);
                c_exp[r][c] = sum[AW-1:0];
            end
    endtask

    task automatic idle_inputs;
        ifmap_left = '0; weight_top = '0; first_left = '0; drain = 1'b0;
    endtask

    // Drive cycle t of the skewed feed (inputs change at the falling edge).
    task automatic feed_cycle(input integer t);
        integer r, c, s;
        @(negedge clk);
        idle_inputs();
        for (r = 0; r < N; r = r + 1) begin
            s = t - r;
            if (s >= 0 && s < RED) begin
                ifmap_left[r*DW +: DW] = a_mem[r][s];
                first_left[r]          = (s == 0);
            end
        end
        for (c = 0; c < N; c = c + 1) begin
            s = t - c;
            if (s >= 0 && s < RED)
                weight_top[c*DW +: DW] = b_mem[s][c];
        end
        @(posedge clk); #1;
        cycles = cycles + 1;
    endtask

    task automatic run_tile(input integer tile);
        integer t, d, c, row;
        logic signed [AW-1:0] got;
        make_tile();
        for (t = 0; t < RED + 2*(N-1); t = t + 1)
            feed_cycle(t);
        for (d = 0; d < N; d = d + 1) begin
            @(negedge clk);
            idle_inputs();
            drain = 1'b1;
            #1;
            row = N - 1 - d;
            for (c = 0; c < N; c = c + 1) begin
                got = acc_bottom[c*AW +: AW];
                if (got !== c_exp[row][c])
                    note($sformatf("tile %0d row %0d col %0d: got %0d exp %0d",
                                   tile, row, c, got, c_exp[row][c]));
            end
            @(posedge clk); #1;
            cycles = cycles + 1;
        end
        tiles_checked = tiles_checked + 1;
    endtask

    integer tile, gap, g;
    initial begin
        done = 0; pass = 0; seed = SEED; mismatches = 0; cycles = 0; tiles_checked = 0;
        rst_n = 1; idle_inputs();
        wait (start === 1'b1);
        @(negedge clk); rst_n = 0;
        @(negedge clk); rst_n = 1;

        if (MID_RESET) begin
            // Start a tile, reset asynchronously half way, never drain it.
            make_tile();
            for (g = 0; g < (RED + 2*(N-1)) / 2; g = g + 1)
                feed_cycle(g);
            #2; rst_n = 0; #1;
            @(negedge clk); idle_inputs(); rst_n = 1;
        end

        for (tile = 0; tile < TILES; tile = tile + 1) begin
            run_tile(tile);
            // Random idle gap: zeros keep streaming, accumulators drift freely.
            gap = $random(seed) & 3;
            for (g = 0; g < gap; g = g + 1) begin
                @(negedge clk); idle_inputs();
                @(posedge clk); #1;
                cycles = cycles + 1;
            end
        end

        pass = (mismatches == 0) && (tiles_checked == TILES);
        if (pass)
            $display("PASS %s : N=%0d RED=%0d tiles=%0d mismatches=0 cycles=%0d",
                     NAME, N, RED, tiles_checked, cycles);
        else begin
            $display("FAIL %s : N=%0d RED=%0d tiles=%0d mismatches=%0d cycles=%0d",
                     NAME, N, RED, tiles_checked, mismatches, cycles);
            for (g = 0; g < 3 && g < mismatches; g = g + 1)
                $display("     %s", msgs[g]);
        end
        done = 1;
    end
endmodule

module tb_pe_array;
    localparam integer NUM_CASES = 8;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    wire [NUM_CASES-1:0] done, pass;

    array_case #(.NAME("arr_red1"),         .RED(1),   .TILES(3), .SEED(101)) c0 (.clk(clk), .start(1'b1),    .done(done[0]), .pass(pass[0]));
    array_case #(.NAME("arr_red8_pw"),      .RED(8),   .TILES(4), .SEED(102)) c1 (.clk(clk), .start(done[0]), .done(done[1]), .pass(pass[1]));
    array_case #(.NAME("arr_red72_std"),    .RED(72),  .TILES(3), .SEED(103)) c2 (.clk(clk), .start(done[1]), .done(done[2]), .pass(pass[2]));
    array_case #(.NAME("arr_red288_max"),   .RED(288), .TILES(2), .SEED(104)) c3 (.clk(clk), .start(done[2]), .done(done[3]), .pass(pass[3]));
    array_case #(.NAME("arr_extreme"),      .RED(288), .TILES(2), .KIND(1), .SEED(105)) c4 (.clk(clk), .start(done[3]), .done(done[4]), .pass(pass[4]));
    array_case #(.NAME("arr_mid_reset"),    .RED(72),  .TILES(2), .MID_RESET(1), .SEED(106)) c5 (.clk(clk), .start(done[4]), .done(done[5]), .pass(pass[5]));
    array_case #(.NAME("arr_n3_aw20_wrap"), .N(3), .AW(20), .RED(40), .TILES(3), .SEED(107)) c6 (.clk(clk), .start(done[5]), .done(done[6]), .pass(pass[6]));
    array_case #(.NAME("arr_n1"),           .N(1), .RED(5),   .TILES(3), .SEED(108)) c7 (.clk(clk), .start(done[6]), .done(done[7]), .pass(pass[7]));

    integer i, fails;
    initial begin
        wait (&done);
        fails = 0;
        for (i = 0; i < NUM_CASES; i = i + 1)
            if (!pass[i]) fails = fails + 1;
        if (fails == 0)
            $display("ALL %0d TESTS PASSED (tb_pe_array)", NUM_CASES);
        else
            $display("%0d OF %0d TESTS FAILED (tb_pe_array)", fails, NUM_CASES);
        $finish;
    end

    initial begin
        #5000000;
        $display("FAIL tb_pe_array : TIMEOUT");
        $finish;
    end
endmodule
