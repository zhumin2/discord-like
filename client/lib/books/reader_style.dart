import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../storage.dart';

/// 阅读页的排版参数。数值取自 moke（墨客，https://github.com/talebook/moke）
/// 内嵌的 Readest 阅读器：services/constants.ts 的 DEFAULT_BOOK_STYLE /
/// DEFAULT_BOOK_LAYOUT / DEFAULT_CJK_VIEW_SETTINGS，以及 utils/style.ts
/// getParagraphLayoutStyles 拼出的 CSS。
class ReaderTypography {
  ReaderTypography._();

  static const double defaultFontSize = 16;

  /// Readest 在手机上把字号整体放大 1.25 倍。
  static const double mobileFontScale = 1.25;
  static const double minFontSize = 12;
  static const double maxFontSize = 28;
  static const double lineHeight = 1.6;

  /// 首行缩进（em）与段距（em）。Readest 的 p 上下外边距都是 1em，相邻段之间
  /// 只折叠出一个 1em，所以这里段距取一个值。
  static const double textIndentEm = 2;
  static const double paragraphGapEm = 1;

  /// 页眉/页脚留白：章名在顶部居中，页码在底部右对齐。
  static const double bandHeight = 44;
  static const double sideMargin = 16;

  /// 单栏最大宽度；正文区再宽就分两栏（Readest 的 maxInlineSize=720、
  /// maxColumnCount=2、gapPercent=5）。
  static const double maxColumnWidth = 720;
  static const int maxColumnCount = 2;
  static const double columnGapFraction = 0.05;

  /// 行距可调范围（Readest 的 lineHeight 默认 1.6）。
  static const double minLineHeight = 1.3;
  static const double maxLineHeight = 2.2;

  /// 左右页边距三档（窄 / 标准 / 宽）。
  static const double narrowSideMargin = 8;
  static const double wideSideMargin = 32;

  static bool get _isMobile =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  static double get defaultFontSizeForPlatform =>
      _isMobile ? defaultFontSize * mobileFontScale : defaultFontSize;
}

/// 分栏方案：给正文区宽度，算出栏数、栏宽、栏距。
class ReaderColumns {
  const ReaderColumns(this.count, this.width, this.gap);

  final int count;
  final double width;
  final double gap;

  /// 一栏（含栏距）的步长，翻一栏就移动这么多。
  double get step => width + gap;

  /// 一屏的总宽度。
  double get pageWidth => count * width + (count - 1) * gap;

  static ReaderColumns of(double areaWidth,
      {ReaderColumnMode mode = ReaderColumnMode.auto}) {
    final gap = (areaWidth * ReaderTypography.columnGapFraction).roundToDouble();
    var n = 1;
    switch (mode) {
      case ReaderColumnMode.single:
        n = 1;
      case ReaderColumnMode.double:
        // 强制双页：宽度不够时也分两栏（窄屏会挤，但这是用户明确选的）
        n = areaWidth >= 480 ? 2 : 1;
      case ReaderColumnMode.auto:
        while (n < ReaderTypography.maxColumnCount &&
            (n + 1) * ReaderTypography.maxColumnWidth + n * gap <= areaWidth) {
          n++;
        }
    }
    final width = n == 1
        ? math.min(ReaderTypography.maxColumnWidth, areaWidth)
        // 两栏时每栏也不超过单栏上限（Readest 的 maxInlineSize），多一点留白没关系
        : math.min(ReaderTypography.maxColumnWidth,
            (areaWidth - (n - 1) * gap) / n);
    return ReaderColumns(n, width, gap);
  }
}

/// 阅读页配色。色值即 Readest styles/themes.ts 里各主题的 base-100（底）/ base-content（字）。
class ReaderTheme {
  const ReaderTheme._(
      this.id, this.label, this.lightBg, this.lightFg, this.darkBg, this.darkFg);

  final String id;
  final String label;
  final Color lightBg;
  final Color lightFg;
  final Color darkBg;
  final Color darkFg;

  (Color, Color) colors(bool dark) => dark ? (darkBg, darkFg) : (lightBg, lightFg);
}

const readerThemes = <ReaderTheme>[
  ReaderTheme._('default', '白色', Color(0xFFFFFFFF), Color(0xFF171717), Color(0xFF222222), Color(0xFFE0E0E0)),
  ReaderTheme._('gray', '灰色', Color(0xFFE0E0E0), Color(0xFF222222), Color(0xFF444444), Color(0xFFC6C6C6)),
  ReaderTheme._('sepia', '纸黄', Color(0xFFF1E8D0), Color(0xFF5B4636), Color(0xFF342E25), Color(0xFFFFD595)),
  ReaderTheme._('grass', '护眼绿', Color(0xFFD7DBBD), Color(0xFF232C16), Color(0xFF333627), Color(0xFFD8DEBA)),
  ReaderTheme._('cherry', '樱粉', Color(0xFFF0D1D5), Color(0xFF4E1609), Color(0xFF462F32), Color(0xFFE5C4C8)),
  ReaderTheme._('sky', '天蓝', Color(0xFFCEDEF5), Color(0xFF262D48), Color(0xFF282E47), Color(0xFFBABEE1)),
  ReaderTheme._('solarized', 'Solarized', Color(0xFFFDF6E3), Color(0xFF586E75), Color(0xFF002B36), Color(0xFF93A1A1)),
  ReaderTheme._('gruvbox', 'Gruvbox', Color(0xFFFBF1C7), Color(0xFF3C3836), Color(0xFF282828), Color(0xFFEBDBB2)),
  ReaderTheme._('nord', 'Nord', Color(0xFFECEFF4), Color(0xFF2E3440), Color(0xFF2E3440), Color(0xFFD8DEE9)),
  ReaderTheme._('contrast', '高对比', Color(0xFFFFFFFF), Color(0xFF000000), Color(0xFF000000), Color(0xFFFFFFFF)),
  ReaderTheme._('sunset', '晚霞', Color(0xFFFFF7F0), Color(0xFF423126), Color(0xFF3C2B25), Color(0xFFF6E1D7)),
];

/// 明暗：moke 默认跟随系统外观，也可以手动固定。
enum ReaderBrightness { auto, light, dark }

/// 翻页方式：分页（moke 默认）或上下滚动。
enum ReaderLayout { paged, scroll }

/// 分栏：自动（宽屏两栏）/ 单页 / 双页。双页就是书摊开的样子，左一页右一页。
enum ReaderColumnMode { auto, single, double }

/// 正文对齐：两端对齐（Readest 默认）/ 左对齐。
enum ReaderAlign { justify, start }

/// 翻页动画：滑动 / 直接切换。
enum ReaderPageTurn { slide, none }

/// 阅读偏好，存在本地 KV（跟设备走，不同步到服务器）。
class ReaderPrefs {
  const ReaderPrefs({
    required this.fontSize,
    required this.theme,
    required this.brightness,
    required this.layout,
    this.columnMode = ReaderColumnMode.auto,
    this.align = ReaderAlign.justify,
    this.pageTurn = ReaderPageTurn.slide,
    this.lineHeight = ReaderTypography.lineHeight,
    this.sideMargin = ReaderTypography.sideMargin,
  });

  static const _key = 'reader_prefs';

  final double fontSize;
  final ReaderTheme theme;
  final ReaderBrightness brightness;
  final ReaderLayout layout;

  /// 分栏（单页 / 双页 / 自动）
  final ReaderColumnMode columnMode;
  final ReaderAlign align;
  final ReaderPageTurn pageTurn;
  final double lineHeight;

  /// 左右页边距（像素）
  final double sideMargin;

  static ReaderPrefs get defaults => ReaderPrefs(
        fontSize: ReaderTypography.defaultFontSizeForPlatform,
        theme: readerThemes.first,
        brightness: ReaderBrightness.auto,
        layout: ReaderLayout.paged,
      );

  static Future<ReaderPrefs> load() async {
    final raw = await KeyValueStore.getString(_key);
    if (raw == null || raw.isEmpty) return defaults;
    try {
      final j = jsonDecode(raw) as Map<String, dynamic>;
      final theme = readerThemes.firstWhere(
        (t) => t.id == j['theme'],
        orElse: () => readerThemes.first,
      );
      final size = (j['fontSize'] as num?)?.toDouble() ?? defaults.fontSize;
      return ReaderPrefs(
        fontSize: size.clamp(ReaderTypography.minFontSize, ReaderTypography.maxFontSize),
        theme: theme,
        brightness: ReaderBrightness.values.firstWhere(
          (b) => b.name == j['brightness'],
          orElse: () => ReaderBrightness.auto,
        ),
        layout: j['layout'] == 'scroll' ? ReaderLayout.scroll : ReaderLayout.paged,
        columnMode: ReaderColumnMode.values.firstWhere(
          (m) => m.name == j['columnMode'],
          orElse: () => ReaderColumnMode.auto,
        ),
        align: j['align'] == 'start' ? ReaderAlign.start : ReaderAlign.justify,
        pageTurn: j['pageTurn'] == 'none' ? ReaderPageTurn.none : ReaderPageTurn.slide,
        lineHeight: ((j['lineHeight'] as num?)?.toDouble() ?? ReaderTypography.lineHeight)
            .clamp(ReaderTypography.minLineHeight, ReaderTypography.maxLineHeight),
        sideMargin: ((j['sideMargin'] as num?)?.toDouble() ?? ReaderTypography.sideMargin)
            .clamp(ReaderTypography.narrowSideMargin, ReaderTypography.wideSideMargin),
      );
    } catch (_) {
      return defaults;
    }
  }

  Future<void> save() => KeyValueStore.setString(_key, jsonEncode({
        'fontSize': fontSize,
        'theme': theme.id,
        'brightness': brightness.name,
        'layout': layout == ReaderLayout.scroll ? 'scroll' : 'paged',
        'columnMode': columnMode.name,
        'align': align.name,
        'pageTurn': pageTurn.name,
        'lineHeight': lineHeight,
        'sideMargin': sideMargin,
      }));

  ReaderPrefs copyWith({
    double? fontSize,
    ReaderTheme? theme,
    ReaderBrightness? brightness,
    ReaderLayout? layout,
    ReaderColumnMode? columnMode,
    ReaderAlign? align,
    ReaderPageTurn? pageTurn,
    double? lineHeight,
    double? sideMargin,
  }) =>
      ReaderPrefs(
        fontSize: fontSize ?? this.fontSize,
        theme: theme ?? this.theme,
        brightness: brightness ?? this.brightness,
        layout: layout ?? this.layout,
        columnMode: columnMode ?? this.columnMode,
        align: align ?? this.align,
        pageTurn: pageTurn ?? this.pageTurn,
        lineHeight: lineHeight ?? this.lineHeight,
        sideMargin: sideMargin ?? this.sideMargin,
      );

  bool isDark(BuildContext context) {
    if (brightness != ReaderBrightness.auto) return brightness == ReaderBrightness.dark;
    return MediaQuery.platformBrightnessOf(context) == Brightness.dark;
  }
}
