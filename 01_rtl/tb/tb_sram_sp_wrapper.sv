`timescale 1ns/1ps

// Unit test for sram_sp_wrapper with every macro tiling under consideration.
// Run: cd 01_rtl && bash run_rtl.sh sram_sp_wrapper
// Each case fills the whole memory, then runs random reads / writes / idle
// cycles and checks q every cycle against a reference array: one cycle read
// latency, q holds the last read word through idle and write cycles.
// One PASS/FAIL line per case, summary banner last.

module wrap_case #(
    parameter string  NAME             = "wrap",
    parameter integer WIDTH            = 64,
    parameter integer DEPTH            = 1024,
    parameter integer ADDR_WIDTH       = 10,
    parameter integer MACRO_WORDS      = 512,
    parameter integer MACRO_BITS       = 45,
    parameter integer MACRO_ADDR_WIDTH = 9,
    parameter integer TAIL_WORDS       = 0,
    parameter integer TAIL_BITS        = 64,
    parameter integer TAIL_ADDR_WIDTH  = 7,
    parameter integer OPS              = 4000,
    parameter integer SEED             = 1
) (
    input  logic clk,
    input  logic start,
    output logic done,
    output logic pass
);
    logic                  ceb, web;
    logic [ADDR_WIDTH-1:0] addr;
    logic [WIDTH-1:0]      d;
    wire  [WIDTH-1:0]      q;

    sram_sp_wrapper #(
        .WIDTH(WIDTH), .DEPTH(DEPTH), .ADDR_WIDTH(ADDR_WIDTH),
        .MACRO_WORDS(MACRO_WORDS), .MACRO_BITS(MACRO_BITS),
        .MACRO_ADDR_WIDTH(MACRO_ADDR_WIDTH),
        .TAIL_WORDS(TAIL_WORDS), .TAIL_BITS(TAIL_BITS), .TAIL_ADDR_WIDTH(TAIL_ADDR_WIDTH)
    ) dut (
        .clk(clk), .ceb(ceb), .web(web), .addr(addr), .d(d), .q(q)
    );

    logic [WIDTH-1:0] ref_mem [0:DEPTH-1];
    logic [WIDTH-1:0] exp_q, pend_q;
    bit               have_exp, pend;
    integer           seed, mismatches, cycles, reads, writes, n, a, r;
    string            msgs [0:2];

    task automatic note(input string m);
        if (mismatches < 3) msgs[mismatches] = m;
        mismatches = mismatches + 1;
    endtask

    function automatic logic [WIDTH-1:0] rand_word(inout integer s);
        logic [63:0] v;
        v = {$random(s), $random(s)};
        rand_word = v[WIDTH-1:0];
    endfunction

    initial begin
        done = 0; pass = 0; seed = SEED; mismatches = 0; cycles = 0;
        reads = 0; writes = 0; have_exp = 0; pend = 0;
        ceb = 1'b1; web = 1'b1; addr = '0; d = '0;
        wait (start === 1'b1);

        // Fill every word.
        for (a = 0; a < DEPTH; a = a + 1) begin
            @(negedge clk);
            ceb = 1'b0; web = 1'b0; addr = a; d = rand_word(seed);
            ref_mem[a] = d;
            cycles = cycles + 1;
        end

        // Random traffic; q is checked at every falling edge.
        for (n = 0; n <= OPS; n = n + 1) begin
            @(negedge clk);
            cycles = cycles + 1;
            if (pend) begin
                exp_q = pend_q; have_exp = 1; pend = 0;
            end
            if (have_exp && q !== exp_q)
                note($sformatf("op %0d: q %h exp %h", n, q, exp_q));
            ceb = 1'b1; web = 1'b1;
            if (n < OPS) begin
                r = $random(seed) & 15;
                a = ($random(seed) & 32'h7fffffff) % DEPTH;
                addr = a;
                if (r < 8) begin            // read
                    ceb = 1'b0; web = 1'b1;
                    pend_q = ref_mem[a]; pend = 1;
                    reads = reads + 1;
                end else if (r < 12) begin  // write
                    ceb = 1'b0; web = 1'b0; d = rand_word(seed);
                    ref_mem[a] = d;
                    writes = writes + 1;
                end else begin              // idle, address and data still toggle
                    d = rand_word(seed);
                end
            end
        end

        pass = (mismatches == 0);
        if (pass)
            $display("PASS %s : %0dx%0d as %0dx%0d macros (+tail %0dx%0d), reads=%0d writes=%0d mismatches=0 cycles=%0d",
                     NAME, DEPTH, WIDTH, MACRO_WORDS, MACRO_BITS, TAIL_WORDS, TAIL_BITS,
                     reads, writes, cycles);
        else begin
            $display("FAIL %s : %0dx%0d as %0dx%0d macros, mismatches=%0d cycles=%0d",
                     NAME, DEPTH, WIDTH, MACRO_WORDS, MACRO_BITS, mismatches, cycles);
            for (n = 0; n < 3 && n < mismatches; n = n + 1)
                $display("     %s", msgs[n]);
        end
        done = 1;
    end
endmodule

module tb_sram_sp_wrapper;
    localparam integer NUM_CASES = 7;

    logic clk = 1'b0;
    always #5 clk = ~clk;

    wire [NUM_CASES-1:0] done, pass;

    // IFMAP 64 x 1024 and WEIGHT 64 x 1152 with the 512x45 and 128x64 single-port
    // macros; 128x32 exercises a 2-wide x 9-deep tiling; a single-bank case; and
    // the chosen WEIGHT tiling: 512x45 main banks plus one 128x64 tail bank.
    wrap_case #(.NAME("ifmap_512x45"),  .DEPTH(1024), .ADDR_WIDTH(10), .MACRO_WORDS(512), .MACRO_BITS(45), .MACRO_ADDR_WIDTH(9), .SEED(1))
        c0 (.clk(clk), .start(1'b1),    .done(done[0]), .pass(pass[0]));
    wrap_case #(.NAME("weight_512x45"), .DEPTH(1152), .ADDR_WIDTH(11), .MACRO_WORDS(512), .MACRO_BITS(45), .MACRO_ADDR_WIDTH(9), .SEED(2))
        c1 (.clk(clk), .start(done[0]), .done(done[1]), .pass(pass[1]));
    wrap_case #(.NAME("ifmap_128x64"),  .DEPTH(1024), .ADDR_WIDTH(10), .MACRO_WORDS(128), .MACRO_BITS(64), .MACRO_ADDR_WIDTH(7), .SEED(3))
        c2 (.clk(clk), .start(done[1]), .done(done[2]), .pass(pass[2]));
    wrap_case #(.NAME("weight_128x64"), .DEPTH(1152), .ADDR_WIDTH(11), .MACRO_WORDS(128), .MACRO_BITS(64), .MACRO_ADDR_WIDTH(7), .SEED(4))
        c3 (.clk(clk), .start(done[2]), .done(done[3]), .pass(pass[3]));
    wrap_case #(.NAME("weight_128x32"), .DEPTH(1152), .ADDR_WIDTH(11), .MACRO_WORDS(128), .MACRO_BITS(32), .MACRO_ADDR_WIDTH(7), .SEED(5))
        c4 (.clk(clk), .start(done[3]), .done(done[4]), .pass(pass[4]));
    wrap_case #(.NAME("one_bank_128x64"), .DEPTH(128), .ADDR_WIDTH(7), .MACRO_WORDS(128), .MACRO_BITS(64), .MACRO_ADDR_WIDTH(7), .SEED(6))
        c5 (.clk(clk), .start(done[4]), .done(done[5]), .pass(pass[5]));
    wrap_case #(.NAME("weight_512x45_tail_128x64"), .DEPTH(1152), .ADDR_WIDTH(11), .MACRO_WORDS(512), .MACRO_BITS(45), .MACRO_ADDR_WIDTH(9),
                .TAIL_WORDS(128), .TAIL_BITS(64), .TAIL_ADDR_WIDTH(7), .SEED(7))
        c6 (.clk(clk), .start(done[5]), .done(done[6]), .pass(pass[6]));

    integer i, fails;
    initial begin
        wait (&done);
        fails = 0;
        for (i = 0; i < NUM_CASES; i = i + 1)
            if (!pass[i]) fails = fails + 1;
        if (fails == 0)
            $display("ALL %0d TESTS PASSED (tb_sram_sp_wrapper)", NUM_CASES);
        else
            $display("%0d OF %0d TESTS FAILED (tb_sram_sp_wrapper)", fails, NUM_CASES);
        $finish;
    end

    initial begin
        #2000000;
        $display("FAIL tb_sram_sp_wrapper : TIMEOUT");
        $finish;
    end
endmodule
