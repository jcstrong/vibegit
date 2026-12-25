#!/usr/bin/env python3
"""生成 VibeGit 的 macOS 应用图标：Packaging/AppIcon.icns（及 1024px 母版 AppIcon.png）。

图标图形完全由本文件定义，想调整配色或比例时改完重新运行即可：

    python3 scripts/make_app_icon.py          # 依赖：Pillow、numpy（仅重新生成图标时需要）

设计：macOS 风格的超椭圆圆角底板 + 品牌靛蓝渐变（取自 XcodeTheme.brandAccent）+ 白色 Git 分支符号。
小尺寸（< 128px）自动换用加粗、无镂空的简化版本，保证在 Dock/Finder 列表里清晰可辨。
"""

import os
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_ICNS = os.path.join(ROOT, "Packaging", "AppIcon.icns")
OUT_PNG = os.path.join(ROOT, "Packaging", "AppIcon.png")

GRADIENT_TOP = (0x5B, 0x9B, 0xFF)   # 亮靛蓝（左上）
GRADIENT_BOTTOM = (0x24, 0x3F, 0xC8)  # 深靛蓝（右下）
SUPERELLIPSE_N = 5.0                # 超椭圆指数：介于圆角矩形与方圆之间，接近 macOS 图标网格
BODY_RATIO = 824 / 1024             # 图标主体占画布的比例，四周留给阴影

# 常规版符号几何（单位：底板边长的比例）
GLYPH = dict(stroke=0.072, node_r=0.106, hole_r=0.036, arc_r=0.10,
             left_x=0.36, right_x=0.64, top_y=0.28, bottom_y=0.72, mid_y=0.50)
# 小尺寸加粗版：更粗的线、实心节点、略放大
GLYPH_BOLD = dict(stroke=0.105, node_r=0.088, hole_r=0.0, arc_r=0.11,
                  left_x=0.345, right_x=0.655, top_y=0.27, bottom_y=0.73, mid_y=0.50)

WHITE = (255, 255, 255, 255)
CLEAR = (0, 0, 0, 0)


def render(size: int, bold: bool = False, supersample: int = 4) -> Image.Image:
    """渲染一张 size×size 的 RGBA 图标。"""
    W = size * supersample
    body = W * BODY_RATIO
    origin = (W - body) / 2

    # --- 底板：超椭圆掩膜 + 对角渐变（对整张画布求值，避免缩放时透明边缘发黑）---
    coord = (np.arange(W, dtype=np.float32) - W / 2) / (body / 2)
    su = np.abs(coord)[None, :]
    sv = np.abs(coord)[:, None]
    mask = (su ** SUPERELLIPSE_N + sv ** SUPERELLIPSE_N) <= 1.0
    t = np.clip(0.5 * (coord[None, :] + coord[:, None]) + 0.5, 0, 1)
    channels = [np.round(top + (bottom - top) * t).astype(np.uint8)
                for top, bottom in zip(GRADIENT_TOP, GRADIENT_BOTTOM)]

    # 顶部高光：越靠上边缘越亮
    highlight = (np.clip(-coord, 0, 1)[:, None] ** 1.6) * 0.16
    channels = [np.clip(c + (255 - c) * highlight).astype(np.uint8) for c in channels]

    alpha = mask.astype(np.float32)

    # --- 投影：掩膜模糊后下移（小尺寸不画，避免糊成一团）---
    if size >= 128:
        shadow_mask = Image.fromarray((mask * 255).astype(np.uint8), "L")
        shadow_mask = shadow_mask.filter(ImageFilter.GaussianBlur(radius=W * 0.018))
        shadow = Image.new("L", (W, W), 0)
        shadow.paste(shadow_mask, (0, int(W * 0.012)))
        s = np.asarray(shadow, dtype=np.float32) / 255 * 0.30
        keep = 1 - s * (1 - alpha)
        channels = [np.round(c * (alpha / np.maximum(keep, 1e-6))).clip(0, 255).astype(np.uint8)
                    for c in channels]
        alpha = keep

    canvas = np.dstack(channels + [np.round(alpha * 255).astype(np.uint8)])
    image = Image.fromarray(canvas, "RGBA")

    # --- 符号：Git 分支（左侧竖线连接上下两个节点，中线拐弯连到右上节点）---
    g = GLYPH_BOLD if bold else GLYPH
    layer = Image.new("RGBA", (W, W), CLEAR)
    draw = ImageDraw.Draw(layer)

    def pt(fx: float, fy: float) -> tuple:
        return (origin + fx * body, origin + fy * body)

    stroke = max(1, round(g["stroke"] * body))
    lx, rx = g["left_x"], g["right_x"]
    ty, by, my = g["top_y"], g["bottom_y"], g["mid_y"]
    r = g["arc_r"]

    # 左侧竖线
    draw.line([pt(lx, ty), pt(lx, by)], fill=WHITE, width=stroke)
    for fy in (ty, by):
        cx, cy = pt(lx, fy)
        draw.ellipse(_disc(cx, cy, stroke / 2), fill=WHITE)

    # 分支：从中线向右，圆角拐弯后向上到右上节点
    import math
    cx0, cy0 = pt(rx - r, my - r)
    arc = [(cx0 + r * body * math.cos(math.radians(a)), cy0 + r * body * math.sin(math.radians(a)))
           for a in np.linspace(90, 0, 24)]
    branch = [pt(lx, my)] + arc + [pt(rx, ty)]
    draw.line(branch, fill=WHITE, width=stroke, joint="curve")
    for x, y in (branch[0], branch[-1]):
        draw.ellipse(_disc(x, y, stroke / 2), fill=WHITE)

    # 节点：外圈白色圆，中心镂空（加粗版为实心）
    for fx, fy in ((lx, ty), (lx, by), (rx, ty)):
        cx, cy = pt(fx, fy)
        draw.ellipse(_disc(cx, cy, g["node_r"] * body), fill=WHITE)
        if g["hole_r"] > 0:
            draw.ellipse(_disc(cx, cy, g["hole_r"] * body), fill=CLEAR)

    image = Image.alpha_composite(image, layer)

    # 预乘 alpha 后缩小，避免透明边缘出现色边
    return image.convert("RGBa").resize((size, size), Image.LANCZOS).convert("RGBA")


def _disc(cx: float, cy: float, r: float) -> tuple:
    return (cx - r, cy - r, cx + r, cy + r)


def main() -> None:
    os.makedirs(os.path.dirname(OUT_ICNS), exist_ok=True)
    workdir = tempfile.mkdtemp(prefix="AppIcon-")
    iconset = os.path.join(workdir, "AppIcon.iconset")
    os.makedirs(iconset)
    try:
        for base in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                size = base * scale
                name = f"icon_{base}x{base}{'@2x' if scale == 2 else ''}.png"
                ss = 3 if size >= 512 else 4
                render(size, bold=size < 128, supersample=ss).save(os.path.join(iconset, name))
        # iconutil 经系统服务落盘，受限环境里该服务可能写不了外置卷：先生成到临时目录再拷回
        tmp_icns = os.path.join(workdir, "AppIcon.icns")
        subprocess.run(["/usr/bin/iconutil", "-c", "icns", iconset, "-o", tmp_icns], check=True)
        render(1024, supersample=3).save(OUT_PNG)
        shutil.copy2(tmp_icns, OUT_ICNS)
    finally:
        shutil.rmtree(workdir, ignore_errors=True)
    print(f"已生成 {OUT_ICNS}")
    print(f"已生成 {OUT_PNG}")


if __name__ == "__main__":
    main()
