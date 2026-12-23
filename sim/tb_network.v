`timescale 1ns/1ps
// ============================================================================
// tb_network.v - Test: runs the neural network over the vectors of
// network_inputs.hex and writes one answer per line to network_answers.txt.
// It is called by check_network.py, which compares the answers with Python.
// ============================================================================
module tb;
parameter MAX_VECTORS = 4096;
reg clk = 0; always #5 clk = ~clk;
reg reset = 1, start = 0;
reg [255:0] vectors [0:MAX_VECTORS-1];
reg [255:0] inputs;
wire [2:0] answer; wire done;
integer count, n, f;

neural_network dut (.clk(clk), .reset(reset), .inputs(inputs), .start(start), .answer(answer), .done(done));

initial begin
    if (!$value$plusargs("N=%d", count)) count = 0;
    $readmemh("network_inputs.hex", vectors, 0, count - 1);
    f = $fopen("network_answers.txt", "w");
    #40 @(negedge clk) reset = 0;
    for (n = 0; n < count; n = n + 1) begin
        @(negedge clk) inputs = vectors[n]; start = 1;
        @(negedge clk) start = 0;
        @(posedge done); @(negedge clk) $fdisplay(f, "%0d", answer);
    end
    $fclose(f); $finish;
end
endmodule
