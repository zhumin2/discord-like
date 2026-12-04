import 'dart:typed_data';

/// Web 端正文是 DOM 层，图片尺寸交给浏览器（CSS max-width/max-height），
/// 不需要预先解码；这里直接返回 0 让调用方忽略比例。
Future<double> readerImageAspect(Uint8List bytes) async => 0;
