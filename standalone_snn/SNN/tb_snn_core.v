`timescale 1ns/1ps
// Pushes test images into the SNN core and compares the 10 spike counts with the Python golden model.
module tb_snn_core;
    parameter NIMG = 10;          // start with 2 (about 5M clocks); raise to 10 for the full test
    reg clk = 0, rst = 1, start = 0, we = 0;
    reg [9:0] waddr = 0; reg [7:0] wdata = 0;
    wire [9:0] img_addr; wire [7:0] img_data;
    wire busy, done; wire [3:0] pred; wire [79:0] counts;

    img_ram  u_img (.clk(clk), .we(we), .waddr(waddr), .wdata(wdata), .raddr(img_addr), .rdata(img_data));
    snn_core dut   (.clk(clk), .rst(rst), .start(start), .img_data(img_data), .img_addr(img_addr),
                    .busy(busy), .done(done), .pred(pred), .counts(counts));

    always #5 clk = ~clk;        // 100 MHz

    reg [7:0] imgs     [0:10*784-1];
    reg [7:0] exp_cnt  [0:99];
    reg [7:0] exp_pred [0:9];
    integer k, p, c, errors = 0;

    initial begin
        $readmemh("test_images.mem", imgs);
        $readmemh("test_counts.mem", exp_cnt);
        $readmemh("test_pred.mem",   exp_pred);
        repeat (5) @(posedge clk); rst = 0; repeat (2) @(posedge clk);
        for (k = 0; k < NIMG; k = k + 1) begin
            for (p = 0; p < 784; p = p + 1) begin            // load image k into img_ram
                @(posedge clk); we <= 1; waddr <= p; wdata <= imgs[k*784 + p];
            end
            @(posedge clk); we <= 0; start <= 1;
            @(posedge clk); start <= 0;
            wait (done);                                      // network finished
            @(posedge clk);
            for (c = 0; c < 10; c = c + 1)
                if (counts[c*8 +: 8] !== exp_cnt[k*10 + c]) begin
                    errors = errors + 1;
                    $display("  image %0d digit %0d: HW count %0d, golden %0d  MISMATCH", k, c, counts[c*8 +: 8], exp_cnt[k*10 + c]);
                end
            if (pred !== exp_pred[k]) errors = errors + 1;
            $display("image %0d: predicted %0d, golden %0d", k, pred, exp_pred[k]);
        end
        if (errors == 0) $display("ALL PASS: spike counts identical to the golden model");
        else             $display("FAILED: %0d mismatches", errors);
        $finish;
    end
endmodule
