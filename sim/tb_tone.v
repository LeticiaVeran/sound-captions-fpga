`timescale 1ns/1ps
// ============================================================================
// tb_tone.v - Test: plays a pure tone into the "microphone" and prints the
// 16 band values of each window.
// Expected: the band closest to the tone frequency has the highest value.
//   +F=305  -> band 3 is the highest
//   +F=1068 -> band 8 is the highest
//   +F=4700 -> band 14 is the highest
// How to run (from the hdl/mem folder):
//   iverilog -g2005 -I. -o tone.vvp ../../sim/tb_tone.v ../*.v
//   vvp tone.vvp +F=1068
// ============================================================================
module tb;
reg clk = 0; always #5 clk = ~clk;          // 100 MHz
reg reset_n = 0;
reg [0:0] sw = 1;                            // collect mode
wire mic_clk; reg mic_data = 0; wire lrsel;
wire [3:0] r, g, b; wire hs, vs, tx; wire [15:0] led;

top dut (.CLK100MHZ(clk), .CPU_RESETN(reset_n), .SW(sw), .M_CLK(mic_clk), .M_DATA(mic_data),
         .M_LRSEL(lrsel), .VGA_R(r), .VGA_G(g), .VGA_B(b), .VGA_HS(hs), .VGA_VS(vs),
         .UART_RXD_OUT(tx), .LED(led));

// A simple "fake microphone": turns a sine wave into 1-bit PDM (sigma-delta)
real t = 0, error_sum = 0, wave, out_bit = 0, freq;
initial if (!$value$plusargs("F=%f", freq)) freq = 1068.0;
always @(posedge mic_clk) begin
    wave      = 0.4 * $sin(6.283185307 * freq * t);
    t         = t + 1.0 / 2.5e6;
    error_sum = error_sum + wave - out_bit;
    out_bit   = (error_sum > 0) ? 1.0 : -1.0;
    mic_data <= (out_bit > 0);
end

integer window = 0, i;
always @(posedge dut.bands_ready) begin
    #1 window = window + 1;
    $write("window %0d:", window);
    for (i = 0; i < 16; i = i + 1) $write(" %3d", dut.band_values[i*8 +: 8]);
    $display("");
    if (window == 3) $finish;      // the first window includes the start-up, look at 2 and 3
end

initial #100 reset_n = 1;
endmodule
