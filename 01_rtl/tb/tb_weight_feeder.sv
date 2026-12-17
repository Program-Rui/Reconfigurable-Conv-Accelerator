`timescale 1ns/1ps

// Unit test for weight_feeder + WEIGHT SRAM.
// Run: cd 01_rtl && bash run_rtl.sh weight_feeder
//
// For every layer of the test matrix (00_sim/test_cases.py) the testbench
// writes random words into the used part of the WEIGHT SRAM, plays the tile
// sequence of the controller (pixel tiles outer, channel tiles inner, 0..3
// random idle cycles between tiles, 0 = back-to-back) with step_valid high in
// T0+1 .. T0+RED as ifmap_feeder.issue_valid would be, and checks every cycle:
//   * weight_top of all 8 columns: column c presents step s of the tile
//     started at T0 in cycle T0+4+s+c (DW: only column s mod 8, others 0)
//   * the SRAM address of every read (step s is read in cycle T0+2+s) and the
//     total number of reads
// One line per case; +verbose prints the layer parameters.
module tb_weight_feeder;
    localparam integer N         = 8;
    localparam integer LAT       = 4;
    localparam integer MAX_TILES = 128;
    localparam integer DEPTH     = 1152;
    localparam integer MODE_STD  = 0;
    localparam integer MODE_DW   = 1;
    localparam integer MODE_PW   = 2;

    logic clk = 1'b0;
    always #5 clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------- DUT + SRAM
    logic        rst_n;
    logic        cfg_dw;
    logic        tile_start, tile_new_pt, step_valid;
    wire         feed_ceb;
    wire  [10:0] feed_addr;
    wire  [63:0] sram_q;
    wire  [63:0] weight_top;

    logic        host_we;
    logic [10:0] host_addr;
    logic [63:0] host_wdata;

    weight_feeder dut (
        .clk(clk), .rst_n(rst_n), .cfg_dw(cfg_dw),
        .tile_start(tile_start), .tile_new_pt(tile_new_pt), .step_valid(step_valid),
        .sram_ceb(feed_ceb), .sram_addr(feed_addr), .sram_q(sram_q),
        .weight_top(weight_top)
    );

    sram_sp_wrapper #(.WIDTH(64), .DEPTH(DEPTH), .ADDR_WIDTH(11)) u_sram (
        .clk (clk),
        .ceb (host_we ? 1'b0 : feed_ceb),
        .web (~host_we),
        .addr(host_we ? host_addr : feed_addr),
        .d   (host_wdata),
        .q   (sram_q)
    );

    // ------------------------------------------------------------- layer state
    integer L_mode, L_cg, L_pt, L_ot, L_red, L_words;
    logic [63:0] wmem [0:DEPTH-1];

    integer t_T0 [0:MAX_TILES-1];
    integer t_ot [0:MAX_TILES-1];
    integer n_started;

    integer seed;
    integer mismatches, reads, exp_reads;
    string  msgs [0:2];

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    // Word address of step s in channel tile ot.
    function automatic integer step_addr(input integer ot, input integer s);
        step_addr = (L_mode == MODE_DW) ? ot * 9 + s / N : ot * L_red + s;
    endfunction

    // ------------------------------------------------------------- per-cycle check
    task automatic check_cycle;
        integer i, c, s, ea;
        logic [7:0] e;
        bit   exp_rd;
        exp_rd = 0;
        ea     = 0;
        for (i = n_started - 1; i >= 0 && i >= n_started - 4; i = i - 1) begin
            s = cyc - t_T0[i] - 2;
            if (s >= 0 && s < L_red) begin
                exp_rd = 1;
                ea     = step_addr(t_ot[i], s);
            end
        end
        if (feed_ceb === 1'b0) begin
            reads = reads + 1;
            if (!exp_rd)
                note($sformatf("cycle %0d: unexpected read at %0d", cyc, feed_addr));
            else if (feed_addr !== ea[10:0])
                note($sformatf("cycle %0d: read addr %0d exp %0d", cyc, feed_addr, ea));
        end else if (feed_ceb !== 1'b1) begin
            note($sformatf("cycle %0d: sram_ceb is X", cyc));
        end else if (exp_rd) begin
            note($sformatf("cycle %0d: missing read of addr %0d", cyc, ea));
        end

        for (c = 0; c < N; c = c + 1) begin
            e = 8'h00;
            for (i = n_started - 1; i >= 0 && i >= n_started - 4; i = i - 1) begin
                s = cyc - t_T0[i] - LAT - c;
                if (s >= 0 && s < L_red) begin
                    e = wmem[step_addr(t_ot[i], s)][c*8 +: 8];
                    if (L_mode == MODE_DW && (s % N) != c) e = 8'h00;
                end
            end
            if (weight_top[c*8 +: 8] !== e)
                note($sformatf("cycle %0d col %0d: got %h exp %h",
                               cyc, c, weight_top[c*8 +: 8], e));
        end
    endtask

    // ------------------------------------------------------------- layer helpers
    task automatic set_layer(input integer mode, input integer h, input integer w,
                             input integer cin, input integer cout, input integer pad);
        integer k, oh, ow;
        L_mode = mode;
        k      = (mode == MODE_PW) ? 1 : 3;
        oh     = h + 2 * pad - k + 1;
        ow     = w + 2 * pad - k + 1;
        L_cg   = (cin + N - 1) / N;
        L_pt   = (oh * ow + N - 1) / N;
        L_ot   = (mode == MODE_DW) ? L_cg : (cout + N - 1) / N;
        L_red  = (mode == MODE_DW) ? 9 * N : k * k * N * L_cg;
        L_words = (mode == MODE_DW) ? 9 * L_cg : L_ot * L_red;
        cfg_dw = (mode == MODE_DW);
    endtask

    task automatic load_weights(input integer kind);
        integer a, i;
        for (a = 0; a < L_words; a = a + 1) begin
            for (i = 0; i < N; i = i + 1)
                wmem[a][i*8 +: 8] = (kind == 1) ? (($random(seed) & 1) ? 8'h7F : 8'h80)
                                                : 8'($random(seed));
            @(negedge clk);
            host_we    = 1'b1;
            host_addr  = a[10:0];
            host_wdata = wmem[a];
        end
        @(negedge clk);
        host_we = 1'b0;
    endtask

    // Plays all tiles of the layer. With abort_at >= 0 the run is cut by an
    // asynchronous reset abort_at cycles after the first tile_start and nothing
    // is checked.
    task automatic play_layer(input integer abort_at, output integer cycles);
        integer t, ot, next_start, first_cyc, end_cyc;
        bit check;
        check      = (abort_at < 0);
        n_started  = 0;
        reads      = 0;
        exp_reads  = 0;
        t          = 0;
        @(negedge clk);
        next_start = cyc;
        first_cyc  = cyc;
        end_cyc    = 0;
        forever begin
            tile_start = 1'b0;
            step_valid = (n_started > 0) && (cyc >= t_T0[n_started-1] + 1)
                                         && (cyc <= t_T0[n_started-1] + L_red);
            if (t < L_pt * L_ot && cyc == next_start) begin
                ot = t % L_ot;
                tile_start  = 1'b1;
                tile_new_pt = (ot == 0);
                t_T0[n_started] = cyc;
                t_ot[n_started] = ot;
                n_started  = n_started + 1;
                exp_reads  = exp_reads + L_red;
                next_start = cyc + L_red + ($random(seed) & 3);
                t = t + 1;
                if (t == L_pt * L_ot) end_cyc = cyc + L_red + LAT + N + 2;
            end
            #1;
            if (check) check_cycle();
            if (!check && cyc == first_cyc + abort_at) begin
                #2 rst_n = 1'b0;
                @(negedge clk);
                tile_start = 1'b0;
                step_valid = 1'b0;
                rst_n = 1'b1;
                repeat (12) @(negedge clk);
                break;
            end
            if (end_cyc != 0 && cyc >= end_cyc) break;
            @(negedge clk);
        end
        step_valid = 1'b0;
        cycles = cyc - first_cyc;
    endtask

    integer num_cases = 0;
    integer num_fail  = 0;

    task automatic run_case(input string name, input integer mode, input integer h,
                            input integer w, input integer cin, input integer cout,
                            input integer pad, input integer kind, input integer abort_at);
        integer cycles, i;
        mismatches = 0;
        set_layer(mode, h, w, cin, cout, pad);
        load_weights(kind);
        if ($test$plusargs("verbose"))
            $display("     %s: mode=%0d tiles=%0d RED=%0d words=%0d",
                     name, mode, L_pt * L_ot, L_red, L_words);
        if (abort_at >= 0) play_layer(abort_at, cycles);
        play_layer(-1, cycles);
        if (reads != exp_reads)
            note($sformatf("SRAM reads %0d exp %0d", reads, exp_reads));
        num_cases = num_cases + 1;
        if (mismatches == 0) begin
            $display("PASS %s : tiles=%0d reads=%0d mismatches=0 cycles=%0d",
                     name, L_pt * L_ot, reads, cycles);
        end else begin
            num_fail = num_fail + 1;
            $display("FAIL %s : tiles=%0d mismatches=%0d cycles=%0d",
                     name, L_pt * L_ot, mismatches, cycles);
            for (i = 0; i < 3 && i < mismatches; i = i + 1)
                $display("     %s", msgs[i]);
        end
    endtask

    initial begin
        seed = 2027;
        rst_n = 1'b0; host_we = 1'b0; host_addr = '0; host_wdata = '0;
        tile_start = 1'b0; tile_new_pt = 1'b0; step_valid = 1'b0;
        set_layer(MODE_STD, 5, 5, 4, 8, 0);
        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        repeat (12) @(negedge clk);

        //        name           mode      H   W  Cin Cout pad kind abort
        run_case("pdf_std",     MODE_STD,  5,  5,  4,  8, 0, 0, -1);
        run_case("pdf_dw",      MODE_DW,   5,  5,  4,  4, 0, 0, -1);
        run_case("pdf_pw",      MODE_PW,   5,  5,  4,  8, 0, 0, -1);
        run_case("base_std",    MODE_STD,  8,  8,  8,  8, 1, 0, -1);
        run_case("base_dw",     MODE_DW,   8,  8,  8,  8, 1, 0, -1);
        run_case("base_pw",     MODE_PW,   8,  8,  8,  8, 0, 0, -1);
        run_case("narrow_std",  MODE_STD,  3,  7,  5,  3, 1, 0, -1);
        run_case("narrow_dw",   MODE_DW,   3,  7,  5,  5, 1, 0, -1);
        run_case("narrow_pw",   MODE_PW,   3,  7,  5,  3, 0, 0, -1);
        run_case("odd_ch_std",  MODE_STD,  6,  6, 12, 13, 1, 0, -1);
        run_case("odd_ch_dw",   MODE_DW,   6,  6, 12, 12, 1, 0, -1);
        run_case("odd_ch_pw",   MODE_PW,   6,  6, 12, 13, 0, 0, -1);
        run_case("max_std",     MODE_STD, 16, 16, 32, 32, 1, 0, -1);
        run_case("max_dw",      MODE_DW,  16, 16, 32, 32, 1, 0, -1);
        run_case("max_pw",      MODE_PW,  16, 16, 32, 32, 0, 0, -1);
        run_case("tiny_std",    MODE_STD,  3,  3,  1,  1, 0, 0, -1);
        run_case("tiny_dw",     MODE_DW,   1,  1,  3,  3, 1, 0, -1);
        run_case("tiny_pw",     MODE_PW,   1,  1,  1,  1, 0, 0, -1);
        run_case("extreme_std", MODE_STD,  4,  4,  8,  8, 1, 1, -1);
        run_case("extreme_dw",  MODE_DW,   4,  4,  8,  8, 1, 1, -1);
        run_case("extreme_pw",  MODE_PW,   4,  4, 32,  8, 0, 1, -1);
        // reset in the middle of a tile, then the whole layer again
        run_case("reset_mid",   MODE_STD,  6,  6, 12, 13, 1, 0, 150);

        if (num_fail == 0)
            $display("ALL %0d TESTS PASSED (tb_weight_feeder)", num_cases);
        else
            $display("%0d OF %0d TESTS FAILED (tb_weight_feeder)", num_fail, num_cases);
        $finish;
    end

    initial begin
        #20000000;
        $display("FAIL tb_weight_feeder : TIMEOUT");
        $finish;
    end
endmodule
