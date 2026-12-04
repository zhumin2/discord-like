import 'package:chord_client/books/reader_style.dart';
import 'package:chord_client/books/reader_text_core.dart';
import 'package:chord_client/books/reader_text_view_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 桌面/移动端分页器：只测「分页算法」本身（不改动 UI），
/// 页面渲染（PageView/翻页手势）由 scripts/guitest/books_e2e.mjs 在 Web 端覆盖，
/// 桌面端的排版参数与 Web 完全共用 reader_style.dart 的常量。
void main() {
  ReaderPaginator build(List<String> paras,
          {double width = 600, double height = 500, double fontSize = 16}) =>
      ReaderPaginator(
        items: [for (final p in paras) ReaderItem.text(p)],
        style: TextStyle(
          fontSize: fontSize,
          height: ReaderTypography.lineHeight,
          leadingDistribution: TextLeadingDistribution.even,
        ),
        columnWidth: width,
        columnHeight: height,
        textDirection: TextDirection.ltr,
      );

  List<String> paragraphs(int n, {int chars = 60}) => [
        for (var i = 0; i < n; i++)
          '第$i段${'文字内容占位' * (chars ~/ 6)}',
      ];

  test('每栏的行数不超过栏高，也不会留下孤行', () {
    final p = build(paragraphs(30))..advance(const Duration(seconds: 5));
    expect(p.done, isTrue);
    final capacity = (500 / (16 * ReaderTypography.lineHeight)).floor();
    for (final col in p.columns) {
      final lines = col.fold<int>(0, (a, b) => a + b.lines);
      expect(lines, lessThanOrEqualTo(capacity));
      // 长段落被截断时，留在上一栏的不能只剩一行（中文短段落按 Readest 的
      // widows/orphans:1 允许单行）
      for (final b in col) {
        final total = p.layouts[b.para].lineCount;
        if (b.startLine + b.lines < total && total >= 4) {
          expect(b.startLine + b.lines, greaterThanOrEqualTo(2));
        }
      }
    }
  });

  test('所有段落按顺序、不重不漏地铺满各栏', () {
    final p = build(paragraphs(12, chars: 30))..advance(const Duration(seconds: 5));
    final seen = <String>[];
    for (final col in p.columns) {
      for (final b in col) {
        seen.add('${b.para}:${b.startLine}');
      }
    }
    var para = 0;
    var line = 0;
    for (final key in seen) {
      final parts = key.split(':');
      expect(int.parse(parts[0]), para);
      expect(int.parse(parts[1]), line);
      line += p.columns
          .expand((c) => c)
          .firstWhere((b) => b.para == para && b.startLine == line)
          .lines;
      if (line >= p.layouts[para].lineCount) {
        para++;
        line = 0;
      }
    }
    expect(para, 12);
  });

  test('位置锚点：栏首位置可还原到同一栏', () {
    final p = build(paragraphs(40))..advance(const Duration(seconds: 5));
    for (var c = 0; c < p.columns.length; c += 3) {
      final a = p.columnAnchor(c);
      if (a == null) continue;
      expect(p.columnOf(a), c);
    }
  });

  test('滚动模式的像素位置与段落锚点互相对应', () {
    final p = build(paragraphs(20), height: 1e9)..advance(const Duration(seconds: 5));
    final a = p.columnAnchor(0);
    expect(a, isNotNull);
    expect(p.offsetOf(const ReaderAnchor(3, 0)), greaterThan(0));
    final back = p.anchorAtOffset(p.offsetOf(const ReaderAnchor(3, 0)));
    expect(back.para, 3);
  });

  test('字号变化后按锚点重排仍落在同一位置', () {
    final paras = paragraphs(25);
    final small = build(paras, fontSize: 16)..advance(const Duration(seconds: 5));
    final anchor = small.columnAnchor(2)!;
    final big = build(paras, fontSize: 22)..advance(const Duration(seconds: 5));
    final col = big.columnOf(anchor)!;
    final at = big.columnAnchor(col)!;
    // 新的栏首不会越过原来的位置，且不晚于它
    expect(at.compareTo(anchor), lessThanOrEqualTo(0));
    expect(col, greaterThanOrEqualTo(1));
  });

  test('分栏：窄屏一栏、宽屏两栏、极宽也只有两栏', () {
    expect(ReaderColumns.of(600).count, 1);
    // 两栏需要 2×720 + 5% 栏距，约 1516px 起
    expect(ReaderColumns.of(1520).count, 2);
    expect(ReaderColumns.of(3000).count, 2);
    expect(ReaderColumns.of(600).width, 600);
    expect(ReaderColumns.of(1520).width, lessThanOrEqualTo(ReaderTypography.maxColumnWidth));
  });

  test('分栏模式：单页强制一栏、双页强制两栏、自动按宽度', () {
    // 窄屏选双页：宽度不足时退回单栏（否则一栏不到 240px 没法读）
    expect(ReaderColumns.of(400, mode: ReaderColumnMode.double).count, 1);
    expect(ReaderColumns.of(1100, mode: ReaderColumnMode.double).count, 2);
    expect(ReaderColumns.of(1100, mode: ReaderColumnMode.single).count, 1);
    expect(ReaderColumns.of(1100, mode: ReaderColumnMode.auto).count, 1);
    expect(ReaderColumns.of(1600, mode: ReaderColumnMode.auto).count, 2);
    // 双页时每一栏都不超过单栏上限
    for (final w in [1100.0, 1600.0, 2600.0]) {
      expect(ReaderColumns.of(w, mode: ReaderColumnMode.double).width,
          lessThanOrEqualTo(ReaderTypography.maxColumnWidth));
    }
  });

  test('阅读偏好默认值与持久化字段', () async {
    final d = ReaderPrefs.defaults;
    expect(d.layout, ReaderLayout.paged);
    expect(d.brightness, ReaderBrightness.auto);
    expect(d.theme.id, 'default');
    expect(readerThemes.map((t) => t.id), contains('sepia'));
    // 纸黄主题的正文色/底色取自 Readest
    final (bg, fg) = readerThemes.firstWhere((t) => t.id == 'sepia').colors(false);
    expect(bg, const Color(0xFFF1E8D0));
    expect(fg, const Color(0xFF5B4636));
  });

  test('正文按换行分段，空行丢弃', () {
    expect(readerParagraphs('a\n\n  b  \nc\n'), ['a', 'b', 'c']);
    expect(readerParagraphs(''), isEmpty);
  });
}
