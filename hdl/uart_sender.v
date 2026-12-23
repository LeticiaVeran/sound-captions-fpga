// ============================================================================
// uart_sender.v - Sends one byte over a serial (UART) line
// ============================================================================
//
// The Nexys A7 has a USB-serial chip. Whatever we send on its pin shows up on
// the computer as a COM port (Windows) or /dev/ttyUSBx (Linux).
//
// UART "8N1" format, one byte:
//     idle line = 1
//     1 start bit (0)  ->  8 data bits (lowest bit first)  ->  1 stop bit (1)
//
// Each bit lasts CLKS_PER_BIT board clocks:
//     CLKS_PER_BIT = 100,000,000 / baud rate
//     115200 baud -> 868 clocks per bit
//
// How to use: put the byte on 'data' and set 'send' to 1 for one clock.
// 'busy' is 1 while the byte is being sent.
// ============================================================================
module uart_sender #(
    parameter CLKS_PER_BIT = 868
)(
    input  wire       clk,
    input  wire       reset,
    input  wire [7:0] data,     // byte to send
    input  wire       send,     // 1 for one clock = start sending 'data'
    output reg        tx,       // the serial output pin
    output wire       busy      // 1 while sending
);

    reg [13:0] clock_count;     // counts clocks inside one bit
    reg [3:0]  bit_number;      // which of the 10 bits we are sending (0..9)
    reg [9:0]  shift_reg;       // the 10 bits: stop + 8 data + start
    reg        sending;

    assign busy = sending;

    always @(posedge clk) begin
        if (reset) begin
            tx          <= 1'b1;    // idle line is high
            sending     <= 1'b0;
            clock_count <= 0;
            bit_number  <= 0;
        end else if (!sending) begin
            tx <= 1'b1;
            if (send) begin
                // order from right to left: start bit (0), data bits, stop bit (1)
                shift_reg   <= {1'b1, data, 1'b0};
                sending     <= 1'b1;
                clock_count <= 0;
                bit_number  <= 0;
            end
        end else begin
            tx <= shift_reg[0];     // always output the lowest bit
            if (clock_count == CLKS_PER_BIT - 1) begin
                clock_count <= 0;
                shift_reg   <= {1'b1, shift_reg[9:1]};   // move to the next bit
                if (bit_number == 4'd9) sending    <= 1'b0;  // all 10 bits sent
                else                    bit_number <= bit_number + 1;
            end else begin
                clock_count <= clock_count + 1;
            end
        end
    end

endmodule
