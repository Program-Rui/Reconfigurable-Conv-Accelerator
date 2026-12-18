`default_nettype none

// IO interface of the chip, level 2 (docs/chip_io_plan.md sections 1-3).
//
// Narrow pins (after the pads) <-> the wide core ports:
//   * rst_n        : 2-flop reset synchronizer (asynchronous assert,
//                    synchronous release); every other flop uses rst_sync_n
//   * inputs       : start / in_valid / in_cmd / in_data registered once;
//                    start and in_valid are dropped in a cycle where the
//                    busy pin is high, so the host may drive anything while
//                    busy and the busy edge has no race
//   * SIPO         : 4 x 16-bit beats per 64-bit word, low half first.
//                    The word {beat 3, shift register} is written to the core
//                    host port in the cycle beat 3 sits in the input register
//                    (no extra word register).
//                      in_cmd 0 : IFMAP SRAM, address ifmap_wa++
//                      in_cmd 1 : WEIGHT SRAM, address weight_wa++
//                      in_cmd 2 : CONFIG register, clears both addresses
//                      in_cmd 3 : reserved, word dropped (beats still counted)
//                    While busy the whole SIPO is frozen.
//   * outputs      : busy / out_valid / out_data come straight from core
//                    flops, so no extra output register is added.
//
// CONFIG word: [1:0] mode, [8] pad, [20:16] H, [28:24] W, [37:32] Cin,
// [45:40] Cout; the other bits are ignored.
module conv_acc_io (
    input  wire        clk,
    input  wire        rst_n,        // asynchronous, from the pad
    input  wire        start,
    input  wire        in_valid,
    input  wire [1:0]  in_cmd,
    input  wire [15:0] in_data,
    output wire        busy,
    output wire        out_valid,
    output wire [31:0] out_data
);
    localparam [1:0] CMD_IFMAP  = 2'd0;
    localparam [1:0] CMD_WEIGHT = 2'd1;
    localparam [1:0] CMD_CONFIG = 2'd2;

    // ---------------------------------------------------------------- reset
    reg rst_meta_n, rst_sync_n;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rst_meta_n <= 1'b0;
            rst_sync_n <= 1'b0;
        end else begin
            rst_meta_n <= 1'b1;
            rst_sync_n <= rst_meta_n;
        end
    end

    // ---------------------------------------------------------------- input registers
    reg        start_q, in_valid_q;
    reg [1:0]  in_cmd_q;
    reg [15:0] in_data_q;

    always @(posedge clk or negedge rst_sync_n) begin
        if (!rst_sync_n) begin
            start_q    <= 1'b0;
            in_valid_q <= 1'b0;
        end else begin
            start_q    <= start & ~busy;
            in_valid_q <= in_valid & ~busy;
        end
    end

    always @(posedge clk) begin
        in_cmd_q  <= in_cmd;
        in_data_q <= in_data;
    end

    // ---------------------------------------------------------------- SIPO
    reg  [1:0]  beat;
    reg  [47:0] sreg;
    reg  [9:0]  ifmap_wa;
    reg  [10:0] weight_wa;

    wire        take     = in_valid_q & ~busy;
    wire        word_end = take & (beat == 2'd3);
    wire [63:0] word     = {in_data_q, sreg};
    wire        wr_ifmap  = word_end & (in_cmd_q == CMD_IFMAP);
    wire        wr_weight = word_end & (in_cmd_q == CMD_WEIGHT);
    wire        wr_config = word_end & (in_cmd_q == CMD_CONFIG);

    always @(posedge clk or negedge rst_sync_n) begin
        if (!rst_sync_n) begin
            beat      <= 2'd0;
            ifmap_wa  <= 10'd0;
            weight_wa <= 11'd0;
        end else begin
            if (take)
                beat <= beat + 2'd1;
            if (wr_config) begin
                ifmap_wa  <= 10'd0;
                weight_wa <= 11'd0;
            end else begin
                if (wr_ifmap)
                    ifmap_wa <= ifmap_wa + 10'd1;
                if (wr_weight)
                    weight_wa <= weight_wa + 11'd1;
            end
        end
    end

    always @(posedge clk) begin
        if (take)
            sreg <= {in_data_q, sreg[47:16]};
    end

    // ---------------------------------------------------------------- config register
    reg [1:0] cfg_mode;
    reg       cfg_pad;
    reg [4:0] cfg_h, cfg_w;
    reg [5:0] cfg_cin, cfg_cout;

    always @(posedge clk) begin
        if (wr_config) begin
            cfg_mode <= word[1:0];
            cfg_pad  <= word[8];
            cfg_h    <= word[20:16];
            cfg_w    <= word[28:24];
            cfg_cin  <= word[37:32];
            cfg_cout <= word[45:40];
        end
    end

    // ---------------------------------------------------------------- core
    conv_acc_core u_core (
        .clk              (clk),
        .rst_n            (rst_sync_n),
        .cfg_mode         (cfg_mode),
        .cfg_h            (cfg_h),
        .cfg_w            (cfg_w),
        .cfg_cin          (cfg_cin),
        .cfg_cout         (cfg_cout),
        .cfg_pad          (cfg_pad),
        .start            (start_q),
        .busy             (busy),
        .done             (),
        .host_ifmap_we    (wr_ifmap),
        .host_ifmap_addr  (ifmap_wa),
        .host_ifmap_wdata (word),
        .host_weight_we   (wr_weight),
        .host_weight_addr (weight_wa),
        .host_weight_wdata(word),
        .out_valid        (out_valid),
        .out_data         (out_data),
        .out_last         ()
    );
endmodule

`default_nettype wire
