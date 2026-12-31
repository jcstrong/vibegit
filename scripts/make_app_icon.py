#!/usr/bin/env python3
"""生成 GitWish 的 macOS 应用图标：Packaging/AppIcon.icns（及 1024px 母版 AppIcon.png）。

图标图形完全由本文件定义，想调整配色或比例时改完重新运行即可：

    python3 scripts/make_app_icon.py          # 依赖：Pillow、numpy（仅重新生成图标时需要）

设计：macOS 风格的超椭圆圆角底板 + 品牌靛蓝渐变（取自 XcodeTheme.brandAccent）+ 白色 Git 分支符号。
圆角之外完全透明、不带投影：无论深色还是浅色背景、哪个尺寸，图标周围都不会出现黑边或暗圈。
小尺寸（< 128px）自动换用加粗、无镂空的简化版本，保证在 Dock/Finder 列表里清晰可辨。
"""

import math
import os
import shutil
import subprocess
import tempfile

import numpy as np
from PIL import Image, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_ICNS = os.path.join(ROOT, "Packaging", "AppIcon.icns")
OUT_PNG = os.path.join(ROOT, "Packaging", "AppIcon.png")

GRADIENT_TOP = (0x5B, 0x9B, 0xFF)   # 亮靛蓝（左上）
GRADIENT_BOTTOM = (0x24, 0x3F, 0xC8)  # 深靛蓝（右下）
SUPERELLIPSE_N = 5.0                # 超椭圆指数：介于圆角矩形与方圆之间，接近 macOS 图标网格
BODY_RATIO = 824 / 1024             # 图标主体占画布的比例，四周留白保持透明

# 常规版符号几何（单位：底板边长的比例）
GLYPH = dict(stroke=0.072, node_r=0.106, hole_r=0.036, arc_r=0.10,
             left_x=0.36, right_x=0.64, top_y=0.28, bottom_y=0.72, mid_y=0.50)
# 小尺寸加粗版：更粗的线、实心节点、略放大
GLYPH_BOLD = dict(stroke=0.105, node_r=0.088, hole_r=0.0, arc_r=0.11,
                  left_x=0.345, right_x=0.655, top_y=0.27, bottom_y=0.73, mid_y=0.50)

WHITE = (255, 255, 255, 255)
CLEAR = (0, 0, 0, 0)


def _gradient(coord):
    """整张画布的对角渐变（含顶部高光），返回 RGB 三个通道的 uint8 数组。"""
    t = np.clip(0.5 * (coord[None, :] + coord[:, None]) + 0.5, 0, 1)
    highlight = (np.clip(-coord, 0, 1)[:, None] ** 1.6) * 0.16
    channels = []
    for top, bottom in zip(GRADIENT_TOP, GRADIENT_BOTTOM):
        c = top + (bottom - top) * t
        channels.append(np.clip(c + (255 - c) * highlight).round().astype(np.uint8))
    return channels


def _disc(cx: float, cy: float, r: float) -> tuple:
    return (cx - r, cy - r, cx + r, cy + r)


def render(size: int, bold: bool = False, supersample: int = 4) -> Image.Image:
    """渲染一张 size×size 的 RGBA 图标。"""
    W = size * supersample
    body = W * BODY_RATIO
    origin = (W - body) / 2

    # 归一化坐标：-1..1 对应底板边界
    coord = (np.arange(W, dtype=np.float32) - W / 2) / (body / 2)
    mask = (np.abs(coord)[None, :] ** SUPERELLIPSE_N + np.abs(coord)[:, None] ** SUPERELLIPSE_N) <= 1.0

    # 底板：渐变铺满整张画布，透明度由超椭圆掩膜决定
    alpha = np.round(mask * 255).astype(np.uint8)
    image = Image.fromarray(np.dstack(_gradient(coord) + [alpha]), "RGBA")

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
    ax, ay = pt(rx - r, my - r)
    arc = [(ax + r * body * math.cos(math.radians(a)), ay + r * body * math.sin(math.radians(a)))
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
    icon = image.convert("RGBa").resize((size, size), Image.LANCZOS).convert("RGBA")

    # 完全透明的像素填上渐变色而不是黑色：即便渲染方忽略预乘或透明通道，边缘也不会发黑
    small = (np.arange(size, dtype=np.float32) - size / 2) / (size * BODY_RATIO / 2)
    backdrop = np.dstack(_gradient(small))
    arr = np.asarray(icon).copy()
    transparent = arr[..., 3] == 0
    arr[transparent, :3] = backdrop[transparent]
    return Image.fromarray(arr, "RGBA")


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
