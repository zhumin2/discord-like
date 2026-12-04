import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../storage.dart';
import '../theme.dart';
import 'book_api.dart';
import 'book_models.dart';
import 'reader_image_meta.dart';
import 'reader_style.dart';
import 'reader_text_view.dart';

/// 阅读页，版式照着 moke（墨客）的阅读器做：
/// - 默认沉浸：页面上只有页眉（章名）和页脚（页码），点屏幕中间呼出工具栏；
/// - 左右各 1/3 点按翻页，中间切换工具栏；键盘 ←/→/空格、鼠标滚轮也能翻；
/// - 翻到章末再往后自动进下一章，章首再往前回到上一章末尾。
class ReaderScreen extends StatefulWidget {
  final Book book;
  final BookApi api;

  const ReaderScreen({super.key, required this.book, required this.api});

  @override
  State<ReaderScreen> createState() => _ReaderScreenState();
}

class _ReaderScreenState extends State<ReaderScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _controller = ReaderTextController();
  final _focus = FocusNode(debugLabel: 'reader');

  List<BookChapter> _toc = const [];
  BookContent? _content;
  List<ReaderItem> _items = const [];
  int _index = 0;
  int _total = 0;
  bool _loading = true;
  String? _error;

  /// 每次加载章节 +1，让正文视图按新章节重建。
  int _epoch = 0;
  ReaderAnchor _initialAnchor = const ReaderAnchor(0, 0);
  ReaderPrefs _prefs = ReaderPrefs.defaults;
  bool _chrome = false;
  Timer? _anchorSaver;
  Timer? _prefsSaver;

  String get _sid => widget.book.stableId;
  bool get _paged => _prefs.layout == ReaderLayout.paged;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onView);
    ReaderPrefs.load().then((p) {
      if (mounted) setState(() => _prefs = p);
    });
    _init();
  }

  @override
  void dispose() {
    // 关书/退出阅读页时把最后一次读到的位置立刻落盘（防抖还没到点就直接退出）
    _anchorSaver?.cancel();
    if (_content != null) _saveAnchor();
    _prefsSaver?.cancel();
    _controller.removeListener(_onView);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// 正文视图回写页码/位置。
  void _onView() {
    if (!mounted) return;
    setState(() {});
    if (_content == null) return;
    // 页内位置只存在本机：下次打开同一章时回到这一页。滚动模式下事件很密，做 300ms 节流
    _anchorSaver?.cancel();
    _anchorSaver = Timer(const Duration(milliseconds: 300), _saveAnchor);
  }

  void _saveAnchor() {
    final a = _controller.anchor;
    KeyValueStore.setString('reader_anchor_$_sid', jsonEncode({'c': _index, ...a.toJson()}));
  }

  void _setPrefs(ReaderPrefs p) {
    setState(() => _prefs = p);
    _prefsSaver?.cancel();
    _prefsSaver = Timer(const Duration(milliseconds: 400), p.save);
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
      });
      await _load(idx, anchor: await _savedAnchor(idx));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 上次在本机读到的页内位置（只对同一章有效）。
  Future<ReaderAnchor> _savedAnchor(int chapter) async {
    try {
      final raw = await KeyValueStore.getString('reader_anchor_$_sid');
      if (raw == null) return const ReaderAnchor(0, 0);
      final j = jsonDecode(raw) as Map<String, dynamic>;
      if (j['c'] != chapter) return const ReaderAnchor(0, 0);
      return ReaderAnchor.fromJson(j) ?? const ReaderAnchor(0, 0);
    } catch (_) {
      return const ReaderAnchor(0, 0);
    }
  }

  Future<void> _load(int index, {ReaderAnchor? anchor}) async {
    setState(() {
      _content = null;
      _items = const [];
      _loading = true;
      _error = null;
    });
    try {
      final c = await widget.api.content(_sid, index);
      final items = await _buildItems(c);
      if (!mounted) return;
      setState(() {
        _content = c;
        _items = items;
        _index = c.index;
        if (c.total > 0) _total = c.total;
        _loading = false;
        _error = null;
        _initialAnchor = anchor ?? const ReaderAnchor(0, 0);
        _epoch++;
      });
      // 工具栏保持原样：用「下一章」连续翻章时不该每换一章就收起一次
      _controller.reset();
      final total = _total;
      if (total > 0) {
        // 进度上报失败不影响阅读
        widget.api.saveProgress(_sid, chapter: c.index, percent: (c.index + 1) / total);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  /// 章节正文 → 阅读条目。有 blocks 就按 blocks 渲染（文字段 + 插图），
  /// 老版本服务只给 text 时退回纯文字分段。图片先取字节与宽高比，再交给视图排版。
  Future<List<ReaderItem>> _buildItems(BookContent c) async {
    final blocks = c.blocks;
    if (blocks.isEmpty) {
      return [for (final para in readerParagraphs(c.text)) ReaderItem.text(para)];
    }
    final items = <ReaderItem>[];
    for (final b in blocks) {
      if (!b.isImage) {
        for (final para in readerParagraphs(b.text)) {
          items.add(ReaderItem.text(para));
        }
        continue;
      }
      final bytes = await widget.api.asset(_sid, b.src);
      if (bytes == null) continue; // 取不到就跳过这张图，正文照常显示
      final aspect = await readerImageAspect(bytes);
      items.add(ReaderItem.image(bytes, aspect > 0 ? aspect : 4 / 3, alt: b.alt));
    }
    return items;
  }

  // ---- 翻页 ----

  void _next() {
    if (_loading) return;
    if (_controller.atLastPage) {
      if (_index + 1 < _total) _load(_index + 1);
    } else {
      _controller.nextPage();
    }
  }

  void _prev() {
    if (_loading) return;
    if (_controller.atFirstPage) {
      if (_index > 0) _load(_index - 1, anchor: ReaderAnchor.end);
    } else {
      _controller.prevPage();
    }
  }

  void _onTap(ReaderTapZone zone) {
    // 点完正文把焦点收回来，键盘翻页才有效（Web 端点击会落在 DOM 层）
    _focus.requestFocus();
    switch (zone) {
      case ReaderTapZone.left:
        _prev();
      case ReaderTapZone.right:
        _next();
      case ReaderTapZone.center:
        setState(() => _chrome = !_chrome);
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.arrowRight ||
        k == LogicalKeyboardKey.pageDown ||
        k == LogicalKeyboardKey.space) {
      _next();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowLeft || k == LogicalKeyboardKey.pageUp) {
      _prev();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.escape) {
      Navigator.maybePop(context);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---- 界面 ----

  @override
  Widget build(BuildContext context) {
    final dark = _prefs.isDark(context);
    final (bg, fg) = _prefs.theme.colors(dark);
    final topInset = MediaQuery.paddingOf(context).top;
    // 工具栏只盖住页眉留白那一条：再高就会压到正文第一行
    final barHeight = ReaderTypography.bandHeight;
    return Theme(
      data: _readerTheme(dark, bg, fg),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: (dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
          statusBarColor: Colors.transparent,
          systemNavigationBarColor: bg,
          systemNavigationBarIconBrightness: dark ? Brightness.light : Brightness.dark,
        ),
        child: Scaffold(
          key: _scaffoldKey,
          backgroundColor: bg,
          resizeToAvoidBottomInset: false,
          endDrawerEnableOpenDragGesture: false,
          endDrawer: _buildToc(fg),
          body: Focus(
            focusNode: _focus,
            autofocus: true,
            onKeyEvent: _onKey,
            child: Stack(
              children: [
                SafeArea(
                  bottom: false,
                  child: Column(
                    children: [
                      _buildHeaderBand(bg, fg),
                      Expanded(child: _buildBody(bg, fg)),
                      _buildFooterBand(bg, fg),
                    ],
                  ),
                ),
                // 工具栏盖在页眉上面滑入，不改变正文区域大小（否则会重新分页）
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                  top: _chrome ? 0 : -(topInset + barHeight),
                  left: 0,
                  right: 0,
                  height: topInset + barHeight,
                  child: _buildTopBar(bg, fg, barHeight),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  ThemeData _readerTheme(bool dark, Color bg, Color fg) {
    final base = buildChordTheme();
    final line = fg.withValues(alpha: 0.12);
    return base.copyWith(
      brightness: dark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      dividerColor: line,
      colorScheme: base.colorScheme.copyWith(
        brightness: dark ? Brightness.dark : Brightness.light,
        primary: fg,
        onPrimary: bg,
        surface: bg,
        onSurface: fg,
        onSurfaceVariant: fg.withValues(alpha: 0.62),
        outline: fg.withValues(alpha: 0.35),
      ),
      textTheme: base.textTheme.apply(bodyColor: fg, displayColor: fg),
      iconTheme: base.iconTheme.copyWith(color: fg),
      textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: fg)),
      iconButtonTheme: IconButtonThemeData(
          style: IconButton.styleFrom(foregroundColor: fg)),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: SegmentedButton.styleFrom(
          foregroundColor: fg,
          selectedForegroundColor: bg,
          selectedBackgroundColor: fg.withValues(alpha: 0.85),
          side: BorderSide(color: line),
        ),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: fg,
        inactiveTrackColor: line,
        thumbColor: fg,
        overlayColor: fg.withValues(alpha: 0.08),
      ),
    );
  }

  /// 页眉：当前章名居中（Readest 的 sectioninfo，12px 细字）。
  Widget _buildHeaderBand(Color bg, Color fg) {
    final title = _content?.title ?? '';
    return SizedBox(
      height: ReaderTypography.bandHeight,
      child: Align(
        alignment: Alignment.center,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(
            title.isEmpty ? widget.book.title : title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
                fontSize: 12, color: fg.withValues(alpha: 0.62), fontFamilyFallback: bookMetaFallback),
          ),
        ),
      ),
    );
  }

  /// 页脚：页码靠右（Readest 的 progressinfo，12px 极细 + 等宽数字）；
  /// 工具栏呼出后两侧多出上一章/下一章。
  Widget _buildFooterBand(Color bg, Color fg) {
    final labelStyle = TextStyle(
      fontSize: 12,
      height: 1,
      color: fg.withValues(alpha: 0.55),
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final pages = _controller.pageCount;
    final chapterLabel = '第 ${_index + 1} / $_total 章';
    final pageLabel = _paged
        ? (pages > 0
            ? '${_controller.page + 1} / $pages${_controller.layoutComplete ? '' : '+'}'
            : '')
        : chapterLabel;
    String pageLabelText() => _paged && pages > 0
        ? '第 ${_controller.page + 1} 页，共 $pages 页'
        : chapterLabel;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: ReaderTypography.bandHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: _chrome
              ? Row(
                  children: [
                    TextButton.icon(
                      onPressed: _index > 0 && !_loading
                          ? () => _load(_index - 1)
                          : null,
                      icon: const Icon(Icons.chevron_left, size: 18),
                      label: const Text('上一章'),
                    ),
                    Expanded(
                      child: Semantics(
                        container: true,
                        label: pageLabelText(),
                        child: ExcludeSemantics(
                          child: Text(pageLabel, textAlign: TextAlign.center, style: labelStyle),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _index + 1 < _total && !_loading
                          ? () => _load(_index + 1)
                          : null,
                      icon: const Icon(Icons.chevron_right, size: 18),
                      label: const Text('下一章'),
                      iconAlignment: IconAlignment.end,
                    ),
                  ],
                )
              : Align(
                  alignment: Alignment.centerRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Semantics(
                      container: true,
                      label: pageLabelText(),
                      child: ExcludeSemantics(child: Text(pageLabel, style: labelStyle)),
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildTopBar(Color bg, Color fg, double height) {
    final chapterTitle = _content?.title ?? '';
    return Material(
      color: bg,
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: height,
          child: Row(
            children: [
              BackButton(
                color: fg,
                style: IconButton.styleFrom(
                  padding: EdgeInsets.zero,
                  visualDensity: VisualDensity.compact,
                  minimumSize: const Size(36, 36),
                  maximumSize: const Size(36, 36),
                ),
                onPressed: () => Navigator.maybePop(context)),
              const SizedBox(width: 2),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 14,
                            height: 1.25,
                            fontWeight: FontWeight.w600,
                            color: fg,
                            fontFamilyFallback: bookMetaFallback)),
                    Text(
                      chapterTitle.isEmpty
                          ? '第 ${_index + 1} / $_total 章'
                          : '第 ${_index + 1} / $_total 章 · $chapterTitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 10.5,
                          height: 1.3,
                          color: fg.withValues(alpha: 0.62),
                          fontFamilyFallback: bookMetaFallback),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              // 工具栏只有页眉那么高（44px），按钮要压缩到 40 以内才不会溢出
              _barIcon(fg, '目录', Icons.format_list_bulleted,
                  () => _scaffoldKey.currentState?.openEndDrawer()),
              _barIcon(fg, '排版', Icons.text_fields, _openTypography),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  Widget _barIcon(Color fg, String tip, IconData icon, VoidCallback onTap) {
    return IconButton(
      tooltip: tip,
      color: fg,
      iconSize: 20,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 36, height: 36),
      icon: Icon(icon),
      onPressed: onTap,
    );
  }

  Widget _buildBody(Color bg, Color fg) {
    final content = _content;
    if (content != null) {
      if (_items.isEmpty) {
        return const Center(
          child: Text('这一章没有内容', style: TextStyle(color: ChordColors.textMuted)),
        );
      }
      return ReaderTextView(
        key: ValueKey('ch$_epoch'),
        controller: _controller,
        items: _items,
        spec: ReaderTextSpec(
          fontSize: _prefs.fontSize,
          background: bg,
          foreground: fg,
          columnMode: _prefs.columnMode,
          align: _prefs.align,
          pageTurn: _prefs.pageTurn,
          lineHeight: _prefs.lineHeight,
          sideMargin: _prefs.sideMargin,
        ),
        paginated: _paged,
        initialAnchor: _initialAnchor,
        onTap: _onTap,
      );
    }
    if (_loading) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 32),
            child: Text(_error ?? '加载失败',
                textAlign: TextAlign.center,
                style: TextStyle(color: fg.withValues(alpha: 0.62))),
          ),
          const SizedBox(height: 12),
          TextButton(onPressed: _init, child: const Text('重试')),
        ],
      ),
    );
  }

  /// 排版面板：字号 / 明暗 / 底色 / 翻页方式，改动即时生效。
  void _openTypography() {
    final dark = _prefs.isDark(context);
    final (bg, fg) = _prefs.theme.colors(dark);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: bg,
      barrierColor: fg.withValues(alpha: 0.18),
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => Theme(
        data: _readerTheme(dark, bg, fg),
        child: _TypographySheet(
          prefs: _prefs,
          dark: dark,
          onChanged: _setPrefs,
        ),
      ),
    );
  }

  Widget _buildToc(Color fg) {
    return Drawer(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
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
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: fg,
                          fontFamilyFallback: bookMetaFallback)),
                  if (widget.book.author.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(widget.book.author,
                          style: TextStyle(
                              fontSize: 12,
                              color: fg.withValues(alpha: 0.62),
                              fontFamilyFallback: bookMetaFallback)),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text('共 $_total 章',
                        style: TextStyle(fontSize: 11.5, color: fg.withValues(alpha: 0.62))),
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
                  final title = c.title.isEmpty ? '第 ${i + 1} 章' : c.title;
                  return ListTile(
                    dense: true,
                    selected: selected,
                    selectedTileColor: fg.withValues(alpha: 0.08),
                    title: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        color: selected ? fg : fg.withValues(alpha: 0.82),
                        fontFamilyFallback: bookMetaFallback,
                      ),
                    ),
                    trailing: c.chars > 0
                        ? Text('${c.chars}',
                            style: TextStyle(
                                fontSize: 10.5, color: fg.withValues(alpha: 0.5)))
                        : null,
                    onTap: () {
                      Navigator.of(context).pop();
                      if (i == _index) {
                        // 当前章：回到章首
                        _controller.goToAnchor(const ReaderAnchor(0, 0));
                      } else {
                        _load(i);
                      }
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

/// 排版面板。自己持有一份偏好副本：父页面 setState 不会重建已经打开的
/// bottom sheet，点 A-/A+ 后如果只靠传入的 prefs，面板上的数字和滑杆不会跟着动。
class _TypographySheet extends StatefulWidget {
  const _TypographySheet({
    required this.prefs,
    required this.dark,
    required this.onChanged,
  });

  final ReaderPrefs prefs;
  final bool dark;
  final ValueChanged<ReaderPrefs> onChanged;

  @override
  State<_TypographySheet> createState() => _TypographySheetState();
}

class _TypographySheetState extends State<_TypographySheet> {
  late ReaderPrefs prefs = widget.prefs;

  void _change(ReaderPrefs p) {
    setState(() => prefs = p);
    widget.onChanged(p);
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final onChanged = _change;
    final fg = Theme.of(context).colorScheme.onSurface;
    final size = prefs.fontSize;
    return Padding(
      padding: EdgeInsets.fromLTRB(
          20, 0, 20, 24 + MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('排版',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: fg)),
            const SizedBox(height: 20),
            Row(children: [
              Text('字号', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
              const Spacer(),
              Text('${size.round()}',
                  style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            ]),
            Row(
              children: [
                IconButton(
                  tooltip: '字小一点',
                  icon: const Icon(Icons.text_decrease, size: 20),
                  onPressed: size > ReaderTypography.minFontSize
                      ? () => onChanged(prefs.copyWith(fontSize: size - 1))
                      : null,
                ),
                Expanded(
                  child: Slider(
                    value: size,
                    min: ReaderTypography.minFontSize,
                    max: ReaderTypography.maxFontSize,
                    divisions: (ReaderTypography.maxFontSize - ReaderTypography.minFontSize).round(),
                    label: '${size.round()}',
                    onChanged: (v) => onChanged(prefs.copyWith(fontSize: v)),
                  ),
                ),
                IconButton(
                  tooltip: '字大一点',
                  icon: const Icon(Icons.text_increase, size: 20),
                  onPressed: size < ReaderTypography.maxFontSize
                      ? () => onChanged(prefs.copyWith(fontSize: size + 1))
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text('明暗', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<ReaderBrightness>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                      value: ReaderBrightness.auto,
                      label: Text('跟随系统'),
                      icon: Icon(Icons.brightness_auto, size: 18)),
                  ButtonSegment(
                      value: ReaderBrightness.light,
                      label: Text('浅色'),
                      icon: Icon(Icons.light_mode, size: 18)),
                  ButtonSegment(
                      value: ReaderBrightness.dark,
                      label: Text('深色'),
                      icon: Icon(Icons.dark_mode, size: 18)),
                ],
                selected: {prefs.brightness},
                onSelectionChanged: (s) => onChanged(prefs.copyWith(brightness: s.first)),
              ),
            ),
            const SizedBox(height: 20),
            Text('底色', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final t in readerThemes) _Swatch(theme: t, dark: dark, selected: t.id == prefs.theme.id, onTap: () => onChanged(prefs.copyWith(theme: t))),
              ],
            ),
            const SizedBox(height: 20),
            Text('翻页', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<ReaderLayout>(
                showSelectedIcon: false,
                segments: const [
                  ButtonSegment(
                      value: ReaderLayout.paged,
                      label: Text('左右翻页'),
                      icon: Icon(Icons.auto_stories, size: 18)),
                  ButtonSegment(
                      value: ReaderLayout.scroll,
                      label: Text('上下滚动'),
                      icon: Icon(Icons.swap_vert, size: 18)),
                ],
                selected: {prefs.layout},
                onSelectionChanged: (s) => onChanged(prefs.copyWith(layout: s.first)),
              ),
            ),
            // 分栏只在左右翻页时生效（滚动模式永远单栏）
            if (prefs.layout == ReaderLayout.paged) ...[
              const SizedBox(height: 20),
              Text('分栏', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<ReaderColumnMode>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(
                        value: ReaderColumnMode.single,
                        label: Text('单页'),
                        icon: Icon(Icons.crop_portrait, size: 18)),
                    ButtonSegment(
                        value: ReaderColumnMode.double,
                        label: Text('双页'),
                        icon: Icon(Icons.auto_stories_outlined, size: 18)),
                    ButtonSegment(
                        value: ReaderColumnMode.auto,
                        label: Text('自动'),
                        icon: Icon(Icons.fit_screen, size: 18)),
                  ],
                  selected: {prefs.columnMode},
                  onSelectionChanged: (v) => onChanged(prefs.copyWith(columnMode: v.first)),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  prefs.columnMode == ReaderColumnMode.double
                      ? '双页：左右两页并排，像摊开的书；窗口太窄时会退回单页'
                      : prefs.columnMode == ReaderColumnMode.auto
                          ? '自动：窗口够宽（约 1500px 以上）时自动两页并排'
                          : '单页：每屏一栏，行宽最大 720px',
                  style: TextStyle(fontSize: 11, color: fg.withValues(alpha: 0.55)),
                ),
              ),
            ],
            const SizedBox(height: 20),
            Row(children: [
              Text('行距', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
              const Spacer(),
              Text(prefs.lineHeight.toStringAsFixed(1),
                  style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            ]),
            Slider(
              value: prefs.lineHeight,
              min: ReaderTypography.minLineHeight,
              max: ReaderTypography.maxLineHeight,
              divisions: ((ReaderTypography.maxLineHeight - ReaderTypography.minLineHeight) / 0.1).round(),
              label: prefs.lineHeight.toStringAsFixed(1),
              onChanged: (v) => onChanged(prefs.copyWith(
                  lineHeight: (v * 10).roundToDouble() / 10)),
            ),
            const SizedBox(height: 8),
            Text('页边距', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<double>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                      value: ReaderTypography.narrowSideMargin, label: const Text('窄')),
                  ButtonSegment(
                      value: ReaderTypography.sideMargin, label: const Text('标准')),
                  ButtonSegment(
                      value: ReaderTypography.wideSideMargin, label: const Text('宽')),
                ],
                selected: {prefs.sideMargin},
                onSelectionChanged: (v) => onChanged(prefs.copyWith(sideMargin: v.first)),
              ),
            ),
            const SizedBox(height: 20),
            Text('对齐与动画', style: TextStyle(fontSize: 13, color: fg.withValues(alpha: 0.72))),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: SegmentedButton<ReaderAlign>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: ReaderAlign.justify, label: Text('两端对齐')),
                      ButtonSegment(value: ReaderAlign.start, label: Text('左对齐')),
                    ],
                    selected: {prefs.align},
                    onSelectionChanged: (v) => onChanged(prefs.copyWith(align: v.first)),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SegmentedButton<ReaderPageTurn>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: ReaderPageTurn.slide, label: Text('滑动')),
                      ButtonSegment(value: ReaderPageTurn.none, label: Text('无动画')),
                    ],
                    selected: {prefs.pageTurn},
                    onSelectionChanged: (v) => onChanged(prefs.copyWith(pageTurn: v.first)),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.theme,
    required this.dark,
    required this.selected,
    required this.onTap,
  });

  final ReaderTheme theme;
  final bool dark;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (bg, fg) = theme.colors(dark);
    final outline = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.28);
    return Tooltip(
      message: theme.label,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: bg,
            shape: BoxShape.circle,
            border: Border.all(color: selected ? fg : outline, width: selected ? 2.5 : 1),
          ),
          alignment: Alignment.center,
          child: selected ? Icon(Icons.check, size: 18, color: fg) : null,
        ),
      ),
    );
  }
}
