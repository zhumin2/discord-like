# -*- coding: utf-8 -*-
"""生成阅读页正文字体子集：霞鹜文楷（屏幕阅读版 GB）+ Bitter（西文）。

排版模仿 moke（墨客）的阅读器：中文用霞鹜文楷屏幕版、西文用 Bitter。原字体
26MB / 4.8 万字形，直接打包太大，这里只保留「书库实际用到的字 + 常用简繁体字」，
并产出两种形态：

  client/assets/fonts/ChordKai.ttf / Bitter.ttf
      桌面/移动端用（Windows/Android 没有 CSS 分片，只能整包），运行时经
      FontLoader 加载——注意不能写进 pubspec 的 fonts:，否则 Flutter Web 会在
      启动时把所有声明字体全部下载。
  client/web/fonts/reader/*.woff2 + reader.css
      Web 端 DOM 正文层用。按书库用字频率排序后切片，配合 @font-face 的
      unicode-range，浏览器只下载当前章节用到的分片（服务器跨境带宽很小）。
      高频字在前，头几片就能覆盖绝大多数正文。

许可：两个字体都是 SIL OFL 1.1。霞鹜文楷声明了保留字体名（"LXGW""霞鹜"等），
子集属于 Modified Version，不能沿用原名，所以改名成 ChordKai；版权与许可声明
原样保留在字体的 name 表和 LICENSES-reader.txt 里。

用法:
    python -X utf8 scripts/fonts/subset_reader_font.py --kai LXGWWenKaiGBScreen.ttf \
        --bitter "Bitter[wght].ttf" --books /path/to/books
需要: pip install fonttools brotli

字体来源（均为官方发布，sha256 取自 GitHub Release 的 digest）:
    https://github.com/lxgw/LxgwWenKai-Screen/releases/download/v1.530/LXGWWenKaiGBScreen.ttf
        0df4009ac9dce6eb3b8cb4c4e90de67bb9745e8992a255c03a58dd5fe3f1e503
    https://github.com/google/fonts/raw/main/ofl/bitter/Bitter%5Bwght%5D.ttf
"""
import argparse
import collections
import glob
import hashlib
import html
import io
import os
import re
import sys
import zipfile

from fontTools import subset
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
FAMILY = "ChordKai"

# 每个分片的字数。书库用字按频率切小片（首屏更快出字，且多个连接并行下载），
# 书库以外的常用字按码位切大片（只有新书用到才会下载）。
LIB_SLICE = 150
BASE_SLICE = 256

TAG_RE = re.compile(r"(?is)<[^>]+>")


def kai_base_chars():
    """常用简体（GB2312）+ 常用繁体（Big5 一级字）+ 常用符号。"""
    chars = set()
    for cp in list(range(0x20, 0x7F)) + list(range(0xA0, 0x4E00)) + list(range(0x4E00, 0xA000)) + list(range(0xF900, 0xFB00)) + list(range(0xFF00, 0xFFF0)):
        ch = chr(cp)
        try:
            b = ch.encode("gb2312")
            chars.add(ch)
            # Big5 一级字（常用繁体）：首字节 0xA4–0xC6
            if 0x4E00 <= cp <= 0x9FFF and 0xA4 <= ch.encode("big5")[0] <= 0xC6:
                chars.add(ch)
        except UnicodeEncodeError:
            pass
    chars.update(chr(c) for c in range(0x3040, 0x3100))  # 平假名/片假名
    chars.update(chr(c) for c in range(0x2000, 0x2070))  # 弯引号、破折号、省略号等
    chars.update("€￥←↑→↓")
    return chars


def library_chars(books_dir):
    """书库全部正文用字，返回 (频率表, 字符集)。"""
    freq = collections.Counter()
    files = sorted(glob.glob(os.path.join(books_dir, "*.epub")))
    for fp in files:
        try:
            with zipfile.ZipFile(fp) as z:
                for n in z.namelist():
                    if re.search(r"\.(x?html?|htm|txt)$", n, re.I):
                        text = TAG_RE.sub("", z.read(n).decode("utf-8", "replace"))
                        freq.update(html.unescape(text))
                freq.update(os.path.splitext(os.path.basename(fp))[0])
        except Exception as ex:  # 单本书坏了不影响其它书
            print(f"  ! 跳过 {os.path.basename(fp)}: {ex}", file=sys.stderr)
    return freq, {c for c in freq if not c.isspace()}, len(files)


def rename(font, family, subfamily="Regular", ps=None):
    """改写字体名（OFL 保留字体名不能沿用），版权/许可条目原样保留。"""
    name = font["name"]
    fullname = family if subfamily == "Regular" else f"{family} {subfamily}"
    ps = ps or (family if subfamily == "Regular" else f"{family}-{subfamily}")
    # 所有平台/语言的名称记录都删掉再重建（原名还有中文形式「霞鹜文楷…」），
    # 只保留 0/13/14 这些版权与许可声明
    for rec in list(name.names):
        if rec.nameID in {1, 2, 3, 4, 6, 16, 17, 18, 20, 21, 22, 25}:
            name.names.remove(rec)
    for nid, val in ((1, family), (2, subfamily), (3, f"{fullname};chord"), (4, fullname), (6, ps)):
        name.setName(val, nid, 3, 1, 0x409)
        name.setName(val, nid, 1, 0, 0)
    name.setName(subfamily, 17, 3, 1, 0x409)
    name.setName(family, 16, 3, 1, 0x409)
    # 固定时间戳，同样的输入产出同样的字节（哈希文件名才稳定）
    font["head"].created = font["head"].modified = 3406620159  # 2007-11-15，与 fontTools 一致


def to_bytes(font, flavor=None):
    buf = io.BytesIO()
    if flavor:
        font.flavor = flavor
    font.save(buf)
    return buf.getvalue()


def digest(data):
    return hashlib.sha256(data).hexdigest()[:8]


def unicode_ranges(cps):
    """码位列表 → CSS unicode-range。"""
    out, start, prev = [], None, None
    for cp in cps + [None]:
        if start is None:
            start = prev = cp
        elif cp is not None and cp == prev + 1:
            prev = cp
        else:
            out.append(f"U+{start:X}" if start == prev else f"U+{start:X}-{prev:X}")
            start = prev = cp
    return ", ".join(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--kai", required=True, help="LXGWWenKaiGBScreen.ttf")
    ap.add_argument("--bitter", required=True, help="Bitter[wght].ttf（可变字体）")
    ap.add_argument("--books", required=True, help="EPUB 书库目录")
    args = ap.parse_args()

    freq, lib_chars, count = library_chars(args.books)
    print(f"扫描 {count} 本 EPUB，正文共 {len(lib_chars)} 个不同的字符")
    base_chars = kai_base_chars()

    # ---- 霞鹜文楷 ----
    kai = TTFont(args.kai)
    cmap = kai.getBestCmap()
    lib_sorted = sorted((c for c in lib_chars if ord(c) in cmap), key=lambda c: (-freq[c], ord(c)))
    base_sorted = sorted(c for c in base_chars if ord(c) in cmap and c not in lib_chars)
    all_cps = sorted({ord(c) for c in lib_sorted} | {ord(c) for c in base_sorted})
    print(f"字体覆盖：书库 {len(lib_sorted)} 字 + 常用 {len(base_sorted)} 字 = {len(all_cps)} 字形")

    opts = subset.Options()
    opts.set(
        layout_features=[],
        name_IDs=["*"],
        name_legacy=True,
        notdef_outline=True,
        drop_tables=["DSIG", "GSUB", "GPOS", "GDEF", "vhea", "vmtx", "VDMX", "hdmx"],
        recalc_bounds=True,
        recalc_timestamp=False,
    )
    font = subset.load_font(args.kai, opts)
    sub = subset.Subsetter(opts)
    sub.populate(unicodes=all_cps)
    sub.subset(font)
    rename(font, FAMILY)
    font_dir = os.path.join(ROOT, "client", "assets", "fonts")
    kai_ttf = to_bytes(font)
    with open(os.path.join(font_dir, f"{FAMILY}.ttf"), "wb") as f:
        f.write(kai_ttf)
    print(f"  {FAMILY}.ttf: {len(kai_ttf) / 1048576:.2f} MB（{len(all_cps)} 字形）")

    # ---- 霞鹜文楷 Web 分片 ----
    web_dir = os.path.join(ROOT, "client", "web", "fonts", "reader")
    os.makedirs(web_dir, exist_ok=True)
    for old in glob.glob(os.path.join(web_dir, "kai-*.woff2")):
        os.remove(old)
    full = TTFont(io.BytesIO(kai_ttf))
    slices = []
    groups = []
    for i in range(0, len(lib_sorted), LIB_SLICE):
        groups.append(lib_sorted[i:i + LIB_SLICE])
    for i in range(0, len(base_sorted), BASE_SLICE):
        groups.append(base_sorted[i:i + BASE_SLICE])
    css = [
        "/* 由 scripts/fonts/subset_reader_font.py 生成，勿手改。",
        "   霞鹜文楷屏幕版（OFL 1.1，子集已改名 ChordKai）+ Bitter（OFL 1.1）。",
        f"   共 {len(groups)} 片，按书库用字频率排序；浏览器只下载用到的分片。 */",
    ]
    total = 0
    for idx, group in enumerate(groups):
        sopts = opts
        sfont = subset.load_font(io.BytesIO(kai_ttf), sopts)
        ssub = subset.Subsetter(sopts)
        ssub.populate(unicodes=sorted({ord(c) for c in group}))
        ssub.subset(sfont)
        data = to_bytes(sfont, "woff2")
        fname = f"kai-{idx:03d}.{digest(data)}.woff2"
        with open(os.path.join(web_dir, fname), "wb") as f:
            f.write(data)
        total += len(data)
        cps = sorted({ord(c) for c in group})
        css.append(
            "@font-face {\n"
            f"  font-family: '{FAMILY}';\n"
            "  font-style: normal;\n"
            "  font-weight: 400;\n"
            "  font-display: swap;\n"
            f"  src: url('{fname}') format('woff2');\n"
            f"  unicode-range: {unicode_ranges(cps)};\n"
            "}"
        )
    print(f"  Web 分片 {len(groups)} 个，共 {total / 1048576:.2f} MB（woff2）")

    # ---- Bitter：固定到 wght=400，只留拉丁与常用标点 ----
    bcmap = TTFont(args.bitter).getBestCmap()
    latin = [cp for cp in range(0x20, 0x180) if cp in bcmap]
    latin += [cp for cp in range(0x2000, 0x2070) if cp in bcmap]
    latin += [cp for cp in (0x20AC, 0x2122, 0x2190, 0x2191, 0x2192, 0x2193) if cp in bcmap]
    bopts = subset.Options()
    bopts.set(
        layout_features=["kern", "liga", "ccmp", "locl"],
        name_IDs=["*"],
        name_legacy=True,
        notdef_outline=True,
        drop_tables=["DSIG"],
        recalc_timestamp=False,
    )
    bfont = subset.load_font(args.bitter, bopts)
    bsub = subset.Subsetter(bopts)
    bsub.populate(unicodes=latin)
    bsub.subset(bfont)
    instantiateVariableFont(bfont, {"wght": 400}, inplace=True)
    # 可变字体默认实例是 Thin，实例化后 name 表仍写着 Bitter Thin，改成 Regular
    # （Bitter 的保留字体名只有 "Bitter Pro"，子集可以沿用 Bitter 这个名字）
    rename(bfont, "Bitter", ps="Bitter-Regular")
    bitter_ttf = to_bytes(bfont)
    with open(os.path.join(font_dir, "Bitter.ttf"), "wb") as f:
        f.write(bitter_ttf)
    bweb = to_bytes(TTFont(io.BytesIO(bitter_ttf)), "woff2")
    bname = f"bitter.{digest(bweb)}.woff2"
    with open(os.path.join(web_dir, bname), "wb") as f:
        f.write(bweb)
    for old in glob.glob(os.path.join(web_dir, "bitter.*.woff2")):
        if os.path.basename(old) != bname:
            os.remove(old)
    css.append(
        "@font-face {\n"
        "  font-family: 'Bitter';\n"
        "  font-style: normal;\n"
        "  font-weight: 400;\n"
        "  font-display: swap;\n"
        f"  src: url('{bname}') format('woff2');\n"
        "}"
    )
    with open(os.path.join(web_dir, "reader.css"), "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(css) + "\n")
    print(f"  Bitter.ttf: {len(bitter_ttf) / 1024:.0f} KB；Web {len(bweb) / 1024:.0f} KB")
    print("完成")


if __name__ == "__main__":
    main()
