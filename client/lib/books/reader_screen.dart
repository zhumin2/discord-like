import 'package:flutter/material.dart';

import '../theme.dart';
import 'book_api.dart';
import 'book_models.dart';
import 'reader_text_view.dart';

/// 阅读页：章节目录（右侧抽屉）、章节正文、上下章、字号调节、进度同步。
class ReaderScreen extends StatefulWidget {
  final Book book;
  final BookApi api;

  const ReaderScreen({super.key, required this.book, required this.api});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  List<BookChapter> _toc = const [];
  BookContent? _content;
  int _index = 0;
  int _total = 0;
  bool _loading = true;
  String? _error;
  double _fontSize = 18;

  String get _sid => widget.book.stableId;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final results = await Future.wait([
        widget.api.chapters(_sid),
        widget.api.progress(_sid),
      ]);
      final toc = results[0] as List<BookChapter>;
      final progress = results[1] as BookProgress?;
      var idx = progress?.chapter ?? 0;
      if (idx < 0 || idx >= toc.length) idx = 0;
      if (!mounted) return;
      setState(() {
        _toc = toc;
        _total = toc.length;
        _index = idx;
      });
      await _load(idx);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _load(int index) async {
    setState(() => _loading = true);
    try {
      final c = await widget.api.content(_sid, index);
      if (!mounted) return;
      setState(() {
        _content = c;
        _index = c.index;
        if (c.total > 0) _total = c.total;
        _loading = false;
        _error = null;
      });
      final total = _total;
      if (total > 0) {
        // 进度上报失败不影响阅读
        widget.api.saveProgress(_sid,
            chapter: c.index, percent: (c.index + 1) / total);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _go(int index) {
    if (index < 0 || (_total > 0 && index >= _total)) return;
    _load(index);
  }

  void _setFont(double v) {
    final next = v.clamp(14.0, 28.0);
    setState(() => _fontSize = next);
  }

  @override
  Widget build(BuildContext context) {
    final content = _content;
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: ChordColors.bgDark,
      appBar: AppBar(
        backgroundColor: ChordColors.bgDarker,
        titleSpacing: 0,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(widget.book.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    fontFamilyFallback: bookMetaFallback)),
            if (content != null && content.title.isNotEmpty)
              Text(content.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11,
                      color: ChordColors.textMuted,
                      fontFamilyFallback: bookMetaFallback)),
          ],
        ),
        actions: [
          IconButton(
            tooltip: '目录',
            icon: const Icon(Icons.toc),
            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
          ),
        ],
      ),
      endDrawer: _buildToc(),
      body: Column(
        children: [
          if (_loading && content != null)
            const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _buildBody()),
          _buildBottomBar(),
        ],
      ),
    );
  }

  Widget _buildBody() {
    final content = _content;
    if (content != null) {
      return ReaderTextView(text: content.text, fontSize: _fontSize);
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Text(_error!,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: ChordColors.textMuted)),
            ),
            const SizedBox(height: 12),
            TextButton(onPressed: _init, child: const Text('重试')),
          ],
        ),
      );
    }
    return const Center(
        child: Text('这一章没有内容', style: TextStyle(color: ChordColors.textMuted)));
  }

  Widget _buildBottomBar() {
    final content = _content;
    // 进度以本地 _index/_total 为准：talebook-go 的 prev/next 不做边界收敛
    // （最后一章也会返回 next=chapter+1），直接用会出现"点得动但没反应"。
    final hasPrev = _index > 0;
    final hasNext = _total > 0 ? _index + 1 < _total : (content?.next ?? -1) >= 0;
    return Container(
      height: 52,
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: const BoxDecoration(
        color: ChordColors.bgDarker,
        border: Border(top: BorderSide(color: Color(0x22000000))),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: '上一章',
            icon: const Icon(Icons.chevron_left),
            onPressed: hasPrev ? () => _go(_index - 1) : null,
          ),
          Expanded(
            child: Text(
              _total > 0 ? '第 ${_index + 1} / $_total 章' : '',
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: ChordColors.textMuted),
            ),
          ),
          IconButton(
            tooltip: '下一章',
            icon: const Icon(Icons.chevron_right),
            onPressed: hasNext ? () => _go(_index + 1) : null,
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: '字小一点',
            icon: const Icon(Icons.text_decrease, size: 20),
            onPressed: _fontSize > 14 ? () => _setFont(_fontSize - 2) : null,
          ),
          Text('${_fontSize.toInt()}',
              style: const TextStyle(fontSize: 12, color: ChordColors.textMuted)),
          IconButton(
            tooltip: '字大一点',
            icon: const Icon(Icons.text_increase, size: 20),
            onPressed: _fontSize < 28 ? () => _setFont(_fontSize + 2) : null,
          ),
        ],
      ),
    );
  }

  Widget _buildToc() {
    return Drawer(
      backgroundColor: ChordColors.bgDarker,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(widget.book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: ChordColors.textBright,
                          fontFamilyFallback: bookMetaFallback)),
                  if (widget.book.author.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(widget.book.author,
                          style: const TextStyle(
                              fontSize: 12,
                              color: ChordColors.textMuted,
                              fontFamilyFallback: bookMetaFallback)),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('共 $_total 章',
                        style: const TextStyle(
                            fontSize: 11.5, color: ChordColors.textMuted)),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.builder(
                itemCount: _toc.length,
                itemBuilder: (_, i) {
                  final c = _toc[i];
                  final selected = i == _index;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: const Color(0x1FFFFFFF),
                    title: Text(
                      c.title.isEmpty ? '第 ${i + 1} 章' : c.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: selected
                            ? ChordColors.textBright
                            : ChordColors.textNormal,
                        fontFamilyFallback: bookMetaFallback,
                      ),
                    ),
                    trailing: c.chars > 0
                        ? Text('${c.chars}',
                            style: const TextStyle(
                                fontSize: 10.5, color: ChordColors.textMuted))
                        : null,
                    onTap: () {
                      Navigator.of(context).pop();
                      _go(i);
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
