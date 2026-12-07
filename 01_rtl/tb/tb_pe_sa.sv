`timescale 1ns/1ps

// Pointwise-only tests for the HW2-style PE and SA interfaces.
// Run with the existing script: cd 01_rtl && bash run_rtl.sh pe_sa
// Optional +GOLDEN_DIR=/absolute/path overrides ../00_sim/golden_data.
module pe_case #(
    parameter DW = 8, AW = 32
) (input logic clk, output logic done);
    logic reset_n, clear, enable;
    logic signed [DW-1:0] ifmap, weight, ifmap_out, weight_out;
    wire signed [AW-1:0] acc_out;
    logic signed [AW-1:0] expected_sum;
    logic signed [DW-1:0] expected_ifmap, expected_weight;
    integer seed, n;
    longint signed wide_ifmap, wide_weight, wide_sum;

    pe #(.DATA_WIDTH(DW), .ACC_WIDTH(AW)) dut (
        .clk(clk), .reset_n(reset_n), .clear(clear), .enable(enable),
        .ifmap_in(ifmap), .weight_in(weight),
        .ifmap_out(ifmap_out), .weight_out(weight_out), .acc_out(acc_out)
    );

    task automatic check_reset;
        if (acc_out !== '0 || ifmap_out !== '0 || weight_out !== '0)
            $fatal(1, "PE DW=%0d AW=%0d reset failed", DW, AW);
    endtask

    task automatic step(input integer ifmap_i, weight_i, enable_i, clear_i);
        @(negedge clk);
        ifmap = ifmap_i; weight = weight_i; enable = enable_i; clear = clear_i;
        if (clear) begin
            expected_sum = 0; expected_ifmap = 0; expected_weight = 0;
        end else if (enable) begin
            expected_ifmap = ifmap; expected_weight = weight;
            wide_ifmap = ifmap; wide_weight = weight; wide_sum = expected_sum;
            expected_sum = wide_sum + wide_ifmap*wide_weight;
        end
        @(posedge clk); #1;
        if (acc_out !== expected_sum || ifmap_out !== expected_ifmap || weight_out !== expected_weight)
            $fatal(1, "PE DW=%0d AW=%0d got=%0d expected=%0d", DW,AW,acc_out,expected_sum);
    endtask

    initial begin
        done = 0; reset_n = 0; clear = 0; enable = 0; ifmap = 0; weight = 0;
        expected_sum = 0; expected_ifmap = 0; expected_weight = 0; seed = 42+DW+AW;
        #1; check_reset();
        @(negedge clk); reset_n = 1;
        // DW=8/AW=32 exceeds the HW2 19-bit internal sum; AW=16 wraps.
        repeat (40) step(-(1 << (DW-1)), -(1 << (DW-1)), 1, 0);
        step((1 << (DW-1))-1, -1, 1, 0);
        step(-1, (1 << (DW-1))-1, 1, 0);
        step(7, -3, 0, 0); // disabled PE must hold ALL registers
        step(7, -3, 0, 1); // clear wins over disable
        step(7, -3, 1, 1); // clear wins over multiply
        for (n = 0; n < 256; n = n+1)
            step($random(seed), $random(seed), ($random(seed) & 3) != 0, n % 41 == 0);
        step(-3, 5, 1, 0);
        @(negedge clk); #2; reset_n = 0; #1; check_reset();
        done = 1;
        $display("PASS PE: DATA_WIDTH=%0d ACC_WIDTH=%0d", DW, AW);
    end
endmodule

module pointwise_case #(
    parameter N = 8,
    parameter CI = 8,
    parameter CO = 8,
    parameter H = 8,
    parameter W = 8,
    parameter DW = 8,
    parameter AW = 32,
    parameter USE_GOLDEN = 0,
    parameter EXTREMES = 0
) (input logic clk, output logic done);
    localparam IW = N > 1 ? $clog2(N) : 1;
    localparam COMPUTE_CYCLES = CI+2*N-2;
    localparam PIXELS = H*W;
    localparam SPATIAL_TILES = (PIXELS+N-1)/N;
    localparam CHANNEL_TILES = (CO+N-1)/N;

    logic reset_n, start;
    logic [N*DW-1:0] ifmap_stream, weight_stream;
    wire busy, sa_done, result_valid, result_last;
    wire signed [AW-1:0] result_data;
    wire [IW-1:0] result_row, result_col;
    logic signed [DW-1:0] input_mem [0:PIXELS*CI-1];
    logic signed [DW-1:0] weight_mem [0:CI*CO-1];
    logic signed [AW-1:0] golden_mem [0:PIXELS*CO-1];
    string golden_dir;
    integer fd, checked, emitted, tile_r, tile_c;

    SA #(.ARRAY_SIZE(N), .DATA_WIDTH(DW), .ACC_WIDTH(AW), .CIN(CI)) dut (
        .clk(clk), .reset_n(reset_n), .start(start),
        .ifmap_stream(ifmap_stream), .weight_stream(weight_stream),
        .busy(busy), .done(sa_done), .result_valid(result_valid),
        .result_data(result_data), .result_row(result_row), .result_col(result_col),
        .result_last(result_last)
    );

    function automatic logic signed [DW-1:0] input_value(input integer pixel, ci);
        if (USE_GOLDEN) input_value = input_mem[pixel*CI+ci];
        else if (EXTREMES) input_value = -(1 << (DW-1));
        else input_value = ((pixel*13+ci*7+3) % (1 << DW)) - (1 << (DW-1));
    endfunction

    function automatic logic signed [DW-1:0] weight_value(input integer ci, co);
        if (USE_GOLDEN) weight_value = weight_mem[ci*CO+co];
        else if (EXTREMES) weight_value = co % 2 == 0 ? -(1 << (DW-1)) : (1 << (DW-1))-1;
        else weight_value = ((ci*11+co*5+1) % (1 << DW)) - (1 << (DW-1));
    endfunction

    // Mathematical Pointwise reference, independent of the systolic schedule.
    function automatic logic signed [AW-1:0] expected_value(input integer pixel, co);
        integer ci;
        longint signed sum, ifmap_sample, weight_sample;
        begin
            sum = 0;
            if (pixel < PIXELS && co < CO) begin
                if (USE_GOLDEN) sum = golden_mem[pixel*CO+co];
                else begin
                    for (ci = 0; ci < CI; ci = ci+1) begin
                        ifmap_sample = input_value(pixel,ci);
                        weight_sample = weight_value(ci,co);
                        sum = sum + ifmap_sample*weight_sample;
                    end
                end
            end
            expected_value = sum;
        end
    endfunction

    task automatic check_idle;
        if (busy !== 0 || sa_done !== 0 || result_valid !== 0 ||
            result_last !== 0 || result_data !== '0 || result_row !== '0 || result_col !== '0)
            $fatal(1, "SA N=%0d CI=%0d idle/reset contract failed", N,CI);
    endtask

    // Abort dirty state without waiting for a clock edge: reset must clear
    // the PE pipelines and the FSM/counters, both during compute and output.
    task automatic abort_job(input integer during_output);
        integer t, clocks_to_run;
        @(negedge clk); start = 1; ifmap_stream = '1; weight_stream = '1;
        @(posedge clk); #1;
        if (busy !== 1 || result_valid !== 0) $fatal(1, "SA start failed");
        clocks_to_run = during_output ? COMPUTE_CYCLES : 0;
        for (t = 0; t < clocks_to_run; t = t+1) begin
            @(negedge clk); start = 0;
            @(posedge clk); #1;
        end
        if (during_output && result_valid !== 1) $fatal(1, "SA never entered OUTPUT");
        @(negedge clk); start = 0; #2; reset_n = 0; #1;
        check_idle();
        ifmap_stream = '0; weight_stream = '0;
        @(negedge clk); reset_n = 1;
        @(posedge clk); #1; check_idle();
    endtask

    task automatic run_tile(input integer spatial_base, channel_base);
        integer t, r, c, ci, pixel, co, index;
        logic signed [AW-1:0] expected;
        // Nonzero idle/start operands must not enter the new tile's sum.
        @(negedge clk); start = 1; ifmap_stream = '1; weight_stream = '1;
        @(posedge clk); #1;
        if (busy !== 1 || sa_done !== 0 || result_valid !== 0 || result_last !== 0)
            $fatal(1, "SA N=%0d CI=%0d start protocol failed", N,CI);
        for (t = 0; t < COMPUTE_CYCLES; t = t+1) begin
            @(negedge clk);
            // Keeping start high in COMPUTE must not restart/clear the tile.
            start = t == 0;
            ifmap_stream = '0; weight_stream = '0;
            for (r = 0; r < N; r = r+1) begin
                ci = t-r; pixel = spatial_base+r;
                if (ci >= 0 && ci < CI && pixel < PIXELS)
                    ifmap_stream[r*DW +: DW] = input_value(pixel,ci);
            end
            for (c = 0; c < N; c = c+1) begin
                ci = t-c; co = channel_base+c;
                if (ci >= 0 && ci < CI && co < CO)
                    weight_stream[c*DW +: DW] = weight_value(ci,co);
            end
            @(posedge clk); #1;
            if (busy !== 1 || sa_done !== 0 || result_valid !== (t == COMPUTE_CYCLES-1))
                $fatal(1, "SA N=%0d CI=%0d wrong compute latency at step %0d", N,CI,t);
        end
        for (index = 0; index < N*N; index = index+1) begin
            @(negedge clk);
            // Another busy start is ignored; output operands cannot alter sums.
            start = index == 0;
            ifmap_stream = '1; weight_stream = '1;
            r = index/N; c = index%N;
            pixel = spatial_base+r; co = channel_base+c;
            expected = expected_value(pixel,co);
            if (result_valid !== 1 || busy !== 1 || sa_done !== 0 ||
                result_row !== r || result_col !== c || result_last !== (index == N*N-1))
                $fatal(1, "SA N=%0d CI=%0d wrong output protocol/index %0d", N,CI,index);
            if ($isunknown(expected) || result_data !== expected)
                $fatal(1, "Pointwise N=%0d CI=%0d pixel=%0d co=%0d got=%0d expected=%0d",
                       N,CI,pixel,co,result_data,expected);
            emitted = emitted+1;
            if (pixel < PIXELS && co < CO) checked = checked+1;
            @(posedge clk); #1;
            if (index == N*N-1) begin
                if (busy !== 0 || sa_done !== 1 || result_valid !== 0 ||
                    result_last !== 0 || result_data !== '0)
                    $fatal(1, "SA N=%0d CI=%0d missing done pulse", N,CI);
            end else if (busy !== 1 || sa_done !== 0 || result_valid !== 1) begin
                $fatal(1, "SA N=%0d CI=%0d output ended early", N,CI);
            end
        end
        @(negedge clk); start = 0;
        @(posedge clk); #1; check_idle(); // done is a ONE-clock pulse
    endtask

    initial begin
        done = 0; reset_n = 0; start = 0; ifmap_stream = '0; weight_stream = '0;
        checked = 0; emitted = 0;
        if (USE_GOLDEN) begin
            if (H != 8 || W != 8 || CI != 8 || CO != 8 || DW != 8 || AW != 32)
                $fatal(1, "Golden fixture requires the existing default 8x8/Cin=8/Cout=8 data");
            if (!$value$plusargs("GOLDEN_DIR=%s", golden_dir)) begin
                golden_dir = "../00_sim/golden_data";
                fd = $fopen({golden_dir,"/pointwise_golden.hex"},"r");
                if (fd == 0) golden_dir = "00_sim/golden_data";
                else $fclose(fd);
            end
            fd = $fopen({golden_dir,"/pointwise_golden.hex"},"r");
            if (fd == 0) $fatal(1, "Cannot open Pointwise golden data in %s",golden_dir);
            $fclose(fd);
            $readmemh({golden_dir,"/input_fmap.hex"},input_mem);
            $readmemh({golden_dir,"/pointwise_weight.hex"},weight_mem);
            $readmemh({golden_dir,"/pointwise_golden.hex"},golden_mem);
        end
        #1; check_idle();
        @(negedge clk); reset_n = 1;
        abort_job(0);
        abort_job(1);
        for (tile_r = 0; tile_r < SPATIAL_TILES; tile_r = tile_r+1)
            for (tile_c = 0; tile_c < CHANNEL_TILES; tile_c = tile_c+1)
                run_tile(tile_r*N,tile_c*N);
        if (checked != PIXELS*CO || emitted != SPATIAL_TILES*CHANNEL_TILES*N*N)
            $fatal(1, "Pointwise output count mismatch");
        done = 1;
        if (USE_GOLDEN) $display("PASS Pointwise golden: %0d outputs",checked);
        else $display("PASS Pointwise: N=%0d Cin=%0d Cout=%0d DW=%0d AW=%0d outputs=%0d padded_slots=%0d",
                      N,CI,CO,DW,AW,checked,emitted-checked);
    end
endmodule

module tb_pe_sa;
    logic clk = 0;
    wire [6:0] done;
    always #5 clk = ~clk;

    pe_case p0 (.clk(clk), .done(done[0]));
    pe_case #(.AW(16)) p1 (.clk(clk), .done(done[1]));
    pe_case #(.DW(5), .AW(16)) p2 (.clk(clk), .done(done[2]));
    pointwise_case #(.USE_GOLDEN(1)) g0 (.clk(clk), .done(done[3]));
    pointwise_case #(.N(3), .CI(5), .CO(5), .H(2), .W(5), .DW(5), .AW(20)) s0 (
        .clk(clk), .done(done[4]));
    pointwise_case #(.N(1), .CI(1), .CO(3), .H(1), .W(2)) s1 (
        .clk(clk), .done(done[5]));
    pointwise_case #(.N(2), .CI(33), .CO(3), .H(2), .W(2), .EXTREMES(1)) s2 (
        .clk(clk), .done(done[6]));

    initial begin
        wait (&done);
        $display("PASS: Pointwise-only PE/SA, FSM protocol, parameters and 512 golden outputs");
        $finish;
    end
    initial begin
        #200000;
        $fatal(1, "Testbench timeout");
    end
endmodule
