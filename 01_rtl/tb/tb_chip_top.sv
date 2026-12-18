`timescale 1ns/1ps

// Chip-level test (chip_top: pads + conv_acc_io + conv_acc_core) against the
// golden data of 00_sim, through the 56 signal pins only
// (docs/chip_io_plan.md sections 2-4).
// Prepare: bash 00_sim/gen_golden.sh          (writes 00_sim/golden_data/)
// Run:     cd 01_rtl && bash run_rtl.sh chip_top
// Options (rerun the compiled ./simv): +CASE=<name>, +GOLDEN_DIR=<dir>
//          (default ../00_sim/golden_data)
// GLS:     bash 02_syn/run_gls.sh chip <period_ns>  (sets TB_CLK_PERIOD, default 10 ns)
//
// Every case of golden_data/case_list.txt:
//   1. load: CONFIG word, a reserved (in_cmd 3) word that must be dropped,
//      all IFMAP words, the WEIGHT words; 4 beats per word with random idle
//      cycles between beats,
//   2. run 1: start; while busy the testbench drives random in_valid /
//      in_cmd / in_data and start pulses (all must be ignored),
//   3. run 2: start again right after busy falls (back-to-back, same data).
// Inputs are driven at falling edges, outputs sampled 0.1 period before the
// rising edge (TB_OUT_SKEW), as in the chip constraints (docs/apr_plan.md 5).
// Each run checks the out_data stream value by value in the stream order of
// docs/chip_io_plan.md section 4.3, the output count, that nothing follows the
// cycle busy falls, and the cycle count from the start pin to busy falling:
// core cycles (sum over tiles of RED + 18 + N_drain, + 1) + 1 input register.
// A final case resets the chip in the middle of a layer, then sends CONFIG
// again and reruns the layer (SRAM contents are kept).
// One line per case, summary banner last.
module tb_chip_top;
    localparam integer N        = 8;
    localparam integer MAX_OUT  = 16 * 16 * 32;
    localparam integer MODE_STD = 0;
    localparam integer MODE_DW  = 1;
    localparam integer MODE_PW  = 2;
    localparam [1:0]   CMD_IFMAP  = 2'd0;
    localparam [1:0]   CMD_WEIGHT = 2'd1;
    localparam [1:0]   CMD_CONFIG = 2'd2;
    localparam [1:0]   CMD_RSVD   = 2'd3;

    // Clock period in ns; run_gls.sh sets it to the synthesis period.
`ifndef TB_CLK_PERIOD
`define TB_CLK_PERIOD 10.0
`endif
    logic clk = 1'b0;
    always #(`TB_CLK_PERIOD / 2.0) clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // Outputs are sampled OUT_SKEW periods before each rising edge (matches
    // set_output_delay 0.1P of chip.sdc / the APR constraints); inputs are
    // driven at the falling edge (set_input_delay 0.5P).
`ifndef TB_OUT_SKEW
`define TB_OUT_SKEW 0.1
`endif
    // Called at a falling edge: wait until the output sample point.
    task automatic sample;
        #(`TB_CLK_PERIOD * (0.5 - `TB_OUT_SKEW));
    endtask

    // ------------------------------------------------------------- DUT
    logic        rst_n, start, in_valid;
    logic [1:0]  in_cmd;
    logic [15:0] in_data;
    wire         busy, out_valid;
    wire  [31:0] out_data;

    chip_top dut (
        .clk(clk), .rst_n(rst_n), .start(start),
        .in_valid(in_valid), .in_cmd(in_cmd), .in_data(in_data),
        .busy(busy), .out_valid(out_valid), .out_data(out_data)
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
        // stream order and cycle count (docs/chip_io_plan.md 4.2, 4.3);
        // + 1 core layer overhead, + 1 input register of conv_acc_io
        C_exp_cycles = 2;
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

    task automatic quiet_pins;
        in_valid = 1'b0;
        start    = 1'b0;
    endtask

    // One 64-bit word: 4 beats, low half first, 0..2 idle cycles before each
    // beat (driven at falling edges).
    task automatic send_word(input logic [1:0] cmd, input logic [63:0] word);
        integer b, gap;
        for (b = 0; b < 4; b = b + 1) begin
            gap = {$random(seed)} % 3;
            repeat (gap) begin
                @(negedge clk);
                in_valid = 1'b0;
                in_cmd   = $random(seed);
                in_data  = $random(seed);
            end
            @(negedge clk);
            in_valid = 1'b1;
            in_cmd   = cmd;
            in_data  = word[16*b +: 16];
        end
        @(negedge clk);
        in_valid = 1'b0;
    endtask

    function automatic logic [63:0] config_word;
        logic [63:0] w;
        w        = '0;
        w[1:0]   = C_mode[1:0];
        w[8]     = C_pad[0];
        w[20:16] = C_h[4:0];
        w[28:24] = C_w[4:0];
        w[37:32] = C_cin[5:0];
        w[45:40] = C_cout[5:0];
        return w;
    endfunction

    task automatic chip_load;
        integer a;
        send_word(CMD_CONFIG, config_word());
        send_word(CMD_RSVD, {$random(seed), $random(seed)});
        for (a = 0; a < 1024; a = a + 1)
            send_word(CMD_IFMAP, ifm_img[a]);
        for (a = 0; a < C_words; a = a + 1)
            send_word(CMD_WEIGHT, wgt_img[a]);
    endtask

    // Junk on every input pin except rst_n while busy; all of it must be ignored.
    task automatic drive_noise;
        in_valid = $random(seed);
        in_cmd   = $random(seed);
        in_data  = $random(seed);
        start    = (($random(seed) & 15) == 0);
    endtask

    task automatic check_out(input string tag, inout integer n_out);
        integer idx;
        if (n_out >= C_nout)
            note($sformatf("%s cycle %0d: more than %0d outputs", tag, cyc, C_nout));
        else begin
            idx = order[n_out];
            if (out_data !== gold[idx])
                note($sformatf("%s output %0d (pixel %0d oc %0d): got %0d exp %0d", tag, n_out,
                               idx / C_cout, idx % C_cout, $signed(out_data), $signed(gold[idx])));
        end
        n_out = n_out + 1;
    endtask

    // One layer run. Inputs are driven at falling edges; outputs are sampled
    // OUT_SKEW before each rising edge (sample()). The cycle number seen at a
    // sample is the one of the preceding falling edge, so cycle counts are the
    // same as sampling at the falling edge.
    // immediate = 1: start at the next falling edge (called right after the
    // sample that saw busy fall: back-to-back, one cycle after busy fell at the
    // pins); otherwise one idle cycle first.
    // Noise (random inputs while busy) stops 3 cycles before the expected end,
    // because the host only sees busy fall at the sample before the next edge.
    // reset_at >= 0: asynchronous reset after reset_at cycles, nothing checked.
    task automatic run_layer(input string tag, input bit noise, input bit immediate,
                             input integer reset_at, output integer cycles);
        integer start_cyc, n_out;
        bit     was_busy;
        n_out = 0; was_busy = 0;
        @(negedge clk);
        if (!immediate) begin
            quiet_pins();
            @(negedge clk);
        end
        quiet_pins();
        start = 1'b1;
        start_cyc = cyc;
        forever begin
            // ---- drive (falling edge)
            @(negedge clk);
            if (reset_at >= 0 && cyc - start_cyc == reset_at) begin
                #(`TB_CLK_PERIOD / 5.0) rst_n = 1'b0;
                @(negedge clk);
                quiet_pins();
                rst_n = 1'b1;
                repeat (12) @(negedge clk);
                cycles = 0;
                return;
            end
            if (noise && was_busy && reset_at < 0 && cyc - start_cyc < C_exp_cycles - 3)
                drive_noise();
            else
                quiet_pins();
            // ---- sample (OUT_SKEW before the rising edge)
            sample();
            if (out_valid === 1'b1)
                check_out(tag, n_out);
            else if (out_valid !== 1'b0)
                note($sformatf("%s cycle %0d: out_valid %b", tag, cyc, out_valid));
            if (busy === 1'b1)
                was_busy = 1;
            else if (busy !== 1'b0)
                note($sformatf("%s cycle %0d: busy %b", tag, cyc, busy));
            else if (was_busy)
                break;                       // busy fell: layer done
            else if (cyc - start_cyc > 3) begin
                note($sformatf("%s: busy never rose (%0d cycles after start)", tag, cyc - start_cyc));
                break;
            end
            if (cyc - start_cyc > C_exp_cycles + 1000) begin
                note($sformatf("%s: busy still high after %0d cycles", tag, cyc - start_cyc));
                break;
            end
        end
        cycles = cyc - start_cyc;
        if (reset_at < 0) begin
            if (n_out != C_nout)
                note($sformatf("%s: %0d outputs, expected %0d", tag, n_out, C_nout));
            if (cycles != C_exp_cycles)
                note($sformatf("%s: %0d cycles, expected %0d", tag, cycles, C_exp_cycles));
        end
    endtask

    // Nothing may come out after the layer (a few idle cycles).
    task automatic check_idle(input string tag);
        repeat (4) begin
            @(negedge clk);
            quiet_pins();
            sample();
            if (out_valid !== 1'b0 || busy !== 1'b0)
                note($sformatf("%s cycle %0d: out_valid %b busy %b after the layer",
                               tag, cyc, out_valid, busy));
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
        seed = 2029; num_cases = 0; num_fail = 0;
        rst_n = 1'b0; start = 1'b0; in_valid = 1'b0; in_cmd = '0; in_data = '0;
        if (!$value$plusargs("GOLDEN_DIR=%s", gdir)) gdir = "../00_sim/golden_data";
        if (!$value$plusargs("CASE=%s", only)) only = "";

        fd = $fopen({gdir, "/case_list.txt"}, "r");
        if (fd == 0) begin
            $display("FAIL tb_chip_top : %s/case_list.txt not found, run bash 00_sim/gen_golden.sh first", gdir);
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
            chip_load();
            run_layer("run1", 1'b1, 1'b0, -1, cycles1);
            run_layer("run2", 1'b0, 1'b1, -1, cycles2);
            check_idle("run2");
            report(names[ci], cycles1);
        end

        // Reset in the middle of a layer, then CONFIG again and the same layer.
        reset_case = "odd_ch_std";
        if (only != "") reset_case = only;
        mismatches = 0;
        if (!load_case(reset_case)) begin
            note($sformatf("cannot read %s/%s", gdir, reset_case));
            report("reset_mid", 0);
        end else begin
            chip_load();
            run_layer("abort", 1'b1, 1'b0, C_exp_cycles / 2, dummy);
            send_word(CMD_CONFIG, config_word());
            run_layer("rerun", 1'b0, 1'b0, -1, cycles1);
            report({"reset_mid (", reset_case, ")"}, cycles1);
        end

        if (num_fail == 0)
            $display("ALL %0d TESTS PASSED (tb_chip_top)", num_cases);
        else
            $display("%0d OF %0d TESTS FAILED (tb_chip_top)", num_fail, num_cases);
        $finish;
    end

    initial begin
        #200000000;
        $display("FAIL tb_chip_top : TIMEOUT");
        $finish;
    end
endmodule
