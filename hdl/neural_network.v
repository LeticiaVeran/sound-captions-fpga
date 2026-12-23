// ============================================================================
// neural_network.v - A small neural network that decides which sound it is
// ============================================================================
//
// THE BIG PICTURE
//   Input : 32 numbers that describe the sound right now
//             - 16 band energies of the current window   (from frequency_bands.v)
//             - 16 moving averages of those bands        (from top.v)
//   Output: one of 6 answers (classes):
//             0 = all quiet   1 = doorbell   2 = alarm
//             3 = baby crying 4 = knocking   5 = someone talking
//
// THE NETWORK (a "multilayer perceptron")
//   32 inputs  ->  64 hidden neurons  ->  6 output scores
//
//   Hidden neuron j:
//       sum_j  = bias1[j] + (w1[j][0]*x0 + w1[j][1]*x1 + ... + w1[j][31]*x31)
//       h_j    = sum_j shifted right by HIDDEN_SHIFT, limited to 0..127
//                (negative values become 0: this is the "ReLU" rule)
//
//   Output score k:
//       score_k = bias2[k] + (w2[k][0]*h0 + ... + w2[k][63]*h63)
//
//   Answer = the class with the highest score.
//
// WHERE DO THE WEIGHTS COME FROM?
//   They were learned on a computer (python/train.py) and saved in the files
//   hdl/mem/*.mem. Vivado copies those files into the chip when it builds the
//   design. All weights are small whole numbers (8 bits), so the chip only
//   needs simple integer math - no decimals.
//
// HOW IT RUNS
//   We have only ONE multiplier and we reuse it for every multiplication:
//   32*64 + 64*6 = 2432 multiplications, one per clock = about 25 microseconds.
//   That is tiny compared to the 33 ms between two windows.
// ============================================================================
module neural_network #(
    parameter NUM_INPUTS  = 32,
    parameter NUM_HIDDEN  = 64,
    parameter NUM_CLASSES = 6
)(
    input  wire                      clk,
    input  wire                      reset,
    input  wire [NUM_INPUTS*8-1:0]   inputs,     // 32 values x 8 bits (input 0 = bits 7:0)
    input  wire                      start,      // 1 for one clock = start a new decision
    output reg  [2:0]                answer,     // the winning class (0..5)
    output reg                       done        // 1 for one clock when 'answer' is new
);

    // HIDDEN_SHIFT is written by python/train.py together with the weights
    `include "network_params.vh"

    // ------------------------------------------------------------------------
    // Weight memories, filled from the .mem files when the design is built
    // ------------------------------------------------------------------------
    reg signed [7:0]  layer1_weights [0:NUM_INPUTS*NUM_HIDDEN-1];   // index = j*32 + i
    reg signed [31:0] layer1_biases  [0:NUM_HIDDEN-1];
    reg signed [7:0]  layer2_weights [0:NUM_HIDDEN*NUM_CLASSES-1];  // index = k*64 + j
    reg signed [31:0] layer2_biases  [0:NUM_CLASSES-1];

    initial begin
        $readmemh("layer1_weights.mem", layer1_weights);
        $readmemh("layer1_biases.mem",  layer1_biases);
        $readmemh("layer2_weights.mem", layer2_weights);
        $readmemh("layer2_biases.mem",  layer2_biases);
    end

    // ------------------------------------------------------------------------
    // Working storage
    // ------------------------------------------------------------------------
    reg signed [8:0]  x      [0:NUM_INPUTS-1];   // inputs centered around 0 (-128..127)
    reg        [6:0]  hidden [0:NUM_HIDDEN-1];   // hidden neuron outputs (0..127)
    reg signed [31:0] sum;                       // running sum (accumulator)
    reg signed [31:0] best_score;                // best output score so far
    reg [2:0]         best_class;                // class of the best score
    reg [6:0]         i;                         // input counter
    reg [6:0]         j;                         // hidden neuron counter
    reg [2:0]         k;                         // output class counter
    integer           n;

    localparam IDLE           = 3'd0,
               HIDDEN_SUM     = 3'd1,   // add up inputs for hidden neuron j
               HIDDEN_FINISH  = 3'd2,   // apply ReLU + shift, go to next neuron
               OUTPUT_SUM     = 3'd3,   // add up hidden values for output k
               OUTPUT_FINISH  = 3'd4;   // compare with the best score so far
    reg [2:0] state;

    wire signed [31:0] sum_shifted = sum >>> HIDDEN_SHIFT;

    always @(posedge clk) begin
        done <= 1'b0;

        if (reset) begin
            state  <= IDLE;
            answer <= 0;
        end else begin
            case (state)

            // ---------------- wait for 'start' -----------------------------
            IDLE: begin
                if (start) begin
                    // move each input from 0..255 to -128..127
                    for (n = 0; n < NUM_INPUTS; n = n + 1)
                        x[n] <= $signed({1'b0, inputs[n*8 +: 8]}) - 9'sd128;
                    i     <= 0;
                    j     <= 0;
                    sum   <= layer1_biases[0];
                    state <= HIDDEN_SUM;
                end
            end

            // ---------------- hidden layer -----------------------------------
            HIDDEN_SUM: begin
                sum <= sum + layer1_weights[j*NUM_INPUTS + i] * x[i];
                if (i == NUM_INPUTS - 1) state <= HIDDEN_FINISH;
                else                     i     <= i + 1;
            end

            HIDDEN_FINISH: begin
                // ReLU: negative -> 0. Then shift and limit to 127.
                if (sum[31])               hidden[j] <= 7'd0;
                else if (sum_shifted > 127) hidden[j] <= 7'd127;
                else                       hidden[j] <= sum_shifted[6:0];

                i <= 0;
                if (j == NUM_HIDDEN - 1) begin
                    // all hidden neurons done: start the output layer
                    j          <= 0;
                    k          <= 0;
                    sum        <= layer2_biases[0];
                    best_score <= 32'sh80000000;   // the smallest possible number
                    best_class <= 0;
                    state      <= OUTPUT_SUM;
                end else begin
                    j     <= j + 1;
                    sum   <= layer1_biases[j+1];
                    state <= HIDDEN_SUM;
                end
            end

            // ---------------- output layer -----------------------------------
            OUTPUT_SUM: begin
                sum <= sum + layer2_weights[k*NUM_HIDDEN + j] * $signed({1'b0, hidden[j]});
                if (j == NUM_HIDDEN - 1) state <= OUTPUT_FINISH;
                else                     j     <= j + 1;
            end

            OUTPUT_FINISH: begin
                // keep the class with the highest score
                if (sum > best_score) begin
                    best_score <= sum;
                    best_class <= k;
                end
                j <= 0;
                if (k == NUM_CLASSES - 1) begin
                    answer <= (sum > best_score) ? k : best_class;
                    done   <= 1'b1;
                    state  <= IDLE;
                end else begin
                    k     <= k + 1;
                    sum   <= layer2_biases[k+1];
                    state <= OUTPUT_SUM;
                end
            end

            default: state <= IDLE;
            endcase
        end
    end

endmodule
