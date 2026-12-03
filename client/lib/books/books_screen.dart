import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../theme.dart';
import 'book_api.dart';
import 'book_models.dart';
import 'book_providers.dart';
import 'reader_screen.dart';

/// 书库页：封面网格 + 搜索，点击进入阅读页。
class BooksScreen extends ConsumerStatefulWidget {
  const BooksScreen({super.key});

  @override
  ConsumerState<BooksScreen> createState() => _BooksScreenState();
}

class _BooksScreenState extends ConsumerState<BooksScreen> {
  final _search = TextEditingController();
  Timer? _debounce;
  List<Book> _books = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  /// 先把书库元数据字体注册好再渲染列表。
  /// 否则首帧遇到子集字体里没有的字（繁体书名）时，CanvasKit 会立刻去
  /// fonts.gstatic.com 拉兜底字体（国内不可达）——字体加载存在竞态。
  static bool _metaFontLoaded = false;

  Future<void> _init() async {
    if (!_metaFontLoaded) {
      try {
        final loader = FontLoader('BookMeta')
          ..addFont(rootBundle.load('assets/fonts/BookMeta-Regular.ttf'))
          ..addFont(rootBundle.load('assets/fonts/BookMeta-Bold.ttf'));
        await loader.load();
        _metaFontLoaded = true;
      } catch (_) {
        // 字体加载失败不影响阅读（只是可能回到兜底字体）
      }
    }
    if (!mounted) return;
    await _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load([String? query]) async {
    final api = ref.read(bookApiProvider);
    if (api == null) {
      setState(() {
        _loading = false;
        _error = '未登录';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await api.books(query: query ?? _search.text.trim());
      if (!mounted) return;
      setState(() {
        _books = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  void _onQuery(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () => _load(v.trim()));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: ChordColors.bgDark,
      appBar: AppBar(
        backgroundColor: ChordColors.bgDarker,
        title: const Text('书库'),
        actions: [
          IconButton(
            tooltip: '刷新',
            icon: const Icon(Icons.refresh),
            onPressed: () => _load(),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: TextField(
              controller: _search,
              onChanged: _onQuery,
              decoration: InputDecoration(
                isDense: true,
                hintText: '搜索书名或作者',
                prefixIcon: const Icon(Icons.search, size: 20),
                filled: true,
                fillColor: ChordColors.bgLight,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildBody() {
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
            TextButton(onPressed: () => _load(), child: const Text('重试')),
          ],
        ),
      );
    }
    if (_books.isEmpty) {
      return const Center(
          child: Text('书库是空的', style: TextStyle(color: ChordColors.textMuted)));
    }
    final api = ref.read(bookApiProvider)!;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisSpacing: 18,
        crossAxisSpacing: 16,
        childAspectRatio: 0.58,
      ),
      itemCount: _books.length,
      itemBuilder: (_, i) => _BookCard(book: _books[i], api: api),
    );
  }
}

class _BookCard extends StatelessWidget {
  final Book book;
  final BookApi api;

  const _BookCard({required this.book, required this.api});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: book.readable
          ? () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => ReaderScreen(book: book, api: api),
              ))
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: double.infinity,
                color: ChordColors.bgDarker,
                child: FutureBuilder<Uint8List?>(
                  future: api.cover(book.stableId),
                  builder: (_, snap) {
                    final bytes = snap.data;
                    if (bytes != null) {
                      return Image.memory(bytes,
                          fit: BoxFit.cover, gaplessPlayback: true);
                    }
                    return const Center(
                      child: Icon(Icons.menu_book_outlined,
                          size: 34, color: ChordColors.textMuted),
                    );
                  },
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            book.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
                color: ChordColors.textBright,
                fontFamilyFallback: bookMetaFallback),
          ),
          const SizedBox(height: 2),
          Text(
            book.author.isEmpty ? '未知作者' : book.author,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
                fontSize: 11.5,
                color: ChordColors.textMuted,
                fontFamilyFallback: bookMetaFallback),
          ),
          Text(
            '${book.chapterCount} 章 · ${book.format.toUpperCase()}',
            maxLines: 1,
            style: const TextStyle(fontSize: 10.5, color: ChordColors.textMuted),
          ),
        ],
      ),
    );
  }
}
