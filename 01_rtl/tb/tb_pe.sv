`timescale 1ns/1ps

// Unit test for pe.
// Run: cd 01_rtl && bash run_rtl.sh pe
// Each case prints one PASS/FAIL line (plus up to 3 mismatches); the last line
// is the summary banner. Cases run one after another.

// One randomized test of a single PE against a cycle-level reference model.
module pe_case #(
    parameter string NAME       = "pe",
    parameter integer DW        = 8,
    parameter integer AW        = 32,
    parameter integer CYCLES    = 3000,
    parameter integer SEED      = 1
) (
    input  logic clk,
    input  logic start,
    output logic done,
    output logic pass
);
    logic rst_n, first_in, drain;
    logic signed [DW-1:0] ifmap_in, weight_in;
    logic signed [AW-1:0] acc_in;
    wire  signed [DW-1:0] ifmap_out, weight_out;
    wire                  first_out;
    wire  signed [AW-1:0] acc_out;

    pe #(.DATA_WIDTH(DW), .ACC_WIDTH(AW)) dut (
        .clk(clk), .rst_n(rst_n),
        .ifmap_in(ifmap_in), .first_in(first_in), .weight_in(weight_in),
        .drain(drain), .acc_in(acc_in),
        .ifmap_out(ifmap_out), .first_out(first_out), .weight_out(weight_out),
        .acc_out(acc_out)
    );

    // Reference state
    logic signed [DW-1:0] exp_ifmap, exp_weight;
    logic                 exp_first;
    logic signed [AW-1:0] exp_acc;
    logic                 acc_known;   // acc is undefined until the first flag or a drain

    integer seed, mismatches, cycles;
    string  msgs [0:2];

    function automatic logic signed [AW-1:0] wrap(input longint v);
        wrap = v[AW-1:0];
    endfunction

    function automatic logic signed [DW-1:0] rand_data(inout integer s);
        integer r;
        r = $random(s);
        case (r[2:0])
            3'd0:    rand_data = {1'b1, {(DW-1){1'b0}}};   // most negative
            3'd1:    rand_data = {1'b0, {(DW-1){1'b1}}};   // most positive
            default: rand_data = r[DW+2:3];
        endcase
    endfunction

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    task automatic check_outputs(input string tag);
        if (ifmap_out !== exp_ifmap || weight_out !== exp_weight || first_out !== exp_first)
            note($sformatf("%s cycle %0d: operand regs got (%0d,%0d,%0b) exp (%0d,%0d,%0b)",
                           tag, cycles, ifmap_out, weight_out, first_out,
                           exp_ifmap, exp_weight, exp_first));
        if (acc_known && acc_out !== exp_acc)
            note($sformatf("%s cycle %0d: acc got %0d exp %0d", tag, cycles, acc_out, exp_acc));
    endtask

    // Drive one cycle of inputs at the falling edge, check after the rising edge.
    task automatic step(input logic signed [DW-1:0] x, input logic signed [DW-1:0] w,
                        input logic f, input logic d, input logic signed [AW-1:0] a);
        longint prod;
        @(negedge clk);
        ifmap_in = x; weight_in = w; first_in = f; drain = d; acc_in = a;
        prod = longint'(x) * longint'(w);
        exp_ifmap = x; exp_weight = w; exp_first = f;
        if (d) begin
            exp_acc = a; acc_known = 1'b1;
        end else if (f) begin
            exp_acc = wrap(prod); acc_known = 1'b1;
        end else begin
            exp_acc = wrap(longint'(exp_acc) + prod);
        end
        @(posedge clk); #1;
        cycles = cycles + 1;
        check_outputs("run");
    endtask

    task automatic check_reset_state;
        if (ifmap_out !== '0 || weight_out !== '0 || first_out !== 1'b0)
            note($sformatf("reset at cycle %0d: operand regs not cleared", cycles));
        exp_ifmap = '0; exp_weight = '0; exp_first = 1'b0;
        acc_known = 1'b0;
    endtask

    integer n, r;
    initial begin
        done = 0; pass = 0;
        rst_n = 1; first_in = 0; drain = 0; ifmap_in = 0; weight_in = 0; acc_in = 0;
        exp_acc = 0; acc_known = 0; seed = SEED; mismatches = 0; cycles = 0;
        wait (start === 1'b1);

        // 1. Asynchronous reset clears the operand registers.
        @(negedge clk); rst_n = 0; #1;
        check_reset_state();
        @(negedge clk); rst_n = 1;

        // 2. Directed: first flag, accumulate, extremes, drain, hold of first.
        step(3, -4, 1, 0, 0);                                   // acc = -12
        step(-5, 7, 0, 0, 0);                                   // acc = -47
        step({1'b1, {(DW-1){1'b0}}}, {1'b1, {(DW-1){1'b0}}}, 0, 0, 0);   // + min*min
        step({1'b0, {(DW-1){1'b1}}}, {1'b1, {(DW-1){1'b0}}}, 0, 0, 0);   // + max*min
        step(9, 9, 1, 1, 123);                                  // drain wins over first
        step(1, 1, 0, 0, 0);                                    // accumulate after drain
        step(2, -2, 1, 0, 0);                                   // first restarts
        repeat (40) step({1'b1, {(DW-1){1'b0}}}, {1'b1, {(DW-1){1'b0}}}, 0, 0, 0); // large sums / wrap

        // 3. Random operation mix.
        for (n = 0; n < CYCLES; n = n + 1) begin
            r = $random(seed);
            step(rand_data(seed), rand_data(seed), (r[3:0] == 0), (r[7:4] == 0),
                 wrap(longint'($random(seed))));
        end

        // 4. Asynchronous reset in the middle of a cycle, then resume.
        @(negedge clk); #2; rst_n = 0; #1;
        check_reset_state();
        @(negedge clk); rst_n = 1;
        step(11, 12, 1, 0, 0);
        step(-3, 4, 0, 0, 0);

        pass = (mismatches == 0);
        if (pass)
            $display("PASS %s : mismatches=0 cycles=%0d", NAME, cycles);
        else begin
            $display("FAIL %s : mismatches=%0d cycles=%0d", NAME, mismatches, cycles);
            for (n = 0; n < 3 && n < mismatches; n = n + 1)
                $display("     %s", msgs[n]);
        end
        done = 1;
    end
endmodule

module tb_pe;
    localparam integer NUM_CASES = 3;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    wire [NUM_CASES-1:0] done, pass;

    pe_case #(.NAME("pe_dw8_aw32"),      .DW(8), .AW(32), .SEED(11)) c0 (.clk(clk), .start(1'b1),  .done(done[0]), .pass(pass[0]));
    pe_case #(.NAME("pe_dw8_aw20_wrap"), .DW(8), .AW(20), .SEED(22)) c1 (.clk(clk), .start(done[0]), .done(done[1]), .pass(pass[1]));
    pe_case #(.NAME("pe_dw4_aw12_wrap"), .DW(4), .AW(12), .SEED(33)) c2 (.clk(clk), .start(done[1]), .done(done[2]), .pass(pass[2]));

    integer i, fails;
    initial begin
        wait (&done);
        fails = 0;
        for (i = 0; i < NUM_CASES; i = i + 1)
            if (!pass[i]) fails = fails + 1;
        if (fails == 0)
            $display("ALL %0d TESTS PASSED (tb_pe)", NUM_CASES);
        else
            $display("%0d OF %0d TESTS FAILED (tb_pe)", fails, NUM_CASES);
        $finish;
    end

    initial begin
        #2000000;
        $display("FAIL tb_pe : TIMEOUT");
        $finish;
    end
endmodule
