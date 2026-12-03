# -*- coding: utf-8 -*-
"""为「书库元数据」生成一个极小的字体子集（client/assets/fonts/BookMeta-*.ttf）。

为什么需要它：Web 端内置的 NotoSansSC 是 GB2312 子集，书名/作者/章节名里出现
繁体字时，CanvasKit 会去 fonts.gstatic.com 拉约 4MB 的兜底字体（国内不可达，
表现为卡顿或方框）。书库列表与目录用这个子集做 fontFamilyFallback 即可避免。

只用元数据（书名、作者、章节标题）里的字，不含正文，所以体积只有约 100KB。
书库新增书籍/改名后重新跑一遍即可（缺字时只是回到原来的兜底行为，不会崩）。

用法:
    python -X utf8 scripts/books/subset_meta_font.py --books /path/to/books
需要: pip install fonttools
"""
import argparse
import html
import os
import posixpath
import re
import sys
import zipfile
import xml.etree.ElementTree as ET

from fontTools import subset

HEADING_RE = re.compile(r"(?is)<h[1-6][^>]*>(.*?)</h[1-6]>")
TITLE_RE = re.compile(r"(?is)<title[^>]*>(.*?)</title>")
TAG_RE = re.compile(r"(?is)<[^>]+>")
SPACE_RE = re.compile(r"[ \t\xa0]+")
EXTRA = (
    " 0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    "·-—…《》（）()[]【】「」『』,.:;!?、，。：；！？"
)


def tag_name(e):
    return e.tag.split("}")[-1]


def text_of(fragment):
    s = TAG_RE.sub("", fragment)
    s = html.unescape(s)
    return SPACE_RE.sub(" ", s).strip()


def epub_meta(path):
    """返回 (title, author, set(章节标题字符))。"""
    chars = set()
    title = author = ""
    try:
        with zipfile.ZipFile(path) as z:
            names = set(z.namelist())
            opf = next((n for n in names if n.lower().endswith(".opf")), None)
            if opf is None:
                return title, author, chars
            root = ET.fromstring(z.read(opf))
            for e in root.iter():
                if tag_name(e) == "title" and e.text and not title:
                    title = e.text.strip()
                elif tag_name(e) == "creator" and e.text and not author:
                    author = e.text.strip()

            items = {
                e.attrib.get("id"): e.attrib.get("href")
                for e in root.iter()
                if tag_name(e) == "item"
            }
            base = posixpath.dirname(opf)
            for e in root.iter():
                if tag_name(e) != "itemref":
                    continue
                href = items.get(e.attrib.get("idref"))
                if not href or "html" not in href.lower():
                    continue
                name = posixpath.normpath(
                    posixpath.join(base, href) if base else posixpath.normpath(href)
                )
                if name not in names:
                    continue
                raw = z.read(name).decode("utf-8", "replace")
                m = HEADING_RE.search(raw) or TITLE_RE.search(raw)
                if m:
                    chars |= set(text_of(m.group(1)))
    except Exception as ex:  # 单本书坏了不影响其它书
        print(f"  ! 跳过 {os.path.basename(path)}: {ex}", file=sys.stderr)
    return title, author, chars


def main():
    root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
    ap = argparse.ArgumentParser()
    ap.add_argument("--books", required=True, help="EPUB 书库目录")
    ap.add_argument("--out", default=os.path.join(root, "client", "assets", "fonts"))
    ap.add_argument(
        "--full",
        default=os.path.join(root, "client", "assets", "fonts", "full"),
        help="全量字体目录（NotoSansSC-Regular/Bold.ttf）",
    )
    args = ap.parse_args()

    chars = set(EXTRA)
    count = 0
    for fn in sorted(os.listdir(args.books)):
        if not fn.lower().endswith(".epub"):
            continue
        path = os.path.join(args.books, fn)
        title, author, cs = epub_meta(path)
        chars |= set(title) | set(author) | cs
        chars |= set(os.path.splitext(fn)[0])
        count += 1
    chars = {c for c in chars if not c.isspace()} | set(EXTRA)
    print(f"扫描 {count} 本 EPUB，元数据共 {len(chars)} 个字符")

    unicodes = sorted({ord(c) for c in chars})
    for weight in ("Regular", "Bold"):
        src = os.path.join(args.full, f"NotoSansSC-{weight}.ttf")
        dst = os.path.join(args.out, f"BookMeta-{weight}.ttf")
        if not os.path.exists(src):
            sys.exit(f"缺少全量字体: {src}")
        opts = subset.Options()
        opts.set(
            layout_features=["*"],
            name_IDs=["*"],
            name_legacy=True,
            notdef_outline=True,
            recalc_bounds=True,
            drop_tables=["DSIG"],
        )
        font = subset.load_font(src, opts)
        sub = subset.Subsetter(opts)
        sub.populate(unicodes=unicodes)
        sub.subset(font)
        font.save(dst)
        print(f"  {os.path.basename(dst)}: {os.path.getsize(dst) / 1024:.1f} KB")


if __name__ == "__main__":
    main()
