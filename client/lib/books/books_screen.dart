import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../file_picker.dart';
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
  bool _uploading = false;
  String? _error;

  /// 排序方式（前端排，书库本身按目录扫描顺序返回）
  _BookSort _sort = _BookSort.def;

  List<Book> get _sorted {
    final list = [..._books];
    switch (_sort) {
      case _BookSort.def:
        break;
      case _BookSort.title:
        list.sort((a, b) => a.title.compareTo(b.title));
      case _BookSort.author:
        list.sort((a, b) {
          final c = a.author.compareTo(b.author);
          return c != 0 ? c : a.title.compareTo(b.title);
        });
    }
    return list;
  }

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
            tooltip: '上传书籍',
            icon: const Icon(Icons.upload_file),
            onPressed: _uploading ? null : _importBook,
          ),
          PopupMenuButton<_BookSort>(
            tooltip: '排序',
            icon: const Icon(Icons.sort),
            initialValue: _sort,
            onSelected: (v) => setState(() => _sort = v),
            itemBuilder: (_) => const [
              PopupMenuItem(value: _BookSort.def, child: Text('默认顺序')),
              PopupMenuItem(value: _BookSort.title, child: Text('按书名')),
              PopupMenuItem(value: _BookSort.author, child: Text('按作者')),
            ],
          ),
          IconButton(
            // 重新扫描书库目录：往服务器目录里放书后不用重启 talebook-go
            tooltip: '重新扫描书库',
            icon: const Icon(Icons.refresh),
            onPressed: _uploading ? null : _rescan,
          ),
          const SizedBox(width: 4),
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
          if (_uploading) const LinearProgressIndicator(minHeight: 2),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  /// 上传一本书：选文件 → 传给后端 → 重新拉列表。
  Future<void> _importBook() async {
    final api = ref.read(bookApiProvider);
    if (api == null) return;
    final picked = await pickFile();
    if (picked == null) return; // 用户取消
    final name = picked.name.toLowerCase();
    if (!name.endsWith('.epub') && !name.endsWith('.txt')) {
      _toast('只支持 EPUB / TXT 文件');
      return;
    }
    setState(() => _uploading = true);
    try {
      final book = await api.importBook(picked.name, picked.bytes);
      if (!mounted) return;
      _toast('已导入《${book.title}》');
      await _load(_search.text.trim());
    } catch (e) {
      if (mounted) _toast('导入失败：$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _rescan() async {
    final api = ref.read(bookApiProvider);
    if (api == null) return;
    setState(() => _uploading = true);
    try {
      final total = await api.rescan();
      if (!mounted) return;
      _toast('书库已重新扫描（共 $total 本）');
      await _load(_search.text.trim());
    } catch (e) {
      if (mounted) _toast('扫描失败：$e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  Future<void> _confirmDelete(Book book) async {
    final api = ref.read(bookApiProvider);
    if (api == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ChordColors.bgDarker,
        title: const Text('删除书籍'),
        content: Text('确定从书库删除《${book.title}》吗？\n服务器上的文件也会被删除，无法恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: ChordColors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await api.deleteBook(book.stableId);
      if (!mounted) return;
      setState(() => _books = [for (final b in _books) if (b.stableId != book.stableId) b]);
      _toast('已删除《${book.title}》');
    } catch (e) {
      if (mounted) _toast('删除失败：$e');
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(msg),
      behavior: SnackBarBehavior.floating,
      duration: const Duration(seconds: 3),
    ));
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
    final books = _sorted;
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 200,
        mainAxisSpacing: 18,
        crossAxisSpacing: 16,
        childAspectRatio: 0.58,
      ),
      itemCount: books.length,
      itemBuilder: (_, i) => _BookCard(
          book: books[i],
          api: api,
          onDelete: _uploading ? null : () => _confirmDelete(books[i])),
    );
  }
}

enum _BookSort { def, title, author }

class _BookCard extends StatelessWidget {
  final Book book;
  final BookApi api;
  final VoidCallback? onDelete;

  const _BookCard({required this.book, required this.api, this.onDelete});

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
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    FutureBuilder<Uint8List?>(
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
                    // 书库管理入口：删除这本书（仅服主可见整个书库）
                    if (onDelete != null)
                      Positioned(
                        top: 2,
                        right: 2,
                        child: Tooltip(
                          message: '删除书籍',
                          child: Material(
                            color: Colors.black45,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: onDelete,
                              child: const Padding(
                                padding: EdgeInsets.all(4),
                                child: Icon(Icons.delete_outline,
                                    size: 16, color: Colors.white),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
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
