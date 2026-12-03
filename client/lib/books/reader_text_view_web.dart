// Web 端阅读正文：DOM 文本层。
// 为什么不用 Flutter 文本：内置 NotoSansSC 是 GB2312 子集，繁体/生僻字缺失时
// CanvasKit 会去 fonts.gstatic.com 拉 4MB 兜底字体（国内不可达 → 卡顿/方框）。
// DOM 文本用系统字体，繁体也能正常显示，还自带浏览器选择/复制。
// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

class ReaderTextView extends StatefulWidget {
  final String text;
  final double fontSize;

  const ReaderTextView({
    super.key,
    required this.text,
    required this.fontSize,
  });

  @override
  State<ReaderTextView> createState() => _ReaderTextViewState();
}

class _ReaderTextViewState extends State<ReaderTextView> {
  static const _viewType = 'chord-reader-text';
  static web.HTMLDivElement? _div;
  static bool _registered = false;

  web.HTMLDivElement _ensureDiv() {
    var div = _div;
    if (div == null) {
      div = web.document.createElement('div') as web.HTMLDivElement;
      div.id = 'chord-reader-text';
      div.style.cssText = 'height:100%;width:100%;overflow-y:auto;box-sizing:border-box;'
          'padding:24px 32px 56px;background:#313338;color:#DBDEE1;'
          'font-family:"Noto Sans SC","Noto Sans CJK SC","PingFang SC",'
          '"Microsoft YaHei","Hiragino Sans GB",sans-serif;'
          'line-height:1.8;white-space:pre-wrap;overflow-wrap:break-word;'
          'word-break:break-word;user-select:text;-webkit-user-select:text;';
      _div = div;
    }
    if (!_registered) {
      ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) => div!);
      _registered = true;
    }
    return div;
  }

  void _apply({bool scrollTop = false}) {
    final div = _ensureDiv();
    div.style.fontSize = '${widget.fontSize}px';
    // textContent 是纯文本赋值，不会把书籍内容当 HTML 执行
    if (div.textContent != widget.text) {
      div.textContent = widget.text;
    }
    if (scrollTop) {
      div.scrollTop = 0;
    }
  }

  @override
  void initState() {
    super.initState();
    _apply(scrollTop: true);
  }

  @override
  void didUpdateWidget(covariant ReaderTextView old) {
    super.didUpdateWidget(old);
    if (widget.text != old.text) {
      _apply(scrollTop: true);
    } else if (widget.fontSize != old.fontSize) {
      _apply();
    }
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}
