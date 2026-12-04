import 'package:chord_client/books/reader_style.dart';
import 'package:chord_client/books/reader_text_core.dart';
import 'package:chord_client/books/reader_text_view_io.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 先让运行时字体加载（含系统字体变更回调）跑完，避免测试结束时还有未完成的帧回调。
Future<void> loadFonts() async {
  TestWidgetsFlutterBinding.ensureInitialized();
  await ReaderFonts.load();
  await Future<void>.delayed(const Duration(milliseconds: 50));
}

/// 桌面/移动端正文视图：分页（PageView）与滚动（ListView）两种模式的可交互行为。
/// 版式参数本身由 reader_paginator_test.dart 覆盖。
void main() {
  final paragraphs = [
    for (var i = 0; i < 40; i++)
      '第$i段·' + '天地玄黄宇宙洪荒日月盈昃辰宿列张寒来暑往秋收冬藏' * 3,
  ];

  Widget host(ReaderTextController c, {bool paginated = true}) => MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 640,
              height: 480,
              child: ReaderTextView(
                controller: c,
                paragraphs: paragraphs,
                spec: const ReaderTextSpec(
                  fontSize: 16,
                  background: Color(0xFFFFFFFF),
                  foreground: Color(0xFF171717),
                ),
                paginated: paginated,
              ),
            ),
          ),
        ),
      );

  testWidgets('分页模式：可翻页、回翻，页数大于 1', (tester) async {
    final c = ReaderTextController();
    await tester.runAsync(ReaderFonts.load);
    await tester.pumpWidget(host(c));
    await tester.pumpAndSettle();
    expect(find.byType(PageView), findsOneWidget);
    expect(c.layoutComplete, isTrue);
    expect(c.pageCount, greaterThan(1));
    expect(c.page, 0);
    expect(c.atFirstPage, isTrue);

    c.nextPage();
    await tester.pumpAndSettle();
    expect(c.page, 1);
    expect(find.textContaining('第0段'), findsNothing); // 第一页已翻走

    c.prevPage();
    await tester.pumpAndSettle();
    expect(c.page, 0);
  });

  testWidgets('翻到最后一页后 atLastPage 为真', (tester) async {
    final c = ReaderTextController();
    await tester.runAsync(ReaderFonts.load);
    await tester.pumpWidget(host(c));
    await tester.pumpAndSettle();
    for (var i = 0; i < c.pageCount + 2; i++) {
      c.nextPage();
      await tester.pumpAndSettle();
    }
    expect(c.page, c.pageCount - 1);
    expect(c.atLastPage, isTrue);
  });

  testWidgets('滚动模式：ListView 渲染全部段落，可跳转到指定位置', (tester) async {
    final c = ReaderTextController();
    await tester.runAsync(ReaderFonts.load);
    await tester.pumpWidget(host(c, paginated: false));
    await tester.pumpAndSettle();
    expect(find.byType(ListView), findsOneWidget);
    c.goToAnchor(const ReaderAnchor(30, 0));
    await tester.pumpAndSettle();
    expect(c.anchor.para, greaterThan(20));
  });

  testWidgets('切换字号后仍停在原来的位置', (tester) async {
    final c = ReaderTextController();
    Widget build(double size) => MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 640,
                height: 480,
                child: ReaderTextView(
                  controller: c,
                  paragraphs: paragraphs,
                  spec: ReaderTextSpec(
                    fontSize: size,
                    background: const Color(0xFFFFFFFF),
                    foreground: const Color(0xFF171717),
                  ),
                  paginated: true,
                ),
              ),
            ),
          ),
        );
    await tester.runAsync(ReaderFonts.load);
    await tester.pumpWidget(build(16));
    await tester.pumpAndSettle();
    c.nextPage();
    c.nextPage();
    await tester.pumpAndSettle();
    expect(c.page, 2);
    final anchor = c.anchor;

    await tester.pumpWidget(build(22));
    await tester.pumpAndSettle();
    // 字号变大后总页数变多，但仍在原来那段文字附近（不会跳回第 1 页）
    expect(c.pageCount, greaterThan(1));
    expect(c.anchor.compareTo(anchor), lessThanOrEqualTo(0));
    expect(c.page, greaterThan(0));
  });
}
