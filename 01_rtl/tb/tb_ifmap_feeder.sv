`timescale 1ns/1ps

// Unit test for ifmap_feeder + IFMAP SRAM.
// Run: cd 01_rtl && bash run_rtl.sh ifmap_feeder
//
// For every layer of the test matrix (00_sim/test_cases.py) the testbench
// writes a random feature map into the SRAM through the host side (bytes of
// channels >= Cin hold junk that the feeder must mask), then plays the tile
// sequence of the controller (pixel tiles outer, channel tiles inner, 0..3
// random idle cycles between tiles, 0 = back-to-back) and checks every cycle:
//   * ifmap_left / first_left of all 8 rows against the reference schedule:
//     row r presents step s of the tile started at T0 in cycle T0+4+s+r
//   * issue_valid (T0+1 .. T0+RED) and issue_last (T0+RED)
//   * SRAM reads: only inside the written region, and exactly one per valid
//     (pixel, macro-step) that is not zero padding
// One line per case; +verbose prints the layer parameters.
module tb_ifmap_feeder;
    localparam integer N         = 8;
    localparam integer LAT       = 4;
    localparam integer MAX_TILES = 128;
    localparam integer MODE_STD  = 0;
    localparam integer MODE_DW   = 1;
    localparam integer MODE_PW   = 2;

    logic clk = 1'b0;
    always #5 clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------- DUT + SRAM
    logic        rst_n;
    logic        cfg_k3, cfg_dw, cfg_pad;
    logic [4:0]  cfg_h, cfg_w, cfg_oh, cfg_ow;
    logic [1:0]  cfg_cg_last;
    logic [7:0]  cfg_last_mask;
    logic        layer_start, tile_start, tile_new_pt;
    logic [1:0]  tile_cg;
    wire         issue_valid, issue_last;
    wire         feed_ceb;
    wire  [9:0]  feed_addr;
    wire  [63:0] sram_q;
    wire  [63:0] ifmap_left;
    wire  [7:0]  first_left;

    logic        host_we;
    logic [9:0]  host_addr;
    logic [63:0] host_wdata;

    ifmap_feeder dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_k3(cfg_k3), .cfg_dw(cfg_dw), .cfg_pad(cfg_pad),
        .cfg_h(cfg_h), .cfg_w(cfg_w), .cfg_oh(cfg_oh), .cfg_ow(cfg_ow),
        .cfg_cg_last(cfg_cg_last), .cfg_last_mask(cfg_last_mask),
        .layer_start(layer_start), .tile_start(tile_start),
        .tile_new_pt(tile_new_pt), .tile_cg(tile_cg),
        .issue_valid(issue_valid), .issue_last(issue_last),
        .sram_ceb(feed_ceb), .sram_addr(feed_addr), .sram_q(sram_q),
        .ifmap_left(ifmap_left), .first_left(first_left)
    );

    sram_sp_wrapper #(.WIDTH(64), .DEPTH(1024), .ADDR_WIDTH(10)) u_sram (
        .clk (clk),
        .ceb (host_we ? 1'b0 : feed_ceb),
        .web (~host_we),
        .addr(host_we ? host_addr : feed_addr),
        .d   (host_wdata),
        .q   (sram_q)
    );

    // ------------------------------------------------------------- layer state
    integer L_mode, L_h, L_w, L_cin, L_cout, L_pad, L_k, L_oh, L_ow, L_p;
    integer L_cg, L_pt, L_ot, L_red;
    logic [7:0] fm [0:15][0:15][0:31];

    integer t_T0 [0:MAX_TILES-1];
    integer t_pt [0:MAX_TILES-1];
    integer t_ot [0:MAX_TILES-1];
    integer n_started;

    integer seed;
    integer mismatches, reads, exp_reads;
    string  msgs [0:2];
    string  cur_name;

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    // Kernel tap / channel group of reduction step s in a tile of channel tile ot.
    function automatic void decode_step(input integer ot, input integer s,
                                        output integer cg, output integer m, output integer n);
        integer ks;
        ks = s / N;
        if (L_mode == MODE_DW) begin
            cg = ot;
            m  = ks / 3;
            n  = ks % 3;
        end else begin
            cg = ks / (L_k * L_k);
            m  = (ks % (L_k * L_k)) / L_k;
            n  = ks % L_k;
        end
    endfunction

    // 1 when pixel p of the layer reads the SRAM for tap (m, n).
    function automatic bit tap_reads(input integer p, input integer m, input integer n);
        integer iy, ix;
        tap_reads = 0;
        if (p < L_p) begin
            iy = p / L_ow + m - L_pad;
            ix = p % L_ow + n - L_pad;
            tap_reads = (iy >= 0 && iy < L_h && ix >= 0 && ix < L_w);
        end
    endfunction

    // Expected {first, value} of row r for step s of tile (pt, ot).
    function automatic logic [8:0] ref_row(input integer pt, input integer ot,
                                           input integer r, input integer s);
        integer cg, m, n, p, c;
        logic [7:0] v;
        decode_step(ot, s, cg, m, n);
        p = N * pt + r;
        c = N * cg + s % N;
        v = 8'h00;
        if (c < L_cin && tap_reads(p, m, n))
            v = fm[p / L_ow + m - L_pad][p % L_ow + n - L_pad][c];
        ref_row = {(s == 0), v};
    endfunction

    function automatic integer tile_reads(input integer pt, input integer ot);
        integer r, ks, cg, m, n, cnt;
        cnt = 0;
        for (ks = 0; ks < L_red / N; ks = ks + 1) begin
            decode_step(ot, ks * N, cg, m, n);
            for (r = 0; r < N; r = r + 1)
                if (tap_reads(N * pt + r, m, n)) cnt = cnt + 1;
        end
        tile_reads = cnt;
    endfunction

    // ------------------------------------------------------------- per-cycle check
    task automatic check_cycle;
        integer i, r, s, a_cg, a_y, a_x;
        logic [8:0] e;
        logic exp_valid, exp_last;
        exp_valid = 1'b0;
        exp_last  = 1'b0;
        for (i = n_started - 1; i >= 0 && i >= n_started - 4; i = i - 1) begin
            if (cyc >= t_T0[i] + 1 && cyc <= t_T0[i] + L_red) exp_valid = 1'b1;
            if (cyc == t_T0[i] + L_red) exp_last = 1'b1;
        end
        if (issue_valid !== exp_valid || issue_last !== exp_last)
            note($sformatf("cycle %0d: issue_valid/last %b%b exp %b%b",
                           cyc, issue_valid, issue_last, exp_valid, exp_last));

        if (feed_ceb === 1'b0) begin
            reads = reads + 1;
            a_cg = feed_addr[9:8];
            a_y  = feed_addr[7:4];
            a_x  = feed_addr[3:0];
            if (a_cg >= L_cg || a_y >= L_h || a_x >= L_w)
                note($sformatf("cycle %0d: read outside layer at addr %0h", cyc, feed_addr));
        end else if (feed_ceb !== 1'b1) begin
            note($sformatf("cycle %0d: sram_ceb is X", cyc));
        end

        for (r = 0; r < N; r = r + 1) begin
            e = 9'h000;
            for (i = n_started - 1; i >= 0 && i >= n_started - 4; i = i - 1) begin
                s = cyc - t_T0[i] - LAT - r;
                if (s >= 0 && s < L_red) e = ref_row(t_pt[i], t_ot[i], r, s);
            end
            if ({first_left[r], ifmap_left[r*8 +: 8]} !== e)
                note($sformatf("cycle %0d row %0d: got f=%b %h exp f=%b %h",
                               cyc, r, first_left[r], ifmap_left[r*8 +: 8], e[8], e[7:0]));
        end
    endtask

    // ------------------------------------------------------------- layer helpers
    task automatic set_layer(input integer mode, input integer h, input integer w,
                             input integer cin, input integer cout, input integer pad);
        L_mode = mode; L_h = h; L_w = w; L_cin = cin; L_pad = pad;
        L_cout = (mode == MODE_DW) ? cin : cout;
        L_k    = (mode == MODE_PW) ? 1 : 3;
        L_oh   = h + 2 * pad - L_k + 1;
        L_ow   = w + 2 * pad - L_k + 1;
        L_p    = L_oh * L_ow;
        L_cg   = (cin + N - 1) / N;
        L_pt   = (L_p + N - 1) / N;
        L_ot   = (mode == MODE_DW) ? L_cg : (L_cout + N - 1) / N;
        L_red  = (mode == MODE_DW) ? 9 * N : L_k * L_k * N * L_cg;

        cfg_k3        = (L_k == 3);
        cfg_dw        = (mode == MODE_DW);
        cfg_pad       = pad[0];
        cfg_h         = h[4:0];
        cfg_w         = w[4:0];
        cfg_oh        = L_oh[4:0];
        cfg_ow        = L_ow[4:0];
        cfg_cg_last   = L_cg - 1;
        cfg_last_mask = (cin % N == 0) ? 8'hFF : ((8'h01 << (cin % N)) - 8'h01);
    endtask

    task automatic load_fmap(input integer kind);
        integer y, x, c, cg, i;
        logic [63:0] word;
        for (y = 0; y < L_h; y = y + 1)
            for (x = 0; x < L_w; x = x + 1)
                for (c = 0; c < 32; c = c + 1)
                    fm[y][x][c] = (kind == 1) ? (($random(seed) & 1) ? 8'h7F : 8'h80)
                                              : 8'($random(seed));
        for (cg = 0; cg < L_cg; cg = cg + 1)
            for (y = 0; y < L_h; y = y + 1)
                for (x = 0; x < L_w; x = x + 1) begin
                    for (i = 0; i < N; i = i + 1)   // channels >= Cin: junk
                        word[i*8 +: 8] = (N * cg + i < L_cin) ? fm[y][x][N * cg + i]
                                                             : (8'($random(seed)) | 8'h01);
                    @(negedge clk);
                    host_we    = 1'b1;
                    host_addr  = {cg[1:0], y[3:0], x[3:0]};
                    host_wdata = word;
                end
        @(negedge clk);
        host_we = 1'b0;
    endtask

    // Plays all tiles of the layer. With abort_at >= 0 the run is cut by an
    // asynchronous reset abort_at cycles after the first tile_start and nothing
    // is checked.
    task automatic play_layer(input integer abort_at, output integer cycles);
        integer t, pt, ot, next_start, first_cyc, end_cyc;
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
            tile_start  = 1'b0;
            layer_start = 1'b0;
            if (t < L_pt * L_ot && cyc == next_start) begin
                pt = t / L_ot;
                ot = t % L_ot;
                tile_start  = 1'b1;
                layer_start = (t == 0);
                tile_new_pt = (ot == 0);
                tile_cg     = ot[1:0];
                t_T0[n_started] = cyc;
                t_pt[n_started] = pt;
                t_ot[n_started] = ot;
                n_started  = n_started + 1;
                exp_reads  = exp_reads + tile_reads(pt, ot);
                next_start = cyc + L_red + ($random(seed) & 3);
                t = t + 1;
                if (t == L_pt * L_ot) end_cyc = cyc + L_red + LAT + 2 * N + 2;
            end
            #1;
            if (check) check_cycle();
            if (!check && cyc == first_cyc + abort_at) begin
                #2 rst_n = 1'b0;
                @(negedge clk);
                tile_start = 1'b0;
                layer_start = 1'b0;
                rst_n = 1'b1;
                repeat (12) @(negedge clk);
                break;
            end
            if (end_cyc != 0 && cyc >= end_cyc) break;
            @(negedge clk);
        end
        cycles = cyc - first_cyc;
    endtask

    integer num_cases = 0;
    integer num_fail  = 0;

    task automatic run_case(input string name, input integer mode, input integer h,
                            input integer w, input integer cin, input integer cout,
                            input integer pad, input integer kind, input integer abort_at);
        integer cycles, i;
        cur_name   = name;
        mismatches = 0;
        set_layer(mode, h, w, cin, cout, pad);
        load_fmap(kind);
        if ($test$plusargs("verbose"))
            $display("     %s: mode=%0d %0dx%0dx%0d pad=%0d OH=%0d OW=%0d tiles=%0d RED=%0d",
                     name, mode, h, w, cin, pad, L_oh, L_ow, L_pt * L_ot, L_red);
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
        seed = 2026;
        rst_n = 1'b0; host_we = 1'b0; host_addr = '0; host_wdata = '0;
        layer_start = 1'b0; tile_start = 1'b0; tile_new_pt = 1'b0; tile_cg = '0;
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
            $display("ALL %0d TESTS PASSED (tb_ifmap_feeder)", num_cases);
        else
            $display("%0d OF %0d TESTS FAILED (tb_ifmap_feeder)", num_fail, num_cases);
        $finish;
    end

    initial begin
        #20000000;
        $display("FAIL tb_ifmap_feeder : TIMEOUT");
        $finish;
    end
endmodule
