/// 图片元数据（宽高比）的平台实现：
/// - IO：用 dart:ui 解码
/// - Web：DOM 层交给浏览器，返回 0
library;

export 'reader_image_meta_io.dart'
    if (dart.library.html) 'reader_image_meta_web.dart';
