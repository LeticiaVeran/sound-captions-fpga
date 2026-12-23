"""
make_font.py - Creates the font memory (letters 8x12 pixels) used on the screen.

You do NOT need to run this: hdl/mem/font.mem already comes with the project.
Run it only if you want a different font.

Usage:  python make_font.py [path_to_a_font.ttf]
Output: ../hdl/mem/font.mem
        64 characters (ASCII 32 to 95: space, digits, A-Z and some symbols),
        12 rows each, one byte per row, leftmost pixel = highest bit.
Needs:  pip install pillow
"""
import os
import sys

from PIL import Image, ImageDraw, ImageFont

WIDTH, HEIGHT = 8, 12
CANDIDATE_FONTS = [
    sys.argv[1] if len(sys.argv) > 1 else "",
    "/usr/share/fonts/truetype/dejavu/DejaVuSansMono-Bold.ttf",   # Linux
    "C:/Windows/Fonts/consolab.ttf",                               # Windows
    "/Library/Fonts/Courier New Bold.ttf",                         # macOS
]
font_path = next(f for f in CANDIDATE_FONTS if f and os.path.exists(f))
font = ImageFont.truetype(font_path, 11)

rows = []
for code in range(32, 96):
    # draw the character on a tiny 8x12 black-and-white image
    image = Image.new("1", (WIDTH, HEIGHT), 0)
    draw = ImageDraw.Draw(image)
    char = chr(code)
    box = draw.textbbox((0, 0), char, font=font)
    x = (WIDTH - (box[2] - box[0])) // 2 - box[0]      # center it
    draw.text((x, 0), char, font=font, fill=1)
    # turn each row of 8 pixels into one byte
    for y in range(HEIGHT):
        byte = 0
        for px in range(WIDTH):
            byte = (byte << 1) | (1 if image.getpixel((px, y)) else 0)
        rows.append(f"{byte:02X}")

output = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "hdl", "mem", "font.mem")
with open(output, "w") as f:
    f.write("\n".join(rows) + "\n")
print("Font written to", os.path.normpath(output), "from", font_path)

# preview two letters in the terminal
for code in (ord("A"), ord("S")):
    first = (code - 32) * HEIGHT
    for y in range(HEIGHT):
        value = int(rows[first + y], 16)
        print("".join("#" if value & (0x80 >> b) else "." for b in range(8)))
    print()
