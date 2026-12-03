/// 阅读正文的跨平台实现：
/// - IO（Windows/Android）：Flutter `SelectableText`，使用内置全量字体
/// - Web：DOM 文本层（系统字体），避开 CanvasKit 子集字体缺繁体字、
///   触发 fonts.gstatic.com 兜底字体（国内不可达）的问题
export 'reader_text_view_io.dart'
    if (dart.library.html) 'reader_text_view_web.dart';
