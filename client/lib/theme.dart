import 'package:flutter/material.dart';

/// 书库元数据（书名/作者/章节名）的字体回退。
/// Web 端 NotoSansSC 是 GB2312 子集，缺字时 CanvasKit 会去 fonts.gstatic.com
/// 拉 4MB 兜底字体（国内不可达 → 卡顿/方框）。BookMeta 只含当前书库元数据用到的字，
/// 体积约 100KB，放在回退链最前面即可避免。
const List<String> bookMetaFallback = ['BookMeta'];

/// Discord 风格暗色主题。
class ChordColors {
  static const blurple = Color(0xFF5865F2);
  static const green = Color(0xFF3BA55D);
  static const yellow = Color(0xFFFAA61A);
  static const red = Color(0xFFED4245);
  static const pink = Color(0xFFEB459E);

  // 背景（由深到浅）
  static const bgDarkest = Color(0xFF1E1F22); // 服务器 rail
  static const bgDarker = Color(0xFF2B2D31); // 频道列表/侧栏
  static const bgDark = Color(0xFF313338); // 聊天区
  static const bgLight = Color(0xFF383A40); // 输入框/hover
  static const bgModal = Color(0xFF4E5058);

  static const textNormal = Color(0xFFDBDEE1);
  static const textMuted = Color(0xFF949BA4);
  static const textBright = Color(0xFFF2F3F5);

  static const mentionBg = Color(0x3D5865F2);
  static const mentionText = Color(0xFFC9CDFB);
}

ThemeData buildChordTheme() {
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    fontFamily: 'NotoSansSC', // 全局中文字体（内置 Noto Sans SC）
  );
  return base.copyWith(
    scaffoldBackgroundColor: ChordColors.bgDark,
    canvasColor: ChordColors.bgDarker,
    colorScheme: base.colorScheme.copyWith(
      primary: ChordColors.blurple,
      secondary: ChordColors.blurple,
      surface: ChordColors.bgDark,
      error: ChordColors.red,
    ),
    textTheme: base.textTheme.apply(
      bodyColor: ChordColors.textNormal,
      displayColor: ChordColors.textBright,
    ),
    dividerColor: const Color(0x1F000000),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: ChordColors.bgLight,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide.none,
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      hintStyle: const TextStyle(color: ChordColors.textMuted),
    ),
    tooltipTheme: const TooltipThemeData(
      decoration: BoxDecoration(color: Colors.black, borderRadius: BorderRadius.all(Radius.circular(6))),
      // 必须显式给中文族：Tooltip 的 textStyle 不继承 ThemeData.fontFamily，
      // 不写的话中文提示会用默认的 Roboto（缺中文）→ CanvasKit 去 gstatic 拉兜底字体
      textStyle: TextStyle(
        color: Colors.white,
        fontSize: 12,
        fontFamily: 'NotoSansSC',
        fontFamilyFallback: bookMetaFallback,
      ),
    ),
    splashFactory: InkSparkle.splashFactory,
  );
}
