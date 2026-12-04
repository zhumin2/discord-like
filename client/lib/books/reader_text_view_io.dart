import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'reader_style.dart';
import 'reader_text_core.dart';

/// 阅读正文字体（Windows/Android）：运行时经 FontLoader 加载。
///
/// 不能写进 pubspec 的 `fonts:`——Flutter Web 会在启动时把那里声明的字体全部
/// 下载（web 引擎 SkiaFontCollection.loadAssetFonts 没有 lazy 加载），而 Web 端
/// 的正文走 DOM 层、用的是 web/fonts/reader 下的 woff2 分片，根本用不到这个 TTF。
class ReaderFonts {
  static Future<void>? _future;

  static Future<void> load() {
    // 失败也要正常结束（回退字体照常阅读），否则调用方永远等不到「字体就绪」，
    // 阅读页会停在空白占位。失败时清掉缓存，下次进阅读页再试一次。
    return _future ??= Future<void>(() async {
      try {
        await (FontLoader('ChordKai')
              ..addFont(rootBundle.load('assets/fonts/ChordKai.ttf')))
            .load();
        await (FontLoader('Bitter')
              ..addFont(rootBundle.load('assets/fonts/Bitter.ttf')))
            .load();
      } catch (_) {
        _future = null;
      }
    });
  }
}

/// 正文样式：西文 Bitter，中文霞鹜文楷子集（ChordKai），都没有时回退内置黑体。
/// leadingDistribution 取 even 才和浏览器的 CSS 行高一致（行距上下均分）。
TextStyle readerBodyStyle(ReaderTextSpec spec) => TextStyle(
      fontFamily: 'Bitter',
      fontFamilyFallback: const ['ChordKai', 'NotoSansSC'],
      fontSize: spec.fontSize,
      height: spec.lineHeight,
      leadingDistribution: TextLeadingDistribution.even,
      color: spec.foreground,
    );

TextAlign readerTextAlign(ReaderTextSpec spec) =>
    spec.align == ReaderAlign.start ? TextAlign.start : TextAlign.justify;

/// 一个段落排好版之后的结果。
@visibleForTesting
class ReaderParaLayout {
  const ReaderParaLayout(this.text, this.lineCount, this.lineStarts);

  /// 带首行缩进前缀的正文。
  final String text;
  final int lineCount;

  /// 每一行首字符在 [text] 里的下标。
  final List<int> lineStarts;
}

/// 页面上的一块文字：整段，或被分页截断后的前/后半段。
@visibleForTesting
class ReaderBlock {
  const ReaderBlock(this.para, this.startLine, this.lines, this.offset);

  final int para;

  /// 从段落的第几行开始。
  final int startLine;
  final int lines;

  /// 本块首字符在段落里的下标（不含缩进前缀），记阅读位置用。
  final int offset;
}

/// 分页器：按栏宽逐段测行数，再把段落按栏高切成一栏一栏。
///
/// 可以分批推进（[advance] 给出时间预算）：长章节有上千段，一次排完会卡住
/// 首屏，所以先排够第一屏就显示，剩下的在帧间继续。
class ReaderPaginator {
  ReaderPaginator({
    required this.items,
    required this.style,
    required this.columnWidth,
    required this.columnHeight,
    required this.textDirection,
    this.align = TextAlign.justify,
    this.fontEpoch = 0,
  });

  /// 首行缩进：测量时用两个全角空格占位（TextPainter 不好塞 WidgetSpan，
  /// 而两个全角空格正好 2em）。**渲染时不能用空格**：TextAlign.justify 会把
  /// 行首空白裁掉（start 对齐才保留），所以正文用一个 2em 宽的 WidgetSpan 撑开，
  /// 见 _blockText。
  static const indent = '\u3000\u3000';
  static const int indentLen = 2;
  static const double indentEm = 2;

  final List<ReaderItem> items;
  final TextStyle style;
  final double columnWidth;
  final double columnHeight;
  final TextDirection textDirection;
  final TextAlign align;

  /// 字体代次：运行时字体加载完成后 +1，让分页按真实字体重排一次。
  final int fontEpoch;

  final List<ReaderParaLayout> layouts = [];
  final List<List<ReaderBlock>> columns = [];

  /// 每一栏已经占用的高度（含段距）。
  final List<double> _used = [];
  bool _closed = true;

  /// 行高（像素）：字号 × 行距，分页按它切行。
  double get pitch => style.fontSize! * (style.height ?? ReaderTypography.lineHeight);
  double get gap => style.fontSize! * ReaderTypography.paragraphGapEm;
  int get _capacity => math.max(1, (columnHeight / pitch + 1e-6).floor());
  bool get done => layouts.length >= items.length;

  /// 在 [budget] 之内尽量多排几段。返回 false 表示已经排完。
  bool advance(Duration budget) {
    if (done) return false;
    final sw = Stopwatch()..start();
    do {
      _place(layouts.length);
    } while (!done && sw.elapsed < budget);
    return true;
  }

  static int _minLines(int total) => total >= 4 ? 2 : 1;

  /// 图片块在栏里的高度（像素）：按宽高比铺满栏宽，最高不超过栏高的 85%。
  double imageHeight(ReaderItem item) {
    final aspect = item.aspect > 0 ? item.aspect : 4 / 3;
    final byWidth = columnWidth / aspect;
    return math.min(byWidth, columnHeight * 0.85);
  }

  /// 图片是一整块，不能跨栏切断：本栏放不下就换一栏。
  void _placeImage(int i) {
    final h = imageHeight(items[i]);
    layouts.add(ReaderParaLayout('', 0, const []));
    if (_closed) {
      columns.add(<ReaderBlock>[]);
      _used.add(0);
      _closed = false;
    }
    final need = (_used.last == 0 ? 0 : gap) + h;
    if (_used.last > 0 && _used.last + need > columnHeight + 0.5) {
      _closed = true;
      columns.add(<ReaderBlock>[]);
      _used.add(0);
      _closed = false;
    }
    columns.last.add(ReaderBlock(i, 0, 0, 0));
    _used.last += (_used.last == 0 ? 0 : gap) + h;
  }

  void _place(int i) {
    final item = items[i];
    if (item.isImage) {
      _placeImage(i);
      return;
    }
    final text = '$indent${item.text}';
    final lay = _measure(text);
    layouts.add(lay);
    var startLine = 0;
    final total = lay.lineCount;
    while (startLine < total) {
      if (_closed) {
        columns.add(<ReaderBlock>[]);
        _used.add(0);
        _closed = false;
      }
      final open = _used.last == 0;
      final left = total - startLine;
      var fit = open
          ? math.min(left, _capacity)
          : math.min(left, ((columnHeight - _used.last - gap) / pitch + 1e-6).floor());
      if (fit < (open ? 1 : _minLines(total))) {
        // 这一栏放不下了：关栏，段落余下的行去下一栏接着排
        _closed = true;
        continue;
      }
      // 段末至少留 _minLines 行，避免最后一行孤零零落到下一栏。
      // 若压到 _minLines 行后前半段又不足 _minLines 行（段落本身就短），
      // 干脆整段挪到下一栏，两边都不留孤行。
      if (left - fit > 0 && left - fit < _minLines(total)) {
        final reduced = left - _minLines(total);
        if (reduced < _minLines(total)) {
          _closed = true;
          continue;
        }
        fit = reduced;
      }
      columns.last.add(ReaderBlock(i, startLine, fit, _offsetOf(lay, startLine)));
      _used.last += (open ? 0 : gap) + fit * pitch;
      startLine += fit;
      if (startLine < total) _closed = true;
    }
  }

  static int _offsetOf(ReaderParaLayout lay, int startLine) {
    if (startLine == 0) return 0;
    return math.max(0, lay.lineStarts[startLine] - indentLen);
  }

  ReaderParaLayout _measure(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textAlign: align,
      textScaler: TextScaler.noScaling,
    )..layout(minWidth: columnWidth, maxWidth: columnWidth);
    final count = painter.computeLineMetrics().length;
    final starts = List<int>.filled(count, 0);
    for (var k = 0; k < count; k++) {
      starts[k] = painter.getPositionForOffset(Offset(1, (k + 0.5) * pitch)).offset;
    }
    painter.dispose();
    return ReaderParaLayout(text, count, starts);
  }

  /// 某一栏栏首的位置。
  ReaderAnchor? columnAnchor(int c) {
    if (c < 0 || c >= columns.length || columns[c].isEmpty) return null;
    final b = columns[c].first;
    return ReaderAnchor(b.para, b.offset);
  }

  /// [a] 落在第几栏；还没排到那里时返回 null。
  int? columnOf(ReaderAnchor a) {
    if (columns.isEmpty) return null;
    final last = done || a.isEnd ? columns.length - 1 : null;
    if (a.isEnd || a.para >= layouts.length) return last;
    var found = 0;
    for (var c = 0; c < columns.length; c++) {
      final s = columnAnchor(c);
      if (s != null && s.compareTo(a) <= 0) found = c;
    }
    return found;
  }

  /// 滚动模式下 [a] 的纵向像素位置。
  double offsetOf(ReaderAnchor a) {
    var offset = 0.0;
    for (var i = 0; i < layouts.length && i < a.para; i++) {
      offset += layouts[i].lineCount * pitch + gap;
    }
    if (a.isEnd) return offset;
    if (a.para < layouts.length) {
      final lay = layouts[a.para];
      final at = a.offset + indentLen;
      for (var k = 0; k + 1 < lay.lineCount; k++) {
        if (lay.lineStarts[k + 1] > at) break;
        offset += pitch;
      }
    }
    return offset;
  }

  /// 滚动模式下像素位置 [offset] 处是哪一段。
  ReaderAnchor anchorAtOffset(double offset) {
    var acc = 0.0;
    for (var i = 0; i < layouts.length; i++) {
      final h = layouts[i].lineCount * pitch;
      if (offset < acc + h) return ReaderAnchor(i, 0);
      acc += h + gap;
    }
    return ReaderAnchor(math.max(0, layouts.length - 1), 0);
  }
}

/// 阅读正文（桌面/移动端）：分页时用 PageView 左右翻页，滚动时用 ListView。
class ReaderTextView extends StatefulWidget {
  const ReaderTextView({
    super.key,
    required this.controller,
    required this.items,
    required this.spec,
    required this.paginated,
    this.initialAnchor,
    this.onTap,
  });

  final ReaderTextController controller;
  final List<ReaderItem> items;
  final ReaderTextSpec spec;

  /// true：分页翻页；false：上下滚动。
  final bool paginated;
  final ReaderAnchor? initialAnchor;
  final ValueChanged<ReaderTapZone>? onTap;

  @override
  State<ReaderTextView> createState() => _ReaderTextViewState();
}

class _ReaderTextViewState extends State<ReaderTextView>
    implements ReaderTextDriver {
  final _pages = PageController();
  final _scroll = ScrollController();

  ReaderPaginator? _pag;

  /// 重排期间的旧版式：新分页还没排到当前位置时先继续显示它，避免闪一下转圈。
  ReaderPaginator? _stale;
  ReaderColumns _cols = const ReaderColumns(1, 1, 0);
  int _gen = 0;
  int _page = 0;
  ReaderAnchor? _pending;
  int _fontEpoch = 0;
  Offset? _downAt;
  DateTime? _downAtTime;
  DateTime _lastWheel = DateTime.fromMillisecondsSinceEpoch(0);

  ReaderTextController get _c => widget.controller;

  @override
  void initState() {
    super.initState();
    attachReaderTextDriver(widget.controller, this);
    _pending = widget.initialAnchor;
    // 字体在运行时加载（Windows/Android 没有 CSS 的 @font-face）。先用回退字体
    // 照常排版，字体到位后 +1 代次触发一次重排，不会出现空白页。
    ReaderFonts.load().whenComplete(() {
      if (mounted) setState(() => _fontEpoch++);
    });
  }

  @override
  void didUpdateWidget(covariant ReaderTextView old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      detachReaderTextDriver(old.controller, this);
      attachReaderTextDriver(widget.controller, this);
    }
    if (old.paginated != widget.paginated) {
      // 翻页方式切换：从当前位置接着读
      _pending = _currentAnchor();
    }
  }

  @override
  void dispose() {
    _gen++;
    detachReaderTextDriver(widget.controller, this);
    _pages.dispose();
    _scroll.dispose();
    super.dispose();
  }

  ReaderAnchor? _currentAnchor() {
    if (_pending != null) return _pending;
    final p = _pag;
    if (p == null) return null;
    if (!widget.paginated) {
      return p.layouts.isEmpty ? null : p.anchorAtOffset(_scroll.hasClients ? _scroll.offset : 0);
    }
    return p.columnAnchor(math.min(_page * _cols.count, p.columns.length - 1));
  }

  @override
  Widget build(BuildContext context) {
    final bg = widget.spec.background;
    return ColoredBox(
      color: bg,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // 页眉/页脚留白由阅读页在视图外面布置，这里只扣掉左右页边距
          final areaW = math.max(1.0, constraints.maxWidth - 2 * widget.spec.sideMargin);
          final areaH = math.max(1.0, constraints.maxHeight);
          final p = _ensure(areaW, areaH, context);
          final Widget body;
          if (!widget.paginated) {
            body = _buildScroll(p);
          } else if (_pending != null && _stale == null) {
            // 正在找位置（比如重开书时回到上次读到的那一页）
            body = const Center(child: CircularProgressIndicator(strokeWidth: 2));
          } else {
            body = _buildPaged(_stale ?? p);
          }
          // 用原始指针事件判定点击，不参与手势竞争（选字、划页照常）
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) {
              _downAt = e.localPosition;
              _downAtTime = DateTime.now();
            },
            onPointerUp: (e) => _onTapUp(e.localPosition, constraints.maxWidth),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: widget.spec.sideMargin),
              child: body,
            ),
          );
        },
      ),
    );
  }

  /// 保证分页器与当前的段落/字号/栏宽/栏高一致；不一致就重排，并保住当前位置。
  ReaderPaginator _ensure(double areaW, double areaH, BuildContext context) {
    final cols = ReaderColumns.of(areaW, mode: widget.spec.columnMode);
    final columnHeight = widget.paginated ? areaH : 1e9;
    final old = _pag;
    if (old != null &&
        old.columnWidth == cols.width &&
        old.columnHeight == columnHeight &&
        old.style.fontSize == widget.spec.fontSize &&
        old.style.height == widget.spec.lineHeight &&
        old.align == readerTextAlign(widget.spec) &&
        old.fontEpoch == _fontEpoch &&
        identical(old.items, widget.items)) {
      return old;
    }
    // 重排前的页首位置
    _pending = _currentAnchor();
    // 翻页方式切换时旧版式没有可复用的栏，只有同模式重排（字号/窗口）才沿用旧页
    _stale = old != null && old.columnHeight == columnHeight ? old : null;
    _cols = cols;
    final p = ReaderPaginator(
      items: widget.items,
      style: readerBodyStyle(widget.spec),
      columnWidth: cols.width,
      columnHeight: columnHeight,
      textDirection: Directionality.of(context),
      align: readerTextAlign(widget.spec),
      fontEpoch: _fontEpoch,
    );
    _pag = p;
    _gen++;
    final gen = _gen;
    // 先同步排出第一屏，剩下的在帧间继续
    p.advance(const Duration(milliseconds: 10));
    _resolve();
    SchedulerBinding.instance.addPostFrameCallback((_) => _pump(p, gen));
    return p;
  }

  Future<void> _pump(ReaderPaginator p, int gen) async {
    while (mounted && identical(_pag, p) && gen == _gen) {
      if (p.done) break;
      // 让出一帧给 UI，再做下一段
      await Future<void>.delayed(Duration.zero);
      if (!mounted || !identical(_pag, p) || gen != _gen) return;
      p.advance(const Duration(milliseconds: 8));
      _resolve();
      _changed();
    }
    if (mounted && identical(_pag, p) && gen == _gen) {
      _resolve();
      _changed();
    }
  }

  /// 目标位置一旦排到，就跳过去。
  void _resolve() {
    final a = _pending;
    final p = _pag;
    if (a == null || p == null) return;
    if (widget.paginated) {
      final c = p.columnOf(a);
      if (c == null) return;
      _page = (c / _cols.count).floor();
      _pending = null;
      _stale = null;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pages.hasClients) _pages.jumpToPage(_page);
      });
    } else {
      if (a.para >= p.layouts.length && !p.done) return;
      _pending = null;
      _stale = null;
      final offset = p.offsetOf(a);
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(offset);
      });
    }
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _report();
  }

  void _report() {
    final p = _pag;
    if (p == null) return;
    if (!widget.paginated) {
      final atBottom = _scroll.hasClients &&
          p.done &&
          _scroll.offset >= _scroll.position.maxScrollExtent - 1;
      final at = _scroll.hasClients ? _scroll.offset : 0.0;
      _c.report(
        page: 0,
        pageCount: 1,
        complete: atBottom,
        anchor: p.layouts.isEmpty ? const ReaderAnchor(0, 0) : p.anchorAtOffset(at),
      );
      return;
    }
    final n = _cols.count;
    _c.report(
      page: _page,
      pageCount: (p.columns.length / n).ceil(),
      complete: p.done,
      anchor: p.columnAnchor(math.min(_page * n, p.columns.length - 1)) ??
          const ReaderAnchor(0, 0),
    );
  }

  // ---- 分页 ----

  Widget _buildPaged(ReaderPaginator p) {
    final n = _cols.count;
    final full = p.columns.length ~/ n;
    final rest = p.columns.length % n != 0 || !p.done;
    return SelectionArea(
      child: PageView.builder(
        controller: _pages,
        itemCount: full + (rest ? 1 : 0),
        itemBuilder: (context, i) => _buildPage(p, i),
        onPageChanged: (i) {
          if (_stale != null) return;
          _page = i;
          _report();
        },
      ),
    );
  }

  Widget _buildPage(ReaderPaginator p, int i) {
    final n = _cols.count;
    final style = readerBodyStyle(ReaderTextSpec(
      fontSize: p.style.fontSize!,
      background: widget.spec.background,
      foreground: widget.spec.foreground,
    ));
    final children = <Widget>[];
    for (var k = 0; k < n; k++) {
      if (k > 0) children.add(SizedBox(width: _cols.gap));
      final c = i * n + k;
      if (c >= p.columns.length) {
        children.add(SizedBox(
          width: _cols.width,
          child: p.done
              ? null
              : const Center(child: CircularProgressIndicator(strokeWidth: 2)),
        ));
      } else {
        children.add(SizedBox(
          width: _cols.width,
          child: _buildColumn(p, p.columns[c], style),
        ));
      }
    }
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: _onPointerSignal,
      child: Center(
        child: SizedBox(
          width: _cols.pageWidth,
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ),
    );
  }

  Widget _buildColumn(ReaderPaginator p, List<ReaderBlock> blocks, TextStyle style) {
    final items = <Widget>[];
    for (var j = 0; j < blocks.length; j++) {
      final b = blocks[j];
      if (j > 0) items.add(SizedBox(height: p.gap));
      items.add(b.lines == 0
          ? _blockImage(b)
          : _blockText(b, p.layouts[b.para], style));
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: items,
    );
  }

  /// 整段直接输出；被截断的前半段用 maxLines 截（保持两端对齐），
  /// 后半段从行首的字符重新输出（不带回首行缩进）。
  Widget _blockImage(ReaderBlock b) {
    final item = widget.items[b.para];
    final p = _pag;
    final width = _cols.width;
    final height = p == null ? width * 0.75 : p.imageHeight(item);
    return SizedBox(
      height: height,
      child: Center(
        child: Image.memory(
          item.image!,
          width: width,
          height: height,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      ),
    );
  }

  Widget _blockText(ReaderBlock b, ReaderParaLayout lay, TextStyle style) {
    final int? maxLines;
    final String body;
    final bool first;
    if (b.startLine == 0) {
      // 去掉测量用的全角空格前缀，缩进改用 WidgetSpan 画（justify 会裁掉行首空白）
      body = lay.text.substring(ReaderPaginator.indentLen);
      maxLines = b.lines == lay.lineCount ? null : b.lines;
      first = true;
    } else {
      body = lay.text.substring(lay.lineStarts[b.startLine]);
      maxLines = b.startLine + b.lines == lay.lineCount ? null : b.lines;
      first = false;
    }
    final span = first
        ? TextSpan(children: [
            WidgetSpan(
              // 只占横向空间：1px 高的占位块不改变行高
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: SizedBox(
                width: style.fontSize! * ReaderPaginator.indentEm,
                height: 1,
              ),
            ),
            TextSpan(text: body),
          ])
        : TextSpan(text: body);
    return Text.rich(
      span,
      style: style,
      textAlign: readerTextAlign(widget.spec),
      maxLines: maxLines,
      overflow: TextOverflow.clip,
      textScaler: TextScaler.noScaling,
    );
  }

  // ---- 滚动 ----

  Widget _buildScroll(ReaderPaginator p) {
    final style = readerBodyStyle(widget.spec);
    return NotificationListener<ScrollEndNotification>(
      onNotification: (_) {
        _report();
        return false;
      },
      child: SelectionArea(
        child: ListView.builder(
          controller: _scroll,
          // 每一项的高度用测好的值，跳转到某一段时不用先把前面的段落都排版
          itemExtentBuilder: (i, _) => i < p.layouts.length
              ? (widget.items[i].isImage
                  ? p.imageHeight(widget.items[i]) + p.gap
                  : p.layouts[i].lineCount * p.pitch + (i + 1 < widget.items.length ? p.gap : 0))
              : 48.0,
          itemCount: widget.items.length,
          itemBuilder: (context, i) {
            if (i >= p.layouts.length) {
              return const Center(child: SizedBox.shrink());
            }
            final item = widget.items[i];
            if (item.isImage) return _blockImageScroll(item, p);
            return Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: _cols.width),
                child: Text.rich(
                  TextSpan(children: [
                    WidgetSpan(
                      alignment: PlaceholderAlignment.baseline,
                      baseline: TextBaseline.alphabetic,
                      child: SizedBox(
                          width: style.fontSize! * ReaderPaginator.indentEm, height: 1),
                    ),
                    TextSpan(text: item.text),
                  ]),
                  style: style,
                  textAlign: readerTextAlign(widget.spec),
                  textScaler: TextScaler.noScaling,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _blockImageScroll(ReaderItem item, ReaderPaginator p) => Center(
        child: Image.memory(
          item.image!,
          width: _cols.width,
          fit: BoxFit.contain,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      );

  // ---- 输入 ----

  void _onPointerSignal(PointerSignalEvent e) {
    if (e is! PointerScrollEvent) return;
    // 包在每一页里面（比 PageView 的滚动监听更靠内），滚轮才会被判给翻页而不是滚动半页又弹回
    GestureBinding.instance.pointerSignalResolver.register(e, (_) {
      final now = DateTime.now();
      if (now.difference(_lastWheel).inMilliseconds < 240) return;
      _lastWheel = now;
      if (e.scrollDelta.dy > 0) {
        nextPage();
      } else if (e.scrollDelta.dy < 0) {
        prevPage();
      }
    });
  }

  // ---- ReaderTextDriver ----

  @override
  void nextPage() {
    if (_stale != null) return;
    if (!widget.paginated) {
      _scrollBy(1);
      return;
    }
    final p = _pag;
    if (p == null) return;
    final last = (p.columns.length / _cols.count).ceil() - 1;
    if (_page < last) _goTo(_page + 1);
  }

  @override
  void prevPage() {
    if (_stale != null) return;
    if (!widget.paginated) {
      _scrollBy(-1);
      return;
    }
    if (_page > 0) _goTo(_page - 1);
  }

  void _goTo(int page) {
    _page = page;
    _report();
    if (widget.spec.pageTurn == ReaderPageTurn.none) {
      _pages.jumpToPage(page);
      return;
    }
    _pages.animateToPage(page,
        duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  }

  void _scrollBy(int direction) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position;
    final step = math.max(40.0, pos.viewportDimension - 2.4 * _pag!.pitch);
    final target = (_scroll.offset + direction * step)
        .clamp(0.0, pos.maxScrollExtent)
        .toDouble();
    _scroll.animateTo(target,
        duration: const Duration(milliseconds: 260), curve: Curves.easeOutCubic);
  }

  @override
  void goToAnchor(ReaderAnchor anchor) {
    _pending = anchor;
    _resolve();
    if (_pending == null) _changed();
  }

  /// 点击左侧 1/3 上一页、右侧 1/3 下一页、中间切换工具栏。
  void _onTapUp(Offset at, double width) {
    final down = _downAt;
    final time = _downAtTime;
    _downAt = null;
    if (down == null || time == null) return;
    // 拖动（划页/选字）和长按（选字）不算点击
    if ((at - down).distance > 12 ||
        DateTime.now().difference(time).inMilliseconds > 400) {
      return;
    }
    final zone = at.dx < width / 3
        ? ReaderTapZone.left
        : at.dx > width * 2 / 3
            ? ReaderTapZone.right
            : ReaderTapZone.center;
    widget.onTap?.call(zone);
  }
}
