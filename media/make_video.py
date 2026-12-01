"""Render the real AgentMeter demo transcript into a short terminal-style MP4.

Frames are drawn with Pillow (monospace, dark terminal palette), then stitched with ffmpeg.
Every line comes from an actual run — nothing is invented.
"""
import io
import os
import shutil
import subprocess
import textwrap

from PIL import Image, ImageDraw, ImageFont

W, H = 1600, 900
BG = (13, 17, 23)
FG = (201, 209, 217)
DIM = (110, 118, 129)
GREEN = (126, 231, 135)
YELLOW = (240, 200, 105)
CYAN = (121, 192, 255)
RED = (255, 129, 141)

FONT = ImageFont.truetype(r"C:\Windows\Fonts\consola.ttf", 26)
FONT_SMALL = ImageFont.truetype(r"C:\Windows\Fonts\consola.ttf", 22)
FONT_TITLE = ImageFont.truetype(r"C:\Windows\Fonts\consola.ttf", 34)

OUT = r"D:\ai\projects\aevum\media\agentmeter-demo.mp4"
FRAMES = r"D:\ai\tmp\am_frames"

SCRIPT = [
    ("title", "AgentMeter — paying per API call with tUSD8 tabs"),
    ("title-sub", "Aevum Builder Challenge #1 · chain 44005"),
    ("cmd", "bash scripts/demo.sh"),
    ("out", "== 1/5 starting anvil (fork of Aevum testnet, chain 44005)"),
    ("out", "== 2/5 deploying mock tUSD8 + Meter"),
    ("out", "   token 0xDc64a140Aa3E981100a9becA4E685f962f0cF6C9"),
    ("out", "   meter 0x5FC8d32690cc91D4c39d9d3abcBD16989F875707"),
    ("out", "== 4/5 starting the metered API on :8402"),
    ("out", "== 5/5 running the agents"),
    ("gap", ""),
    ("dim", "# agent 1: an ordinary agent, holds tUSD8 and gas"),
    ("out", "1) unpaid call -> 402 payment_required"),
    ("out", "2) token balance 100 · opening tab with cap 0.125"),
    ("out", "   tab 0x8f5f6a8c… opened in 0x321d0c01…"),
    ("good", "3) call 1 -> 200 medium · charged tx 0x0b71ec53… · remaining 0.1"),
    ("good", "3) call 2 -> 200 low    · charged tx 0x8741b19b… · remaining 0.075"),
    ("good", "3) call 3 -> 200 low    · charged tx 0x20288095… · remaining 0.05"),
    ("good", "3) call 4 -> 200 medium · charged tx 0x839f8e8a… · remaining 0.025"),
    ("good", "3) call 5 -> 200 medium · charged tx 0x52f71aea… · remaining 0"),
    ("warn", "3) call 6 -> 402 tab_empty  (the cap stops the spend, not the server)"),
    ("out", "4) tab closed 0xf20d5ea8… · served 5 calls · spent 0.125 tUSD8"),
    ("gap", ""),
    ("dim", "# agent 2: a brand-new agent with tUSD8 but ZERO gas"),
    ("out", "agent   0x26b831De… (gas: 0 wei)"),
    ("out", "2) agent signed authorization offline (no gas spent): 0x3fe5b1af…"),
    ("out", "   relayer 0x3C44CdDd… opened tab 0xee3fe659… (relayer paid the gas)"),
    ("good", "3) call 1 -> 200 low    · remaining 0.05"),
    ("good", "3) call 2 -> 200 medium · remaining 0.025"),
    ("good", "3) call 3 -> 200 medium · remaining 0"),
    ("out", "   agent still has 0 wei of gas after 3 paid calls"),
    ("good", "4) tab closed by the agent · spent 0.075 tUSD8"),
    ("gap", ""),
    ("dim", "# verification"),
    ("good", "forge test --match-contract MeterTest          16 passed"),
    ("good", "forge test --match-contract MeterForkTest      2 passed  (real tUSD8)"),
    ("title-sub", "github.com/Jonesc2321601/aevum-agentmeter"),
]

VISIBLE = 22  # lines per screen


def draw_frame(lines, path, highlight_last=False):
    img = Image.new("RGB", (W, H), BG)
    d = ImageDraw.Draw(img)
    d.rectangle([0, 0, W, 46], fill=(22, 27, 34))
    d.text((24, 10), "agentmeter — terminal", font=FONT_SMALL, fill=DIM)
    y = 70
    for kind, text, *rest in lines[-VISIBLE:]:
        color = {
            "title": CYAN, "title-sub": DIM, "cmd": YELLOW, "out": FG,
            "good": GREEN, "warn": YELLOW, "dim": DIM, "gap": FG,
        }.get(kind, FG)
        font = FONT_TITLE if kind == "title" else FONT
        for chunk in (textwrap.wrap(text, 92) or [""]):
            d.text((28, y), chunk, font=font, fill=color)
            y += 42 if kind == "title" else 34
    img.save(path, "PNG")


def main():
    if os.path.isdir(FRAMES):
        shutil.rmtree(FRAMES)
    os.makedirs(FRAMES, exist_ok=True)
    os.makedirs(os.path.dirname(OUT), exist_ok=True)

    shown, idx = [], 0
    for kind, text in SCRIPT:
        shown.append((kind, text))
        draw_frame(shown, os.path.join(FRAMES, f"{idx:04d}.png"))
        idx += 1

    # hold the final frame a few times so it is readable
    for extra in range(12):
        draw_frame(shown, os.path.join(FRAMES, f"{idx:04d}.png"))
        idx += 1

    subprocess.run([
        r"D:\ai\tools\ffmpeg\bin\ffmpeg.exe", "-y", "-framerate", "2",
        "-i", os.path.join(FRAMES, "%04d.png"),
        "-vf", "scale=1600:900:flags=lanczos,format=yuv420p",
        "-c:v", "libx264", "-preset", "medium", "-crf", "22", "-pix_fmt", "yuv420p",
        OUT,
    ], check=True, capture_output=True)
    print("wrote", OUT, os.path.getsize(OUT), "bytes")


if __name__ == "__main__":
    main()