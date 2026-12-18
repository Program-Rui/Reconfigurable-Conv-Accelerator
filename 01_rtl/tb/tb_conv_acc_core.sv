`timescale 1ns/1ps

// Test of the core (conv_acc_core) against the golden data of 00_sim.
// Prepare: bash 00_sim/gen_golden.sh          (writes 00_sim/golden_data/)
// Run:     cd 01_rtl && bash run_rtl.sh conv_acc_core
// Options (rerun the compiled ./simv): +CASE=<name>, +GOLDEN_DIR=<dir>
//          (default ../00_sim/golden_data)
// GLS:     bash 02_syn/run_gls.sh <period_ns>  (sets TB_CLK_PERIOD, default 10 ns)
//
// Every case of golden_data/case_list.txt:
//   1. loads ifmap_sram.hex / weight_sram.hex through the host ports,
//   2. run 1: start the layer; while busy the testbench keeps writing junk
//      through both host ports, pulses start and changes the cfg inputs
//      (all of it must be ignored),
//   3. run 2: start again in the done cycle (back-to-back, same data).
// Each run checks the 32-bit output stream against the golden values in the
// stream order of docs/chip_io_plan.md section 4.3 (pt, channel tile, pixel
// 8*pt+7 down to 8*pt, valid lanes), the output count (NUM_OUT), out_last on
// the final output (with done in the same cycle), nothing after it, and the
// cycle count sum over tiles of (RED + 18 + N_drain) + 1 from start to done,
// N_drain = valid rows * valid lanes + invalid rows.
// A final case resets the design in the middle of a layer and reruns it.
// One line per case, summary banner last.
module tb_conv_acc_core;
    localparam integer N        = 8;
    localparam integer MAX_OUT  = 16 * 16 * 32;
    localparam integer MODE_STD = 0;
    localparam integer MODE_DW  = 1;
    localparam integer MODE_PW  = 2;

    // Clock period in ns; run_gls.sh sets it to the synthesis period.
`ifndef TB_CLK_PERIOD
`define TB_CLK_PERIOD 10.0
`endif
    logic clk = 1'b0;
    always #(`TB_CLK_PERIOD / 2.0) clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------- DUT
    logic         rst_n;
    logic [1:0]   cfg_mode;
    logic [4:0]   cfg_h, cfg_w;
    logic [5:0]   cfg_cin, cfg_cout;
    logic         cfg_pad;
    logic         start;
    wire          busy, done;
    logic         host_ifmap_we, host_weight_we;
    logic [9:0]   host_ifmap_addr;
    logic [10:0]  host_weight_addr;
    logic [63:0]  host_ifmap_wdata, host_weight_wdata;
    wire          out_valid, out_last;
    wire  [31:0]  out_data;

    conv_acc_core dut (
        .clk(clk), .rst_n(rst_n),
        .cfg_mode(cfg_mode), .cfg_h(cfg_h), .cfg_w(cfg_w),
        .cfg_cin(cfg_cin), .cfg_cout(cfg_cout), .cfg_pad(cfg_pad),
        .start(start), .busy(busy), .done(done),
        .host_ifmap_we(host_ifmap_we), .host_ifmap_addr(host_ifmap_addr),
        .host_ifmap_wdata(host_ifmap_wdata),
        .host_weight_we(host_weight_we), .host_weight_addr(host_weight_addr),
        .host_weight_wdata(host_weight_wdata),
        .out_valid(out_valid), .out_data(out_data), .out_last(out_last)
    );

    // ------------------------------------------------------------- case data
    string       gdir;
    logic [63:0] ifm_img [0:1023];
    logic [63:0] wgt_img [0:1151];
    logic [31:0] gold    [0:MAX_OUT-1];
    integer      order   [0:MAX_OUT-1];   // golden index of the n-th streamed output
    integer      C_mode, C_h, C_w, C_cin, C_cout, C_pad, C_oh, C_ow, C_nout, C_words;
    integer      C_tiles, C_red, C_exp_cycles;

    integer seed;
    integer mismatches;
    string  msgs [0:2];

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    function automatic bit load_case(input string name);
        integer fd, n, k, cg, pt, ot, t, o, r, j, p, lanes, nd, cnt;
        string  dir;
        dir = {gdir, "/", name};
        fd = $fopen({dir, "/config.txt"}, "r");
        if (fd == 0) return 0;
        n = $fscanf(fd, "%d %d %d %d %d %d %d %d %d %d", C_mode, C_h, C_w, C_cin, C_cout,
                    C_pad, C_oh, C_ow, C_nout, C_words);
        $fclose(fd);
        if (n != 10) return 0;
        $readmemh({dir, "/ifmap_sram.hex"}, ifm_img);
        $readmemh({dir, "/weight_sram.hex"}, wgt_img);
        $readmemh({dir, "/golden_out.hex"}, gold, 0, C_nout - 1);
        k       = (C_mode == MODE_PW) ? 1 : 3;
        cg      = (C_cin + N - 1) / N;
        pt      = (C_oh * C_ow + N - 1) / N;
        ot      = (C_mode == MODE_DW) ? cg : (C_cout + N - 1) / N;
        C_red   = (C_mode == MODE_DW) ? 9 * N : k * k * N * cg;
        C_tiles = pt * ot;
        // stream order and cycle count (docs/chip_io_plan.md 4.2, 4.3)
        C_exp_cycles = 1;
        cnt = 0;
        for (t = 0; t < pt; t = t + 1)
            for (o = 0; o < ot; o = o + 1) begin
                lanes = (C_cout - N * o < N) ? C_cout - N * o : N;
                nd = 0;
                for (r = N - 1; r >= 0; r = r - 1) begin
                    p = N * t + r;
                    if (p < C_oh * C_ow) begin
                        nd = nd + lanes;
                        for (j = 0; j < lanes; j = j + 1) begin
                            order[cnt] = p * C_cout + N * o + j;
                            cnt = cnt + 1;
                        end
                    end else begin
                        nd = nd + 1;
                    end
                end
                C_exp_cycles = C_exp_cycles + C_red + 18 + nd;
            end
        return (cnt == C_nout);
    endfunction

    // Write both SRAM images through the host ports (in parallel).
    task automatic host_load;
        integer a;
        for (a = 0; a < 1152; a = a + 1) begin
            @(negedge clk);
            host_ifmap_we     = (a < 1024);
            host_ifmap_addr   = a[9:0];
            host_ifmap_wdata  = ifm_img[a % 1024];
            host_weight_we    = (a < C_words);
            host_weight_addr  = a[10:0];
            host_weight_wdata = wgt_img[a];
        end
        @(negedge clk);
        host_ifmap_we  = 1'b0;
        host_weight_we = 1'b0;
    endtask

    task automatic drive_cfg;
        cfg_mode = C_mode[1:0];
        cfg_h    = C_h[4:0];
        cfg_w    = C_w[4:0];
        cfg_cin  = C_cin[5:0];
        cfg_cout = C_cout[5:0];
        cfg_pad  = C_pad[0];
    endtask

    // Junk on every host-side input while busy; all of it must be ignored.
    task automatic drive_noise;
        host_ifmap_we     = $random(seed);
        host_ifmap_addr   = $random(seed);
        host_ifmap_wdata  = {$random(seed), $random(seed)};
        host_weight_we    = $random(seed);
        host_weight_addr  = $random(seed);
        host_weight_wdata = {$random(seed), $random(seed)};
        start             = (($random(seed) & 15) == 0);
        {cfg_mode, cfg_h, cfg_w, cfg_cin, cfg_cout, cfg_pad} = {$random(seed)};
    endtask

    task automatic quiet_host;
        host_ifmap_we  = 1'b0;
        host_weight_we = 1'b0;
        start          = 1'b0;
    endtask

    // One streamed output: compare with the golden value expected at this
    // position of the stream (reported as pixel / channel).
    task automatic check_out(input string tag, inout integer n_out, inout bit last_seen);
        integer idx;
        if (last_seen)
            note($sformatf("%s cycle %0d: output after out_last", tag, cyc));
        else if (n_out >= C_nout)
            note($sformatf("%s cycle %0d: more than %0d outputs", tag, cyc, C_nout));
        else begin
            idx = order[n_out];
            if (out_data !== gold[idx])
                note($sformatf("%s output %0d (pixel %0d oc %0d): got %0d exp %0d", tag, n_out,
                               idx / C_cout, idx % C_cout, $signed(out_data), $signed(gold[idx])));
        end
        n_out = n_out + 1;
        if (out_last === 1'b1) begin
            last_seen = 1;
            if (n_out != C_nout)
                note($sformatf("%s: out_last at output %0d of %0d", tag, n_out, C_nout));
            if (done !== 1'b1)
                note($sformatf("%s: done not high with out_last", tag));
        end
    endtask

    // One layer run. Starts in the current cycle when immediate = 1 (called at
    // the falling edge of a done cycle), otherwise at the next falling edge.
    // reset_at >= 0: asynchronous reset after reset_at cycles, nothing checked.
    task automatic run_layer(input string tag, input bit noise, input bit immediate,
                             input integer reset_at, output integer cycles);
        integer start_cyc, n_out;
        bit     last_seen, finished;
        n_out = 0; last_seen = 0; finished = 0;
        if (!immediate) @(negedge clk);
        quiet_host();
        drive_cfg();
        start = 1'b1;
        start_cyc = cyc;
        forever begin
            @(negedge clk);
            if (reset_at >= 0 && cyc - start_cyc == reset_at) begin
                #(`TB_CLK_PERIOD / 5.0) rst_n = 1'b0;
                @(negedge clk);
                quiet_host();
                rst_n = 1'b1;
                repeat (12) @(negedge clk);
                cycles = 0;
                return;
            end
            if (out_valid === 1'b1)
                check_out(tag, n_out, last_seen);
            else if (out_valid !== 1'b0 || out_last !== 1'b0)
                note($sformatf("%s cycle %0d: out_valid %b out_last %b", tag, cyc, out_valid, out_last));
            if (done === 1'b1) begin
                if (busy !== 1'b0)
                    note($sformatf("%s: busy still high at done", tag));
                break;
            end
            if (busy !== 1'b1)
                note($sformatf("%s cycle %0d: busy dropped before done", tag, cyc));
            if (cyc - start_cyc > C_exp_cycles + 1000) begin
                note($sformatf("%s: no done after %0d cycles", tag, cyc - start_cyc));
                break;
            end
            if (noise) begin
                drive_noise();
                if (reset_at >= 0) quiet_host();
            end else begin
                quiet_host();
            end
        end
        quiet_host();
        drive_cfg();
        cycles = cyc - start_cyc;
        if (reset_at < 0) begin
            if (n_out != C_nout)
                note($sformatf("%s: %0d outputs, expected %0d", tag, n_out, C_nout));
            if (!last_seen)
                note($sformatf("%s: out_last never seen", tag));
            if (cycles != C_exp_cycles)
                note($sformatf("%s: %0d cycles, expected %0d", tag, cycles, C_exp_cycles));
        end
    endtask

    // ------------------------------------------------------------- main
    string  names [$];
    string  only, name;
    integer num_cases, num_fail;

    task automatic report(input string label, input integer cycles);
        integer i;
        num_cases = num_cases + 1;
        if (mismatches == 0) begin
            $display("PASS %s : tiles=%0d outputs=%0d mismatches=0 cycles=%0d",
                     label, C_tiles, C_nout, cycles);
        end else begin
            num_fail = num_fail + 1;
            $display("FAIL %s : tiles=%0d mismatches=%0d cycles=%0d (exp %0d)",
                     label, C_tiles, mismatches, cycles, C_exp_cycles);
            for (i = 0; i < 3 && i < mismatches; i = i + 1)
                $display("     %s", msgs[i]);
        end
    endtask

    initial begin : main
        integer fd, cycles1, cycles2, dummy;
        string  reset_case;
        seed = 2028; num_cases = 0; num_fail = 0;
        rst_n = 1'b0; start = 1'b0;
        host_ifmap_we = 1'b0; host_weight_we = 1'b0;
        host_ifmap_addr = '0; host_weight_addr = '0;
        host_ifmap_wdata = '0; host_weight_wdata = '0;
        {cfg_mode, cfg_h, cfg_w, cfg_cin, cfg_cout, cfg_pad} = '0;
        if (!$value$plusargs("GOLDEN_DIR=%s", gdir)) gdir = "../00_sim/golden_data";
        if (!$value$plusargs("CASE=%s", only)) only = "";

        fd = $fopen({gdir, "/case_list.txt"}, "r");
        if (fd == 0) begin
            $display("FAIL tb_conv_acc_core : %s/case_list.txt not found, run bash 00_sim/gen_golden.sh first", gdir);
            $finish;
        end
        while ($fscanf(fd, "%s", name) == 1)
            if (only == "" || only == name) names.push_back(name);
        $fclose(fd);

        repeat (3) @(negedge clk);
        rst_n = 1'b1;
        repeat (12) @(negedge clk);

        foreach (names[ci]) begin
            mismatches = 0;
            if (!load_case(names[ci])) begin
                note($sformatf("cannot read %s/%s", gdir, names[ci]));
                report(names[ci], 0);
                continue;
            end
            host_load();
            run_layer("run1", 1'b1, 1'b0, -1, cycles1);
            run_layer("run2", 1'b0, 1'b1, -1, cycles2);
            report(names[ci], cycles1);
        end

        // Reset in the middle of a layer, then the same layer again.
        reset_case = "odd_ch_std";
        if (only != "") reset_case = only;
        mismatches = 0;
        if (!load_case(reset_case)) begin
            note($sformatf("cannot read %s/%s", gdir, reset_case));
            report("reset_mid", 0);
        end else begin
            host_load();
            run_layer("abort", 1'b1, 1'b0, C_exp_cycles / 2, dummy);
            run_layer("rerun", 1'b0, 1'b0, -1, cycles1);
            report({"reset_mid (", reset_case, ")"}, cycles1);
        end

        if (num_fail == 0)
            $display("ALL %0d TESTS PASSED (tb_conv_acc_core)", num_cases);
        else
            $display("%0d OF %0d TESTS FAILED (tb_conv_acc_core)", num_fail, num_cases);
        $finish;
    end

    initial begin
        #100000000;
        $display("FAIL tb_conv_acc_core : TIMEOUT");
        $finish;
    end
endmodule
