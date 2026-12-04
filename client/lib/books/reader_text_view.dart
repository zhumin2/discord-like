/// 阅读正文的跨平台实现（版式模仿 moke 内嵌的 Readest 阅读器）：
/// - IO（Windows/Android）：Flutter 文本 + 自己分页（TextPainter 测行、PageView 翻页）
/// - Web：DOM 文本层 + CSS 多栏，字体用 woff2 分片按需加载
library;

export 'reader_text_core.dart';
export 'reader_text_view_io.dart'
    if (dart.library.html) 'reader_text_view_web.dart';
