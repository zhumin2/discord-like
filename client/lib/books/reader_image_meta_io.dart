import 'dart:typed_data';
import 'dart:ui' as ui;

/// 取图片的宽高比（宽 / 高），给分页器按比例占位用。
/// 解码失败时返回 0，调用方按 4:3 处理。
Future<double> readerImageAspect(Uint8List bytes) async {
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final w = frame.image.width;
    final h = frame.image.height;
    frame.image.dispose();
    codec.dispose();
    if (w <= 0 || h <= 0) return 0;
    return w / h;
  } catch (_) {
    return 0;
  }
}
