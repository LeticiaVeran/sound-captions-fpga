// ============================================================================
// top.v - SOUND CAPTIONS: main file that connects everything
// Board: Digilent Nexys A7 (Artix-7, 50T or 100T)
// ============================================================================
//
// WHAT THE PROJECT DOES
//   The board listens to the room with its own microphone, a small neural
//   network inside the chip decides which sound is happening, and the answer
//   is shown as a caption on a VGA monitor. Made for deaf people.
//
// HOW THE DATA FLOWS
//
//   microphone.v ──► frequency_bands.v ──► moving average ──► neural_network.v
//   (audio samples)   (16 band energies)    (in this file)     (class 0..5)
//                                                                  │
//                         screen.v (VGA) ◄── voting (this file) ◄──┘
//                         LEDs, USB serial to the PC
//
// SWITCH SW0
//   SW0 = 0 (down): NORMAL MODE  - shows the sound on the screen, blinks the
//                                  border and LEDs on a new sound, and sends
//                                  the class number to the PC.
//   SW0 = 1 (up)  : COLLECT MODE - sends the 16 band values of every window to
//                                  the PC, so you can record new training data.
//
// LEDS
//   LED0..LED5 : which sound is shown (one LED per class)
//   LED6..LED13: blink together during an alert
//   LED14      : toggles every window (shows that the system is alive)
//   LED15      : on in collect mode
// ============================================================================
module top (
    input  wire        CLK100MHZ,       // 100 MHz clock from the board
    input  wire        CPU_RESETN,      // red reset button (0 when pressed)
    input  wire [0:0]  SW,              // switch SW0
    output wire        M_CLK,           // microphone clock
    input  wire        M_DATA,          // microphone data
    output wire        M_LRSEL,         // microphone channel select
    output wire [3:0]  VGA_R, VGA_G, VGA_B,
    output wire        VGA_HS, VGA_VS,
    output wire        UART_RXD_OUT,    // serial data from the FPGA to the PC (USB)
    output wire [15:0] LED
);

    wire clk = CLK100MHZ;

    // ------------------------------------------------------------------------
    // Reset and switch: pass them through flip-flops (synchronizers)
    // ------------------------------------------------------------------------
    reg [2:0] reset_sync = 3'b111;
    always @(posedge clk) reset_sync <= {reset_sync[1:0], ~CPU_RESETN};
    wire reset = reset_sync[2];

    reg switch_sync, collect_mode;
    always @(posedge clk) begin
        switch_sync  <= SW[0];
        collect_mode <= switch_sync;
    end

    assign M_LRSEL = 1'b0;   // microphone sends data on the rising edge of M_CLK

    // ------------------------------------------------------------------------
    // 1) Microphone -> audio samples
    // ------------------------------------------------------------------------
    wire signed [15:0] sample;
    wire               sample_ready;

    microphone mic (
        .clk(clk), .reset(reset),
        .mic_clk(M_CLK), .mic_data(M_DATA),
        .sample(sample), .sample_ready(sample_ready)
    );

    // ------------------------------------------------------------------------
    // 2) Audio samples -> 16 frequency band values (one set every ~33 ms)
    // ------------------------------------------------------------------------
    wire [127:0] band_values;
    wire         bands_ready;

    frequency_bands bands (
        .clk(clk), .reset(reset),
        .sample(sample), .sample_ready(sample_ready),
        .band_values(band_values), .bands_ready(bands_ready)
    );

    // ------------------------------------------------------------------------
    // 3) Moving average of each band (gives the network some "memory")
    //    average = average + (new_value - average) / 8
    //    This follows the sound over the last ~8 windows (~0.26 s).
    //    The average is kept with 8 extra fraction bits (value * 256) so it
    //    can change smoothly. The network gets: 16 current values + 16 averages.
    // ------------------------------------------------------------------------
    reg [15:0]  average_x256 [0:15];     // averages, multiplied by 256
    reg [127:0] average_values;          // the 16 averages, 8 bits each
    reg         network_start;
    integer     b;

    always @(posedge clk) begin
        network_start <= 1'b0;
        if (reset) begin
            for (b = 0; b < 16; b = b + 1) average_x256[b] <= 16'd0;
        end else if (bands_ready) begin
            for (b = 0; b < 16; b = b + 1) begin
                // new_average = average + (value*256 - average) / 8   (">>> 3" = divide by 8)
                average_x256[b] <= average_x256[b] +
                    (($signed({1'b0, band_values[b*8 +: 8], 8'd0}) - $signed({1'b0, average_x256[b]})) >>> 3);
                // same calculation, divided by 256 to get back to 0..255
                average_values[b*8 +: 8] <= (average_x256[b] +
                    (($signed({1'b0, band_values[b*8 +: 8], 8'd0}) - $signed({1'b0, average_x256[b]})) >>> 3)) >> 8;
            end
            network_start <= 1'b1;       // start the network one clock later
        end
    end

    // ------------------------------------------------------------------------
    // 4) Neural network: 32 inputs -> class number 0..5
    // ------------------------------------------------------------------------
    wire [2:0] network_answer;
    wire       network_done;

    neural_network brain (
        .clk(clk), .reset(reset),
        .inputs({average_values, band_values}),   // inputs 0..15 = bands, 16..31 = averages
        .start(network_start),
        .answer(network_answer), .done(network_done)
    );

    // ------------------------------------------------------------------------
    // 5) Voting: avoid false alarms
    //    The network answers every 33 ms, and sometimes it is wrong for one
    //    window. So we keep the last 16 answers and only show a sound when it
    //    got at least VOTES_NEEDED votes (8 of 16, about 0.5 s).
    //    After the last detection, the caption stays for HOLD_WINDOWS windows
    //    (~3 s) and then goes back to "ALL QUIET".
    //    Right after reset we wait WARMUP_WINDOWS windows so the moving
    //    averages can settle first.
    // ------------------------------------------------------------------------
    localparam VOTES_NEEDED   = 8;
    localparam HOLD_WINDOWS   = 90;
    localparam WARMUP_WINDOWS = 40;

    reg [47:0] last_answers;     // last 16 answers, 3 bits each (newest in bits 2:0)
    reg [2:0]  shown_class;      // what is on the screen right now
    reg [6:0]  hold_counter;     // windows left before the caption can go away
    reg [5:0]  warmup_counter;
    reg        check_votes;      // 1 = a new answer was just stored
    reg        new_event;        // 1 for one clock when the shown sound changes

    // counts how many of the 16 stored answers are equal to 'which'
    function [4:0] count_votes(input [47:0] answers, input [2:0] which);
        integer v;
        begin
            count_votes = 0;
            for (v = 0; v < 16; v = v + 1)
                if (answers[v*3 +: 3] == which) count_votes = count_votes + 1;
        end
    endfunction

    wire [2:0] newest_answer = last_answers[2:0];
    wire [4:0] newest_votes  = count_votes(last_answers, newest_answer);
    wire [4:0] quiet_votes   = count_votes(last_answers, 3'd0);
    wire [4:0] confidence    = count_votes(last_answers, shown_class);   // for the screen bar

    always @(posedge clk) begin
        check_votes <= 1'b0;
        new_event   <= 1'b0;

        if (reset) begin
            last_answers   <= 0;
            shown_class    <= 0;
            hold_counter   <= 0;
            warmup_counter <= 0;
        end else begin
            // still warming up: just count windows
            if (network_done && warmup_counter != WARMUP_WINDOWS)
                warmup_counter <= warmup_counter + 1;

            // store each new answer (shift the list, newest goes in bits 2:0)
            if (network_done && warmup_counter == WARMUP_WINDOWS) begin
                last_answers <= {last_answers[44:0], network_answer};
                check_votes  <= 1'b1;
                if (hold_counter != 0) hold_counter <= hold_counter - 1;
            end

            // one clock later, look at the votes
            if (check_votes) begin
                if (newest_answer != 0 && newest_votes >= VOTES_NEEDED) begin
                    // a sound won the vote
                    hold_counter <= HOLD_WINDOWS;
                    if (newest_answer != shown_class) begin
                        shown_class <= newest_answer;
                        new_event   <= 1'b1;
                    end
                end else if (shown_class != 0 && hold_counter == 0 && quiet_votes >= 12) begin
                    // the room is quiet again
                    shown_class <= 0;
                    new_event   <= 1'b1;
                end
            end
        end
    end

    // ------------------------------------------------------------------------
    // 6) Screen. The alert (blinking border) lasts the first ~1.5 s of a sound.
    // ------------------------------------------------------------------------
    wire alert = (shown_class != 0) && (hold_counter > HOLD_WINDOWS - 45);

    screen display (
        .clk(clk), .reset(reset),
        .shown_class(shown_class), .confidence(confidence),
        .band_values(band_values), .collect_mode(collect_mode), .alert(alert),
        .vga_red(VGA_R), .vga_green(VGA_G), .vga_blue(VGA_B),
        .vga_hsync(VGA_HS), .vga_vsync(VGA_VS)
    );

    // ------------------------------------------------------------------------
    // 7) Serial messages to the PC (115200 baud)
    //    Collect mode: every window sends 18 bytes: 0xAA 0x55 band0 ... band15
    //                  (0xAA 0x55 is a "start marker" so the PC knows where a
    //                   packet begins)
    //    Normal mode : on each new event sends the class as text ('0'..'5')
    //                  followed by a newline
    // ------------------------------------------------------------------------
    reg  [127:0] saved_bands;     // copy of the bands being sent
    reg  [4:0]   byte_index;      // which byte of the message we are sending
    reg  [4:0]   message_length;
    reg  [1:0]   send_state;
    reg          uart_send;
    reg  [7:0]   uart_byte;
    reg  [7:0]   event_char;
    wire         uart_busy;

    localparam SEND_IDLE = 2'd0, SEND_BYTE = 2'd1, SEND_WAIT = 2'd2;

    always @(posedge clk) begin
        uart_send <= 1'b0;
        if (reset) begin
            send_state <= SEND_IDLE;
        end else begin
            case (send_state)
            SEND_IDLE: begin
                if (collect_mode && bands_ready) begin
                    saved_bands    <= band_values;
                    byte_index     <= 0;
                    message_length <= 18;
                    send_state     <= SEND_BYTE;
                end else if (!collect_mode && new_event) begin
                    event_char     <= 8'h30 + shown_class;   // '0' + class
                    byte_index     <= 0;
                    message_length <= 2;
                    send_state     <= SEND_BYTE;
                end
            end

            SEND_BYTE: begin
                if (!uart_busy) begin
                    if (collect_mode)
                        uart_byte <= (byte_index == 0) ? 8'hAA :
                                     (byte_index == 1) ? 8'h55 :
                                     saved_bands[(byte_index - 2) * 8 +: 8];
                    else
                        uart_byte <= (byte_index == 0) ? event_char : 8'h0A;   // 0x0A = newline
                    uart_send  <= 1'b1;
                    send_state <= SEND_WAIT;
                end
            end

            SEND_WAIT: begin
                if (uart_busy) begin     // the sender has taken the byte
                    if (byte_index == message_length - 1) send_state <= SEND_IDLE;
                    else begin
                        byte_index <= byte_index + 1;
                        send_state <= SEND_BYTE;
                    end
                end
            end

            default: send_state <= SEND_IDLE;
            endcase
        end
    end

    uart_sender #(.CLKS_PER_BIT(868)) serial_to_pc (    // 100 MHz / 115200 = 868
        .clk(clk), .reset(reset),
        .data(uart_byte), .send(uart_send),
        .tx(UART_RXD_OUT), .busy(uart_busy)
    );

    // ------------------------------------------------------------------------
    // 8) LEDs
    // ------------------------------------------------------------------------
    reg alive_led = 1'b0;
    always @(posedge clk) if (bands_ready) alive_led <= ~alive_led;

    reg [22:0] blink_counter = 23'd0;          // bit 22 toggles about 6 times per second
    always @(posedge clk) blink_counter <= blink_counter + 1;

    assign LED[5:0]  = 6'b1 << shown_class;
    assign LED[13:6] = (alert && blink_counter[22]) ? 8'hFF : 8'd0;
    assign LED[14]   = alive_led;
    assign LED[15]   = collect_mode;

endmodule
