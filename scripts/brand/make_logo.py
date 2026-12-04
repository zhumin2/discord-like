# -*- coding: utf-8 -*-
"""生成 Chord 品牌图标（蓝底白图案）。

图形沿用最初的「宽椭圆 + 两个竖长圆环」构图，配色改成品牌蓝底 + 纯白图案：
  - 圆角矩形底板 #5865F2（四角透明，maskable 用满版）
  - 椭圆与双环：白色
重新上色的做法是把原 logo 里的青色（#7CE0FF）按覆盖度换成白色，保留抗锯齿边缘，
几何一点不动。导出：Web 图标/favicon、Android mipmap、Windows ICO、应用内 logo.png。

用法：
    python -X utf8 scripts/brand/make_logo.py            # 先重上色再导出
    python -X utf8 scripts/brand/make_logo.py --no-recolor   # 只重新导出
需要: Pillow
"""
import argparse
import os

from PIL import Image

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
CLIENT = os.path.join(ROOT, "client")
MASTER = os.path.join(CLIENT, "assets", "logo.png")

BLUE = (88, 101, 242)   # #5865F2 品牌蓝
CYAN = (124, 224, 255)  # #7CE0FF 旧的双环颜色
WHITE = (255, 255, 255)


def recolor(im: Image.Image) -> Image.Image:
    """把青色图案换成白色：按每个像素「含多少青色」做线性混合。"""
    im = im.convert("RGBA")
    px = im.load()
    w, h = im.size
    d = [CYAN[i] - BLUE[i] for i in range(3)]
    denom = sum(v * v for v in d)
    for y in range(h):
        for x in range(w):
            r, g, b, a = px[x, y]
            if a == 0:
                continue
            p = (r, g, b)
            t = sum((p[i] - BLUE[i]) * d[i] for i in range(3)) / denom
            if t <= 0.004:
                continue
            t = min(1.0, t)
            px[x, y] = (
                round(BLUE[0] + t * (WHITE[0] - BLUE[0])),
                round(BLUE[1] + t * (WHITE[1] - BLUE[1])),
                round(BLUE[2] + t * (WHITE[2] - BLUE[2])),
                a,
            )
    return im


def save_png(im: Image.Image, path: str, size: int) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    im.resize((size, size), Image.LANCZOS).save(path)
    print(f"  {os.path.relpath(path, ROOT)}  {size}×{size}")


def maskable(master: Image.Image, size: int) -> Image.Image:
    """maskable 图标：满版蓝底，图形缩到安全区（80%），避免被系统遮罩切掉。"""
    full = Image.new("RGBA", (size, size), BLUE + (255,))
    inner = int(size * 0.78)
    # master 本身带圆角透明，取中间的不透明矩形区缩放后贴上去
    art = master.crop((22, 22, master.width - 22, master.height - 22)).resize(
        (inner, inner), Image.LANCZOS)
    full.alpha_composite(art, ((size - inner) // 2, (size - inner) // 2))
    return full


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--no-recolor", action="store_true", help="跳过重上色，只用现有 logo.png 导出")
    args = ap.parse_args()

    master = Image.open(MASTER).convert("RGBA")
    if not args.no_recolor:
        master = recolor(master)
        master.save(MASTER)
        print(f"重上色 → {os.path.relpath(MASTER, ROOT)}（双环改为白色）")

    save_png(master, os.path.join(CLIENT, "web", "icons", "Icon-192.png"), 192)
    save_png(master, os.path.join(CLIENT, "web", "icons", "Icon-512.png"), 512)
    save_png(maskable(master, 192), os.path.join(CLIENT, "web", "icons", "Icon-maskable-192.png"), 192)
    save_png(maskable(master, 512), os.path.join(CLIENT, "web", "icons", "Icon-maskable-512.png"), 512)
    save_png(master, os.path.join(CLIENT, "web", "favicon.png"), 64)

    for dpi, size in (("mdpi", 48), ("hdpi", 72), ("xhdpi", 96), ("xxhdpi", 144), ("xxxhdpi", 192)):
        save_png(master, os.path.join(CLIENT, "android", "app", "src", "main", "res",
                                      f"mipmap-{dpi}", "ic_launcher.png"), size)

    ico = os.path.join(CLIENT, "windows", "runner", "resources", "app_icon.ico")
    master.save(ico, sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)])
    print(f"  {os.path.relpath(ico, ROOT)}  多尺寸 ICO")


if __name__ == "__main__":
    main()
