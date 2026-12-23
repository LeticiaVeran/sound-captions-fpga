`timescale 1ns/1ps
// Draws one full VGA frame and saves it as an image (screen.ppm)
module tb;
reg clk = 0; always #5 clk = ~clk;
reg reset = 1;
wire [3:0] r, g, b; wire hs, vs;
reg [127:0] bands; integer i, f; reg [9:0] px, py;
reg [11:0] picture [0:640*480-1];
screen dut (.clk(clk), .reset(reset), .shown_class(3'd3), .confidence(5'd13), .band_values(bands),
            .collect_mode(1'b0), .alert(1'b0), .vga_red(r), .vga_green(g), .vga_blue(b),
            .vga_hsync(hs), .vga_vsync(vs));
initial begin
  // example band values for the bars
  bands = {8'd70,8'd80,8'd90,8'd120,8'd150,8'd170,8'd160,8'd190,8'd210,8'd180,8'd140,8'd120,8'd110,8'd95,8'd85,8'd75};
  #40 reset = 0;
  wait (dut.y == 1); wait (dut.y == 0); wait (dut.y == 1);   // one complete frame
  f = $fopen("screen.ppm", "w"); $fwrite(f, "P3\n640 480\n15\n");
  for (i = 0; i < 640*480; i = i + 1) $fwrite(f, "%0d %0d %0d\n", picture[i][11:8], picture[i][7:4], picture[i][3:0]);
  $fclose(f); $finish;
end
// the color output is one clock behind the position x_2/y_2
always @(posedge clk) begin
  px <= dut.x_2; py <= dut.y_2;
  if (px < 640 && py < 480) picture[py*640 + px] <= {r, g, b};
end
endmodule
