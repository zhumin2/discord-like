import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'reader_style.dart';

/// 把章节正文拆成段落：talebook-go 的正文用换行分段，一行一段。
List<String> readerParagraphs(String text) => [
      for (final line in text.split('\n'))
        if (line.trim().isNotEmpty) line.trim(),
    ];

/// 正文里的一项：一段文字，或一张插图（插图自带宽高比，分页时按比例占位）。
class ReaderItem {
  const ReaderItem.text(this.text)
      : image = null,
        aspect = 0,
        alt = '';

  const ReaderItem.image(this.image, this.aspect, {this.alt = ''}) : text = '';

  final String text;
  final Uint8List? image;

  /// 宽 / 高。拿不到尺寸时按 4:3 处理。
  final double aspect;
  final String alt;

  bool get isImage => image != null;
}

/// 章节内的阅读位置：第 [para] 段的第 [offset] 个字符（不含首行缩进）。
/// 字号/版式/窗口大小变化后用它找回原来的位置。
class ReaderAnchor {
  const ReaderAnchor(this.para, this.offset);

  /// 章节末尾（从后一章往回翻时用）。
  static const end = ReaderAnchor(1 << 30, 0);

  final int para;
  final int offset;

  bool get isEnd => para >= 1 << 30;

  int compareTo(ReaderAnchor other) =>
      para != other.para ? para - other.para : offset - other.offset;

  Map<String, dynamic> toJson() => {'p': para, 'o': offset};

  static ReaderAnchor? fromJson(Object? j) {
    if (j is! Map) return null;
    final p = (j['p'] as num?)?.toInt();
    final o = (j['o'] as num?)?.toInt();
    if (p == null || o == null || p < 0 || o < 0) return null;
    return ReaderAnchor(p, o);
  }

  @override
  bool operator ==(Object other) =>
      other is ReaderAnchor && other.para == para && other.offset == offset;

  @override
  int get hashCode => Object.hash(para, offset);

  @override
  String toString() => 'ReaderAnchor($para, $offset)';
}

enum ReaderTapZone { left, center, right }

/// 正文样式：阅读页按偏好算好传给平台视图（字号、配色、分栏、行距、边距等）。
class ReaderTextSpec {
  const ReaderTextSpec({
    required this.fontSize,
    required this.background,
    required this.foreground,
    this.columnMode = ReaderColumnMode.auto,
    this.align = ReaderAlign.justify,
    this.pageTurn = ReaderPageTurn.slide,
    this.lineHeight = ReaderTypography.lineHeight,
    this.sideMargin = ReaderTypography.sideMargin,
  });

  final double fontSize;
  final Color background;
  final Color foreground;

  /// 单页 / 双页 / 自动分栏
  final ReaderColumnMode columnMode;
  final ReaderAlign align;
  final ReaderPageTurn pageTurn;
  final double lineHeight;

  /// 左右页边距（像素）
  final double sideMargin;
}

/// 平台视图要实现的翻页动作。
abstract interface class ReaderTextDriver {
  void nextPage();

  void prevPage();

  void goToAnchor(ReaderAnchor anchor);
}

/// 阅读页与正文视图之间的双向通道：页面调用 nextPage/prevPage/goToAnchor，
/// 视图在翻页、重排、分页推进后回写页码与位置。
class ReaderTextController extends ChangeNotifier {
  ReaderTextDriver? _driver;
  int _page = 0;
  int _pageCount = 0;
  bool _complete = false;
  ReaderAnchor _anchor = const ReaderAnchor(0, 0);

  int get page => _page;

  /// 已排出的页数；[layoutComplete] 为 false 时还可能继续增加。
  int get pageCount => _pageCount;

  bool get layoutComplete => _complete;

  /// 当前页页首的位置。
  ReaderAnchor get anchor => _anchor;

  bool get atFirstPage => _page <= 0;

  /// 是否已在最后一页（分页还没排完时为 false：后面可能还有页）。
  bool get atLastPage => _complete && _page >= _pageCount - 1;

  void nextPage() => _driver?.nextPage();

  void prevPage() => _driver?.prevPage();

  void goToAnchor(ReaderAnchor anchor) => _driver?.goToAnchor(anchor);

  void _attach(ReaderTextDriver driver) => _driver = driver;

  void _detach(ReaderTextDriver driver) {
    if (identical(_driver, driver)) _driver = null;
  }

  /// 换章节：视图重建前先清零。
  void reset() {
    _page = 0;
    _pageCount = 0;
    _complete = false;
    _anchor = const ReaderAnchor(0, 0);
    notifyListeners();
  }

  /// 供平台视图回写。
  void report({
    int? page,
    int? pageCount,
    bool? complete,
    ReaderAnchor? anchor,
  }) {
    _page = page ?? _page;
    _pageCount = pageCount ?? _pageCount;
    _complete = complete ?? _complete;
    _anchor = anchor ?? _anchor;
    notifyListeners();
  }
}

typedef ReaderTextDriverAttach = void Function(ReaderTextDriver driver);

/// 平台视图挂到控制器上（控制器只对当前挂载的视图生效）。
void attachReaderTextDriver(ReaderTextController c, ReaderTextDriver d) =>
    c._attach(d);

void detachReaderTextDriver(ReaderTextController c, ReaderTextDriver d) =>
    c._detach(d);
