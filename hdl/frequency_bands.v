// ============================================================================
// frequency_bands.v - Measures how loud the sound is in 16 frequency bands
// ============================================================================
//
// THE BIG PICTURE
//   Different sounds have energy at different pitches (frequencies):
//     - a smoke alarm beeps at about 3000 Hz
//     - a baby cry has strong energy around 400-1500 Hz
//     - a door knock is a short low "thud"
//   So, to recognize a sound, a good first step is to measure how much energy
//   the sound has at several frequencies. That is what this module does.
//
//   Every 512 audio samples (= 512 / 15625 = about 33 ms, called a "window")
//   we measure the energy at 16 frequencies, from about 150 Hz to 6000 Hz.
//
// HOW: THE GOERTZEL ALGORITHM
//   Goertzel is a cheap way to measure ONE frequency of a signal.
//   (It gives the same answer as one point of a Fourier transform.)
//   For each frequency we keep two numbers, s1 and s2, and for every audio
//   sample x we do:
//
//       s_new = x + coef * s1 - s2        (coef = 2*cos(2*pi*k/512))
//       s2    = s1
//       s1    = s_new
//
//   At the end of the window, the energy at that frequency is:
//
//       energy = s1*s1 + s2*s2 - coef*s1*s2
//
//   We run this 16 times (one per frequency), reusing the same multiplier.
//
// WHY A LOGARITHM AT THE END?
//   Energy numbers are huge and vary a lot (quiet vs loud). Taking log2:
//     - turns them into a small number from 0 to 255 (fits in 8 bits)
//     - behaves more like human hearing
//     - makes "louder" become simply "+ a constant", which is easier for the
//       neural network to learn.
//
// OUTPUT
//   band_values: 16 numbers of 8 bits each (band 0 = bits 7:0, band 1 = 15:8 ...)
//   bands_ready: 1 for one clock at the end of each window
// ============================================================================
module frequency_bands (
    input  wire               clk,
    input  wire               reset,
    input  wire signed [15:0] sample,         // audio sample from microphone.v
    input  wire               sample_ready,   // 1 when 'sample' is new
    output reg  [127:0]       band_values,    // 16 bands x 8 bits
    output reg                bands_ready     // 1 for one clock per window
);

    localparam WINDOW_SIZE = 512;   // samples per window (~33 ms)

    // ------------------------------------------------------------------------
    // The 16 Goertzel coefficients: coef = 2*cos(2*pi*k/512), stored as
    // whole numbers multiplied by 16384 (so 1.0 is written as 16384).
    // k is the frequency "bin": frequency = k * 15625 / 512.
    // ------------------------------------------------------------------------
    function signed [17:0] coefficient(input [3:0] band);
        case (band)
            4'd0:  coefficient =  18'sd32706;   // k=5   ~153 Hz
            4'd1:  coefficient =  18'sd32679;   // k=6   ~183 Hz
            4'd2:  coefficient =  18'sd32610;   // k=8   ~244 Hz
            4'd3:  coefficient =  18'sd32522;   // k=10  ~305 Hz
            4'd4:  coefficient =  18'sd32352;   // k=13  ~397 Hz
            4'd5:  coefficient =  18'sd32058;   // k=17  ~519 Hz
            4'd6:  coefficient =  18'sd31686;   // k=21  ~641 Hz
            4'd7:  coefficient =  18'sd30986;   // k=27  ~824 Hz
            4'd8:  coefficient =  18'sd29792;   // k=35  ~1068 Hz
            4'd9:  coefficient =  18'sd27897;   // k=45  ~1373 Hz
            4'd10: coefficient =  18'sd25073;   // k=57  ~1740 Hz
            4'd11: coefficient =  18'sd20160;   // k=74  ~2258 Hz
            4'd12: coefficient =  18'sd13279;   // k=94  ~2869 Hz
            4'd13: coefficient =  18'sd3212;    // k=120 ~3662 Hz
            4'd14: coefficient = -18'sd10279;   // k=154 ~4700 Hz
            default: coefficient = -18'sd24548; // k=197 ~6012 Hz
        endcase
    endfunction

    // ------------------------------------------------------------------------
    // Simple log2 of a 64-bit number, as an 8-bit value:
    //   upper 6 bits = position of the highest '1' bit  (the whole part of log2)
    //   lower 2 bits = the next 2 bits after it         (a rough fraction)
    // Example: 1000 = 0b1111101000 -> highest bit at position 9, next bits 11
    //          -> result = 9*4 + 3 = 39   (log2(1000) is about 9.97)
    // ------------------------------------------------------------------------
    function [7:0] log2_8bit(input [63:0] value);
        integer i;
        reg [5:0] top_bit;
        reg       found;
        begin
            top_bit = 0;
            found   = 0;
            for (i = 63; i >= 0; i = i - 1)
                if (!found && value[i]) begin
                    top_bit = i;
                    found   = 1;
                end
            if (!found)            log2_8bit = 8'd0;                               // value is 0
            else if (top_bit >= 2) log2_8bit = {top_bit, value[top_bit-1], value[top_bit-2]};
            else if (top_bit == 1) log2_8bit = {top_bit, value[0], 1'b0};
            else                   log2_8bit = {top_bit, 2'b00};
        end
    endfunction

    // the two Goertzel memory values for each of the 16 bands
    reg signed [31:0] s1 [0:15];
    reg signed [31:0] s2 [0:15];

    // ------------------------------------------------------------------------
    // State machine. We process the bands one after the other, using one
    // multiplier, because we have plenty of time: a new audio sample arrives
    // only every 6400 board clocks.
    // ------------------------------------------------------------------------
    localparam WAIT_SAMPLE  = 3'd0,   // wait for a new audio sample
               UPDATE_MUL   = 3'd1,   // multiply coef * s1 for the current band
               UPDATE_ADD   = 3'd2,   // finish the Goertzel step for that band
               ENERGY_MUL1  = 3'd3,   // end of window: start energy calculation
               ENERGY_WAIT  = 3'd4,   // extra clock so the multiplier can be fast
               ENERGY_SCALE = 3'd5,
               ENERGY_MUL2  = 3'd6,
               ENERGY_DONE  = 3'd7;   // energy -> log2 -> output, clear band

    reg [2:0]  state;
    reg [3:0]  band;               // which band we are working on (0..15)
    reg [8:0]  sample_count;       // samples so far in this window (0..511)
    reg signed [15:0] x;           // current audio sample (made smaller)
    reg signed [49:0] product, product_delayed;
    reg signed [63:0] s1_squared, s2_squared, cross_term;
    reg signed [31:0] coef_times_s1;
    reg signed [65:0] energy;
    integer k;

    wire signed [17:0] coef = coefficient(band);

    always @(posedge clk) begin
        bands_ready <= 1'b0;

        if (reset) begin
            state        <= WAIT_SAMPLE;
            band         <= 0;
            sample_count <= 0;
            for (k = 0; k < 16; k = k + 1) begin
                s1[k] <= 0;
                s2[k] <= 0;
            end
        end else begin
            case (state)

            // ---------------- wait for the next audio sample ----------------
            WAIT_SAMPLE: begin
                if (sample_ready) begin
                    x     <= sample >>> 2;     // divide by 4 so numbers stay small
                    band  <= 0;
                    state <= UPDATE_MUL;
                end
            end

            // ---------------- Goertzel step for one band (2 clocks) ---------
            UPDATE_MUL: begin
                product <= coef * s1[band];
                state   <= UPDATE_ADD;
            end

            UPDATE_ADD: begin
                // s_new = x + coef*s1 - s2   (product is coef*s1*16384, so >>> 14)
                s1[band] <= x + (product >>> 14) - s2[band];
                s2[band] <= s1[band];

                if (band == 4'd15) begin
                    band <= 0;
                    if (sample_count == WINDOW_SIZE - 1) begin
                        sample_count <= 0;
                        state        <= ENERGY_MUL1;   // window finished
                    end else begin
                        sample_count <= sample_count + 1;
                        state        <= WAIT_SAMPLE;
                    end
                end else begin
                    band  <= band + 1;
                    state <= UPDATE_MUL;
                end
            end

            // ---------------- end of window: energy of each band ------------
            // energy = s1*s1 + s2*s2 - coef*s1*s2
            ENERGY_MUL1: begin
                product    <= coef * s1[band];
                s1_squared <= s1[band] * s1[band];
                s2_squared <= s2[band] * s2[band];
                state      <= ENERGY_WAIT;
            end

            ENERGY_WAIT: begin
                product_delayed <= product;      // extra register helps timing
                state           <= ENERGY_SCALE;
            end

            ENERGY_SCALE: begin
                coef_times_s1 <= product_delayed >>> 14;
                state         <= ENERGY_MUL2;
            end

            ENERGY_MUL2: begin
                cross_term <= coef_times_s1 * s2[band];
                state      <= ENERGY_DONE;
            end

            ENERGY_DONE: begin
                energy = s1_squared + s2_squared - cross_term;
                // a negative result can only come from rounding: treat it as 0
                band_values[band*8 +: 8] <= energy[65] ? 8'd0 : log2_8bit(energy[63:0]);

                // clear this band so the next window starts fresh
                s1[band] <= 0;
                s2[band] <= 0;

                if (band == 4'd15) begin
                    band        <= 0;
                    bands_ready <= 1'b1;        // all 16 bands are ready
                    state       <= WAIT_SAMPLE;
                end else begin
                    band  <= band + 1;
                    state <= ENERGY_MUL1;
                end
            end

            endcase
        end
    end

endmodule
