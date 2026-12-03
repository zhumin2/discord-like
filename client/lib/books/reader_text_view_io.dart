import 'package:flutter/material.dart';

import '../theme.dart';

/// 桌面/移动端阅读正文：可选择的 Flutter 文本。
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
  final _scroll = ScrollController();

  @override
  void didUpdateWidget(covariant ReaderTextView old) {
    super.didUpdateWidget(old);
    if (widget.text != old.text) {
      // 换章回到顶部
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scroll.hasClients) _scroll.jumpTo(0);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      color: ChordColors.bgDark,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 40),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SelectableText(
              widget.text,
              style: TextStyle(
                fontSize: widget.fontSize,
                height: 1.8,
                color: ChordColors.textNormal,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
