// ============================================================================
// microphone.v - Reads the Nexys A7 microphone and turns it into normal audio
// ============================================================================
//
// THE BIG PICTURE
//   The microphone on the board does not give us normal audio numbers.
//   It sends ONE BIT at a time, very fast (2.5 million bits per second).
//   This is called PDM (Pulse Density Modulation):
//     - a loud positive sound  -> lots of 1s
//     - a loud negative sound  -> lots of 0s
//     - silence                -> about half 1s and half 0s
//
//   To get a normal audio sample (a 16-bit number), we "average" many bits.
//   We use a CIC filter for that. A CIC filter is just a few adders that
//   add things up (integrators) and a few subtractors (combs). It is a very
//   cheap way to average lots of bits.
//
//   We keep 1 audio sample out of every 160 bits:
//       2,500,000 bits/s / 160 = 15,625 audio samples per second
//   That is enough to hear sounds up to about 7.8 kHz.
//
// STEPS INSIDE THIS FILE
//   1. Make the microphone clock (2.5 MHz) from the board clock (100 MHz)
//   2. Read one bit from the microphone on each microphone clock
//   3. CIC filter: 4 integrators (run at 2.5 MHz)
//   4. CIC filter: 4 combs        (run at 15,625 Hz)
//   5. Scale the result to 16 bits and remove the DC offset (the "zero" level)
// ============================================================================
module microphone (
    input  wire               clk,            // 100 MHz board clock
    input  wire               reset,          // 1 = reset everything
    output reg                mic_clk,        // clock we send to the microphone (2.5 MHz)
    input  wire               mic_data,       // 1-bit data coming from the microphone
    output reg signed [15:0]  sample,         // audio sample (signed 16-bit number)
    output reg                sample_ready    // 1 for one clock when 'sample' is new
);

    // ------------------------------------------------------------------------
    // STEP 1: make the 2.5 MHz microphone clock
    // 100 MHz / 2.5 MHz = 40 board clocks per microphone clock.
    // We flip mic_clk every 20 board clocks (20 high + 20 low = 40).
    // ------------------------------------------------------------------------
    reg [4:0] clk_counter;     // counts 0..19
    reg       bit_tick;        // 1 for one board clock when we should read a bit

    always @(posedge clk) begin
        bit_tick <= 1'b0;
        if (reset) begin
            clk_counter <= 5'd0;
            mic_clk     <= 1'b0;
        end else if (clk_counter == 5'd19) begin
            clk_counter <= 5'd0;
            mic_clk     <= ~mic_clk;
            // We read the data at the END of the high half of mic_clk.
            // (With M_LRSEL = 0 the microphone puts its data out on the
            //  rising edge, so it is stable at this moment.)
            if (mic_clk == 1'b1) bit_tick <= 1'b1;
        end else begin
            clk_counter <= clk_counter + 5'd1;
        end
    end

    // ------------------------------------------------------------------------
    // STEP 2: read the microphone bit safely
    // The signal comes from outside the chip, so we pass it through two
    // flip-flops first ("synchronizer"). This avoids random glitches.
    // ------------------------------------------------------------------------
    reg data_sync1, data_sync2;
    always @(posedge clk) begin
        data_sync1 <= mic_data;
        data_sync2 <= data_sync1;
    end

    // Treat the bit as +1 or -1 (instead of 1 or 0), so silence averages to 0.
    wire signed [35:0] bit_value = data_sync2 ? 36'sd1 : -36'sd1;

    // ------------------------------------------------------------------------
    // STEP 3: CIC integrators (4 adders in a chain, run on every bit)
    // Each integrator keeps adding its input to a running total.
    // The numbers get big, so we use 36 bits. Overflow is OK here: the comb
    // stage later undoes it exactly (this is a known property of CIC filters).
    // ------------------------------------------------------------------------
    reg signed [35:0] integ1, integ2, integ3, integ4;
    reg [7:0] decim_counter;   // counts bits 0..159
    reg       decim_tick;      // 1 when we have collected 160 bits

    always @(posedge clk) begin
        decim_tick <= 1'b0;
        if (reset) begin
            integ1 <= 0; integ2 <= 0; integ3 <= 0; integ4 <= 0;
            decim_counter <= 0;
        end else if (bit_tick) begin
            integ1 <= integ1 + bit_value;
            integ2 <= integ2 + integ1;
            integ3 <= integ3 + integ2;
            integ4 <= integ4 + integ3;
            if (decim_counter == 8'd159) begin
                decim_counter <= 0;
                decim_tick    <= 1'b1;     // time to make one audio sample
            end else begin
                decim_counter <= decim_counter + 8'd1;
            end
        end
    end

    // ------------------------------------------------------------------------
    // STEP 4: CIC combs (4 subtractors, run once per audio sample)
    // Each comb = "this value minus the previous value".
    // Integrators + combs together = a strong averaging (low-pass) filter.
    // ------------------------------------------------------------------------
    reg signed [35:0] prev0, comb1, prev1, comb2, prev2, comb3, prev3, comb4;
    reg               comb_ready;

    always @(posedge clk) begin
        comb_ready <= 1'b0;
        if (reset) begin
            prev0 <= 0; comb1 <= 0; prev1 <= 0; comb2 <= 0;
            prev2 <= 0; comb3 <= 0; prev3 <= 0; comb4 <= 0;
        end else if (decim_tick) begin
            comb1 <= integ4 - prev0;   prev0 <= integ4;
            comb2 <= comb1  - prev1;   prev1 <= comb1;
            comb3 <= comb2  - prev2;   prev2 <= comb2;
            comb4 <= comb3  - prev3;   prev3 <= comb3;
            comb_ready <= 1'b1;
        end
    end
    // Note: the 4 combs form a small pipeline, so the output comes out a few
    // samples late. That delay does not change the sound at all.

    // ------------------------------------------------------------------------
    // STEP 5: scale to 16 bits and remove the DC offset
    // The CIC output can reach about +/- 655 million. Dividing by 32768
    // (shift right by 15) brings it to about +/- 20000, which fits in 16 bits.
    // Then we subtract a slow moving average ("dc_level") so that silence
    // sits exactly at 0.
    // ------------------------------------------------------------------------
    wire signed [35:0] scaled = comb4 >>> 15;

    // clamp to the 16-bit range, just in case
    wire signed [15:0] clamped = (scaled >  36'sd32767) ?  16'sd32767 :
                                 (scaled < -36'sd32768) ? -16'sd32768 :
                                  scaled[15:0];

    // dc_level has 8 extra fraction bits (value * 256) so it can move slowly
    reg  signed [23:0] dc_level;
    wire signed [23:0] clamped_x256 = {clamped, 8'd0};
    wire signed [23:0] dc_error     = clamped_x256 - dc_level;

    always @(posedge clk) begin
        sample_ready <= 1'b0;
        if (reset) begin
            dc_level <= 0;
            sample   <= 0;
        end else if (comb_ready) begin
            dc_level     <= dc_level + (dc_error >>> 8);   // move 1/256 of the way
            sample       <= clamped - dc_level[23:8];      // remove the DC level
            sample_ready <= 1'b1;
        end
    end

endmodule
