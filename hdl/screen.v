// ============================================================================
// screen.v - Draws the picture on the VGA monitor (640 x 480, 60 frames/s)
// ============================================================================
//
// WHAT THE SCREEN LOOKS LIKE
//  +--------------------------------------------------------------+
//  |                      SOUND CAPTIONS                          |  title
//  |                                                              |
//  |                      BABY CRYING                             |  sound name (big, colored)
//  |               [##############..........]                     |  confidence bar
//  |                                                              |
//  |      | |  ||| |||||  ||   |                                  |  16 frequency bars (live)
//  +--------------------------------------------------------------+
//  When a new sound is detected, a colored border blinks around the screen.
//
// HOW VGA WORKS (short version)
//   The monitor draws the picture one pixel at a time, left to right, top to
//   bottom, 60 times per second. We must say the color of each pixel exactly
//   when the monitor draws it. Two sync signals tell the monitor when a line
//   ends (HSYNC) and when the whole picture ends (VSYNC).
//   For 640x480 the pixel rate is 25 MHz = our 100 MHz clock divided by 4.
//
//   One line  = 800 pixel times: 640 visible + 16 + 96 (sync) + 48
//   One frame = 525 lines:       480 visible + 10 + 2  (sync) + 33
//
// HOW TEXT IS DRAWN
//   A "font memory" (font.mem) stores the shape of each letter: 12 rows of
//   8 pixels. To draw a big letter we simply repeat each font pixel
//   (2x2 for the title, 4x4 for the sound name).
//
// The drawing is done in 3 small steps (pipeline) so each step is fast:
//   step 1: find which letter / row / column we are on
//   step 2: read that row of the letter from the font memory
//   step 3: choose the final pixel color
// ============================================================================
module screen (
    input  wire         clk,             // 100 MHz
    input  wire         reset,
    input  wire [2:0]   shown_class,     // sound to show (0..5)
    input  wire [4:0]   confidence,      // 0..16 (votes in the last 16 windows)
    input  wire [127:0] band_values,     // 16 live frequency bands for the bars
    input  wire         collect_mode,    // 1 = data collection mode
    input  wire         alert,           // 1 = blink the border
    output reg  [3:0]   vga_red,
    output reg  [3:0]   vga_green,
    output reg  [3:0]   vga_blue,
    output reg          vga_hsync,
    output reg          vga_vsync
);

    // ------------------------------------------------------------------------
    // Pixel position counters
    // ------------------------------------------------------------------------
    reg [1:0] pixel_divider;                        // counts 0..3
    wire      pixel_tick = (pixel_divider == 2'd3); // 1 every 4 clocks = 25 MHz
    reg [9:0] x;                                    // horizontal position 0..799
    reg [9:0] y;                                    // vertical position   0..524

    always @(posedge clk) begin
        if (reset) begin
            pixel_divider <= 0;
            x <= 0;
            y <= 0;
        end else begin
            pixel_divider <= pixel_divider + 1;
            if (pixel_tick) begin
                if (x == 799) begin
                    x <= 0;
                    y <= (y == 524) ? 10'd0 : y + 1;
                end else begin
                    x <= x + 1;
                end
            end
        end
    end

    wire visible = (x < 640) && (y < 480);
    wire hsync_n = ~((x >= 656) && (x < 752));   // sync pulses are active-low
    wire vsync_n = ~((y >= 490) && (y < 492));

    // ------------------------------------------------------------------------
    // The texts. Each string is padded with spaces to a fixed length.
    // ------------------------------------------------------------------------
    localparam [127:0] NAME0 = "ALL QUIET       ";   // 16 characters each
    localparam [127:0] NAME1 = "DOORBELL        ";
    localparam [127:0] NAME2 = "ALARM!          ";
    localparam [127:0] NAME3 = "BABY CRYING     ";
    localparam [127:0] NAME4 = "KNOCKING        ";
    localparam [127:0] NAME5 = "SOMEONE TALKING ";
    localparam [159:0] TITLE_NORMAL  = "SOUND CAPTIONS      ";   // 20 characters
    localparam [159:0] TITLE_COLLECT = "DATA COLLECTION MODE";

    function [127:0] class_name(input [2:0] c);
        case (c)
            0: class_name = NAME0;  1: class_name = NAME1;  2: class_name = NAME2;
            3: class_name = NAME3;  4: class_name = NAME4;  default: class_name = NAME5;
        endcase
    endfunction

    function [4:0] class_name_length(input [2:0] c);   // real number of letters
        case (c)
            0: class_name_length = 9;   1: class_name_length = 8;   2: class_name_length = 6;
            3: class_name_length = 11;  4: class_name_length = 8;   default: class_name_length = 15;
        endcase
    endfunction

    function [11:0] class_color(input [2:0] c);        // 12-bit color: 4 red, 4 green, 4 blue
        case (c)
            0: class_color = 12'h3E5;      // green  - all quiet
            1: class_color = 12'hFE2;      // yellow - doorbell
            2: class_color = 12'hF22;      // red    - alarm
            3: class_color = 12'hF6D;      // pink   - baby crying
            4: class_color = 12'h2DF;      // cyan   - knocking
            default: class_color = 12'hF92;// orange - someone talking
        endcase
    endfunction

    // ------------------------------------------------------------------------
    // Font memory: characters 32..95 (space, digits, A-Z, some symbols),
    // 12 rows each, 8 pixels per row (leftmost pixel = highest bit).
    // ------------------------------------------------------------------------
    reg [7:0] font [0:767];
    initial $readmemh("font.mem", font);

    // ------------------------------------------------------------------------
    // STEP 1: where are we? (title area or sound-name area, which letter)
    // ------------------------------------------------------------------------
    // Title: letters 16 px wide (2x), 24 px tall, centered, from y=16
    wire [4:0] title_length = collect_mode ? 5'd20 : 5'd14;
    wire [9:0] title_left   = 10'd320 - {title_length, 3'd0};      // 320 - length*8
    wire       in_title     = (y >= 16) && (y < 40) &&
                              (x >= title_left) && (x < title_left + {title_length, 4'd0});

    // Sound name: letters 32 px wide (4x), 48 px tall, centered, from y=110
    wire [4:0] name_length  = class_name_length(shown_class);
    wire [9:0] name_left    = 10'd320 - {name_length, 4'd0};       // 320 - length*16
    wire       in_name      = (y >= 110) && (y < 158) &&
                              (x >= name_left) && (x < name_left + {name_length, 5'd0});

    wire [9:0] title_dx = x - title_left,  title_dy = y - 10'd16;
    wire [9:0] name_dx  = x - name_left,   name_dy  = y - 10'd110;

    wire [159:0] title_text = collect_mode ? TITLE_COLLECT : TITLE_NORMAL;
    wire [127:0] name_text  = class_name(shown_class);

    // which letter (strings are stored left letter = highest byte)
    wire [7:0] title_char = title_text[(19 - title_dx[8:4]) * 8 +: 8];
    wire [7:0] name_char  = name_text [(15 - name_dx[9:5])  * 8 +: 8];

    wire [7:0] letter     = in_title ? title_char    : name_char;
    wire [3:0] font_row   = in_title ? title_dy[4:1] : name_dy[5:2];   // divide by 2 or 4
    wire [2:0] font_col   = in_title ? title_dx[3:1] : name_dx[4:2];

    reg  [9:0] font_address;
    reg  [2:0] font_col_1;
    reg        in_title_1, in_name_1, visible_1, hsync_1, vsync_1;
    reg  [9:0] x_1, y_1;

    always @(posedge clk) begin
        font_address <= (letter - 8'd32) * 12 + font_row;   // font starts at character 32
        font_col_1   <= font_col;
        in_title_1   <= in_title;
        in_name_1    <= in_name;
        visible_1    <= visible;
        hsync_1      <= hsync_n;
        vsync_1      <= vsync_n;
        x_1          <= x;
        y_1          <= y;
    end

    // ------------------------------------------------------------------------
    // STEP 2: read one row of the letter from the font memory
    // ------------------------------------------------------------------------
    reg [7:0] font_bits;
    reg [2:0] font_col_2;
    reg       in_title_2, in_name_2, visible_2, hsync_2, vsync_2;
    reg [9:0] x_2, y_2;

    always @(posedge clk) begin
        font_bits  <= font[font_address];
        font_col_2 <= font_col_1;
        in_title_2 <= in_title_1;
        in_name_2  <= in_name_1;
        visible_2  <= visible_1;
        hsync_2    <= hsync_1;
        vsync_2    <= vsync_1;
        x_2        <= x_1;
        y_2        <= y_1;
    end

    // ------------------------------------------------------------------------
    // STEP 3: decide the final color of this pixel
    // ------------------------------------------------------------------------
    wire letter_pixel_on = font_bits[3'd7 - font_col_2];

    // Frequency bars: 16 bars, 26 px wide, one every 32 px, from x=64 to x=576.
    // The bottom of the bars is at y=460. Bar height = 3/4 of the band value.
    wire [9:0] bars_x      = x_2 - 10'd64;
    wire [3:0] bar_number  = bars_x[8:5];         // divide by 32
    wire [4:0] x_in_bar    = bars_x[4:0];         // position inside the 32 px slot
    wire [7:0] bar_value   = band_values[bar_number*8 +: 8];
    wire [9:0] bar_height  = {2'b0, bar_value} - {4'b0, bar_value[7:2]};   // value - value/4
    wire in_bar = (x_2 >= 64) && (x_2 < 576) && (x_in_bar < 26) &&
                  (y_2 < 460) && (y_2 >= 460 - bar_height);

    // Confidence bar: gray background from x=160 to 480, filled 20 px per vote
    wire in_conf_background = (y_2 >= 190) && (y_2 < 210) && (x_2 >= 160) && (x_2 < 480);
    wire in_conf_filled     = in_conf_background && (x_2 < 160 + confidence * 20);

    wire [11:0] sound_color = class_color(shown_class);

    // Blinking border: count frames, blink on/off every 8 frames (~0.13 s)
    reg [5:0] frame_count = 6'd0;
    always @(posedge clk)
        if (pixel_tick && x == 0 && y == 0) frame_count <= frame_count + 1;
    wire in_border = alert && frame_count[3] &&
                     (x_2 < 16 || x_2 >= 624 || y_2 < 16 || y_2 >= 464);

    always @(posedge clk) begin
        vga_hsync <= hsync_2;
        vga_vsync <= vsync_2;
        // The first matching rule wins (top of the list = drawn on top)
        if (!visible_2)
            {vga_red, vga_green, vga_blue} <= 12'h000;                 // black outside the picture
        else if (in_border)
            {vga_red, vga_green, vga_blue} <= sound_color;             // blinking alert border
        else if (in_title_2 && letter_pixel_on)
            {vga_red, vga_green, vga_blue} <= collect_mode ? 12'hFE2 : 12'hDDF;
        else if (in_name_2 && letter_pixel_on)
            {vga_red, vga_green, vga_blue} <= sound_color;             // sound name
        else if (in_conf_filled)
            {vga_red, vga_green, vga_blue} <= sound_color;
        else if (in_conf_background)
            {vga_red, vga_green, vga_blue} <= 12'h333;
        else if (in_bar)
            {vga_red, vga_green, vga_blue} <= {4'h2, 4'h8 + y_2[9:6], 4'hF};  // blue-cyan bars
        else if (y_2 == 461 && x_2 >= 64 && x_2 < 576)
            {vga_red, vga_green, vga_blue} <= 12'h666;                 // line under the bars
        else
            {vga_red, vga_green, vga_blue} <= 12'h013;                 // dark blue background
    end

endmodule
