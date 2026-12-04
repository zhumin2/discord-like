// Web 端阅读正文：DOM 文本层 + CSS 多栏分页。
//
// 为什么不用 Flutter 文本：内置 NotoSansSC 是 GB2312 子集，繁体/生僻字缺失时
// CanvasKit 会去 fonts.gstatic.com 拉兜底字体（国内不可达）；而且 Flutter Web
// 只能解析 TTF，没法用 woff2 的 unicode-range 分片按需加载。DOM 层两个问题都没：
// 字体由 web/fonts/reader/reader.css 声明，浏览器只下载当前章节用到的分片，
// 还自带选择/复制。
//
// 分页做法与 Readest/foliate 一样：外层裁切，里层定高 + column-fill:auto 的多栏，
// 多出来的栏横向溢出，翻页就是整体平移一屏的宽度。
// ignore_for_file: avoid_web_libraries_in_flutter
import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:web/web.dart' as web;

import 'reader_style.dart';
import 'reader_text_core.dart';

class ReaderTextView extends StatefulWidget {
  const ReaderTextView({
    super.key,
    required this.controller,
    required this.items,
    required this.spec,
    required this.paginated,
    this.initialAnchor,
    this.onTap,
  });

  final ReaderTextController controller;
  final List<ReaderItem> items;
  final ReaderTextSpec spec;

  /// true：分页翻页；false：上下滚动。
  final bool paginated;

  /// 首次排版后要回到的位置；null 表示从头开始。
  final ReaderAnchor? initialAnchor;
  final ValueChanged<ReaderTapZone>? onTap;

  @override
  State<ReaderTextView> createState() => _ReaderTextViewState();
}

class _ReaderTextViewState extends State<ReaderTextView>
    implements ReaderTextDriver {
  static const _viewType = 'chord-reader-text';
  static const _turnMs = 220;

  // platformViewRegistry 的工厂只能注册一次，所以整个应用共用同一棵 DOM，
  // 每次进阅读页只是把它重新挂上去、换内容。
  static web.HTMLDivElement? _outer;
  static web.HTMLDivElement? _stage;
  static web.HTMLDivElement? _scroller;
  static web.HTMLDivElement? _inner;
  static bool _registered = false;
  static bool _assetsLinked = false;

  // 取消 DOM 事件监听的回调
  final _listeners = <void Function()>[];
  late final JSFunction _fontListener;
  ReaderColumns _cols = const ReaderColumns(1, 1, 0);
  int _columns = 1;
  int _page = 0;
  int _pages = 1;
  int _job = 0;
  double? _lastWidth;

  int? _reportRaf;
  DateTime _lastWheel = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _recheck;

  /// 还没落定的目标位置（重开书回到原页、改字号后保持当前页）。
  /// 字体分片是异步加载的，首屏可能按回退字体排一次，之后字体到位还要重排；
  /// 在用户自己翻页/滚动之前一直往这个位置上落，避免回到第 1 页。
  ReaderAnchor? _pendingAnchor;

  /// 程序自己的 scrollTo 引起的 scroll 事件，不算用户滚动。
  bool _programmaticScroll = false;
  double _downX = 0;
  double _downY = 0;
  int _downAt = 0;
  bool _tap = false;

  ReaderTextController get _c => widget.controller;
  web.HTMLDivElement get _scrollerEl => _scroller!;
  web.HTMLDivElement get _innerEl => _inner!;

  @override
  void initState() {
    super.initState();
    attachReaderTextDriver(widget.controller, this);
    // 每批字体分片到位后行宽会变（西文），重新落到当前页首
    _fontListener = ((web.Event _) => _afterLayout(keep: true)).toJS;
    web.document.fonts.addEventListener('loadingdone', _fontListener);
    _ensureDom();
    _fill(widget.items);
    _afterLayout(keep: widget.initialAnchor != null, anchor: widget.initialAnchor);
  }

  @override
  void didUpdateWidget(covariant ReaderTextView old) {
    super.didUpdateWidget(old);
    if (!identical(old.controller, widget.controller)) {
      detachReaderTextDriver(old.controller, this);
      attachReaderTextDriver(widget.controller, this);
    }
    final newContent = !identical(old.items, widget.items);
    final jump = widget.initialAnchor != old.initialAnchor;
    if (newContent) _fill(widget.items);
    if (newContent || jump) {
      // 换章 / 明确要求跳转：以传入的位置为准
      _afterLayout(keep: true, anchor: widget.initialAnchor);
    } else if (old.spec.fontSize != widget.spec.fontSize ||
        old.spec.lineHeight != widget.spec.lineHeight ||
        old.spec.align != widget.spec.align ||
        old.spec.columnMode != widget.spec.columnMode ||
        old.spec.sideMargin != widget.spec.sideMargin ||
        old.paginated != widget.paginated ||
        old.spec.foreground != widget.spec.foreground) {
      // 改字号/换主题/切换翻页方式：保持当前页。这里不能显式传 _currentAnchor()——
      // 若上一次定位还没落定，读到的会是第 0 页，反而把目标锚点冲掉
      _afterLayout(keep: true);
    }
  }

  @override
  void dispose() {
    _job++;
    _recheck?.cancel();
    detachReaderTextDriver(widget.controller, this);
    web.document.fonts.removeEventListener('loadingdone', _fontListener);
    for (final off in _listeners) {
      off();
    }
    _listeners.clear();
    super.dispose();
  }

  // ---- DOM ----

  void _ensureDom() {
    if (_outer != null) return;
    web.HTMLDivElement div(String id, String css) {
      final d = web.document.createElement('div') as web.HTMLDivElement;
      d.id = id;
      d.style.cssText = css;
      return d;
    }

    final outer = div(
        'chord-reader-text',
        'position:relative;width:100%;height:100%;overflow:hidden;box-sizing:border-box;'
        'user-select:text;-webkit-user-select:text;touch-action:manipulation;outline:none;'
        'font-family:Bitter,ChordKai,"Noto Serif SC","Noto Serif CJK SC","Source Han Serif SC",'
        '"Songti SC","STSong","SimSun",serif;');
    outer.tabIndex = -1;
    final stage = div('chord-reader-stage', 'position:relative;width:100%;height:100%;');
    final scroller = div(
        'chord-reader-scroller',
        'position:relative;height:100%;margin:0 auto;overflow:hidden;scroll-behavior:smooth;');
    final inner = div(
        'chord-reader-columns',
        'text-align:justify;hyphens:auto;-webkit-hyphens:auto;orphans:2;widows:2;'
        'overflow-wrap:break-word;');
    scroller.append(inner);
    stage.append(scroller);
    outer.append(stage);
    _outer = outer;
    _stage = stage;
    _scroller = scroller;
    _inner = inner;
    if (!_registered) {
      ui_web.platformViewRegistry.registerViewFactory(_viewType, (int viewId) => outer);
      _registered = true;
    }
    if (!_assetsLinked) {
      _assetsLinked = true;
      final link = web.document.createElement('link') as web.HTMLLinkElement;
      link.rel = 'stylesheet';
      link.type = 'text/css';
      link.href = Uri.base.resolve('fonts/reader/reader.css').toString();
      web.document.head?.append(link);
      final style = web.document.createElement('style') as web.HTMLStyleElement;
      style.textContent =
          '#chord-reader-columns p{margin:0 0 1em;text-indent:2em;}#chord-reader-columns p:last-child{margin-bottom:0;}';
      web.document.head?.append(style);
    }
  }

  /// 按文件头判断图片 MIME（后端只放行图片，这里只需区分常见几种）。
  static String _imageMime(List<int> b) {
    bool starts(List<int> sig, [int off = 0]) {
      if (b.length < off + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[off + i] != sig[i]) return false;
      }
      return true;
    }

    if (starts(const [0xFF, 0xD8, 0xFF])) return 'image/jpeg';
    if (starts(const [0x89, 0x50, 0x4E, 0x47])) return 'image/png';
    if (starts(const [0x47, 0x49, 0x46, 0x38])) return 'image/gif';
    if (starts(const [0x52, 0x49, 0x46, 0x46]) && starts(const [0x57, 0x45, 0x42, 0x50], 8)) {
      return 'image/webp';
    }
    if (starts(const [0x42, 0x4D])) return 'image/bmp';
    return 'image/jpeg';
  }

  void _fill(List<ReaderItem> items) {
    final frag = web.document.createDocumentFragment();
    for (var i = 0; i < items.length; i++) {
      final item = items[i];
      if (item.isImage) {
        final img = web.document.createElement('img') as web.HTMLImageElement;
        img.alt = item.alt;
        img.setAttribute('data-p', '$i');
        img.setAttribute('loading', 'eager');
        img.style.cssText = 'display:block;margin:0 auto 1em;max-width:100%;'
            'max-height:var(--reader-img-max-h,70%);width:auto;height:auto;'
            'object-fit:contain;break-inside:avoid;page-break-inside:avoid;';
        // 用 data URL：<img> 带不了 Authorization 头，图片字节已经用 token 取好了。
        // （比 blob URL 简单，换章时随 DOM 一起释放，不用 revoke）
        img.src = 'data:${_imageMime(item.image!)};base64,'
            '${base64Encode(item.image!)}';
        frag.append(img);
        continue;
      }
      final p = web.document.createElement('p') as web.HTMLParagraphElement;
      // textContent 是纯文本赋值，书籍内容不会被当成 HTML 执行
      p.textContent = item.text;
      p.setAttribute('data-p', '$i');
      frag.append(p);
    }
    _innerEl.replaceChildren(frag);
  }

  void _on(web.Element el, String type, void Function(web.Event e) handler,
      {bool passive = true}) {
    final cb = ((web.Event e) => handler(e)).toJS;
    final options = web.AddEventListenerOptions(passive: passive);
    el.addEventListener(type, cb, options);
    _listeners.add(() => el.removeEventListener(type, cb));
  }

  void _listen() {
    if (_listeners.isNotEmpty) return;
    final el = _outer!;
    _on(el, 'pointerdown', (e) {
      final p = e as web.PointerEvent;
      _downX = p.clientX.toDouble();
      _downY = p.clientY.toDouble();
      _downAt = DateTime.now().millisecondsSinceEpoch;
      _tap = false;
    });
    _on(el, 'pointerup', (e) {
      final p = e as web.PointerEvent;
      // 长按是在选字
      if (DateTime.now().millisecondsSinceEpoch - _downAt > 500) return;
      final dx = p.clientX.toDouble() - _downX;
      final dy = p.clientY.toDouble() - _downY;
      final sel = web.window.getSelection();
      if (sel != null && !sel.isCollapsed) return; // 拖动选了字
      if (dx.abs() > 40 && dx.abs() > dy.abs() * 2) {
        // 横向划动：翻页
        dx < 0 ? nextPage() : prevPage();
        return;
      }
      _tap = dx.abs() < 12 && dy.abs() < 12;
    });
    _on(el, 'click', (e) {
      if (!_tap) return;
      _tap = false;
      final r = el.getBoundingClientRect();
      final dx = (e as web.MouseEvent).clientX - r.left;
      widget.onTap?.call(dx < r.width / 3
          ? ReaderTapZone.left
          : dx > r.width * 2 / 3
              ? ReaderTapZone.right
              : ReaderTapZone.center);
    });
    _on(_scrollerEl, 'scroll', (_) {
      if (!_programmaticScroll && !widget.paginated) _pendingAnchor = null;
      _reportSoon();
    });
    _on(el, 'wheel', (e) {
      final we = e as web.WheelEvent;
      // 拦下 Flutter 文档层的 preventDefault，翻页/滚动都由这里接管
      we.preventDefault();
      final now = DateTime.now();
      if (now.difference(_lastWheel).inMilliseconds < 200) return;
      _lastWheel = now;
      if (widget.paginated) {
        if (we.deltaY > 0) {
          nextPage();
        } else if (we.deltaY < 0) {
          prevPage();
        }
      } else {
        _scrollerEl.scrollTop = _scrollerEl.scrollTop + we.deltaY;
      }
    }, passive: false);
  }

  // ---- 版式 ----

  /// 等平台视图挂到页面上、拿到尺寸之后再排版定位。[anchor] 为要保住/回到的位置。
  ///
  /// HtmlElementView 挂载后的头几帧 clientWidth 仍是 0（Flutter 还没摆放平台视图），
  /// 此时排版会把栏宽/栏高算成 0、整章挤成一根栏；所以拿到非零尺寸之前一直用
  /// requestAnimationFrame 重试。
  ///
  /// 注意不能依赖 post-frame 回调做重试：阅读页静止时 Flutter 不再产帧，
  /// post-frame 回调就永远不会执行（表现为正文没有版式、像纯文本）。
  void _afterLayout({required bool keep, ReaderAnchor? anchor}) {
    // 明确给了目标位置就记下来：Web 字体分片是异步加载的，首屏排版时字体可能
    // 还没激活、栏数会变；只要目标位置还没落定，后面每次重排都继续往它上面落。
    if (anchor != null) _pendingAnchor = anchor;
    final job = ++_job;
    var tries = 0;

    void run() {
      if (!mounted || job != _job) return;
      final stage = _stage;
      final sized = stage != null && stage.clientWidth > 0 && stage.clientHeight > 0;
      if (!sized) {
        if (++tries < 180) {
          web.window.requestAnimationFrame(((JSNumber _) => run()).toJS);
        }
        return;
      }
      _listen();
      _apply();
      final target = _pendingAnchor ?? (keep ? _currentAnchor() : null);
      _settle(target);
    }

    // 第一帧等平台视图挂上，之后直接用 rAF 链重试（不经过帧调度）
    WidgetsBinding.instance.addPostFrameCallback((_) => run());
    SchedulerBinding.instance.scheduleFrame();
  }

  void _apply() {
    final s = widget.spec;
    _outer!.style
      ..setProperty('background', _hex(s.background))
      ..setProperty('color', _hex(s.foreground))
      ..setProperty('padding', '0 ${s.sideMargin}px');
    final scroller = _scrollerEl;
    final inner = _innerEl;
    inner.style
      ..setProperty('font-size', '${s.fontSize}px')
      ..setProperty('line-height', '${s.lineHeight}');
    if (widget.paginated) {
      final cols = ReaderColumns.of(_stage!.clientWidth.toDouble(), mode: s.columnMode);
      _cols = cols;
      // 关键：容器必须有确定高度，column-fill:auto 才会把一栏排满后往右边长出
      // 下一栏（横向溢出）。高度留 auto 的话所有文字挤在一根超长栏里，不出页。
      final height = _stage!.clientHeight;
      inner.style.setProperty('--reader-img-max-h', '${(height * 0.85).round()}px');
      inner.style
        ..setProperty('text-align', s.align == ReaderAlign.start ? 'start' : 'justify')
        ..setProperty('column-count', '${cols.count}')
        ..setProperty('column-width', 'auto')
        ..setProperty('column-fill', 'auto')
        ..setProperty('column-gap', '${cols.gap}px')
        ..setProperty('width', '100%')
        ..setProperty('height', '${height}px')
        ..setProperty('margin', '0');
      scroller.style
        ..setProperty('width', '${cols.pageWidth}px')
        ..setProperty('overflow', 'hidden');
    } else {
      inner.style
        ..setProperty('column-count', 'initial')
        ..setProperty('column-width', 'initial')
        ..setProperty('column-fill', 'initial')
        ..setProperty('height', 'auto');
      scroller.style
        ..setProperty('width', 'min(${ReaderTypography.maxColumnWidth}px, 100%)')
        ..setProperty('overflow-y', 'auto')
        ..setProperty('overflow-x', 'hidden');
    }
  }

  /// 按当前样式数清楚一共几页，再落到 [a] 所在的页。
  void _settle(ReaderAnchor? a) {
    if (!widget.paginated) {
      _page = 0;
      _pages = 1;
      if (a != null) _scrollToAnchor(a);
      _report();
      return;
    }
    final n = _cols.count;
    final inner = _innerEl;
    // scrollWidth 会跟着平移变短，必须在未平移时量；末尾可能多出一个栏距，用 round 吸收
    inner.style.transition = 'none';
    inner.style.transform = 'translateX(0px)';
    _columns = math.max(n, (( _scrollerEl.scrollWidth + _cols.gap) / _cols.step).round());
    _pages = math.max(1, (_columns / n).ceil());
    var page = _page.clamp(0, _pages - 1);
    if (a != null) page = _columnOfAnchor(a) ~/ n;
    if (a != null) _scheduleRecheck();

    _moveTo(page, animate: false);
    _report();
  }

  /// 定位完成后再补一次重排：打开阅读页的路由动画期间平台视图坐标会漂移，
  /// 用当时量到的坐标定位可能差一栏；动画结束（约 300ms）后按同一目标再对一次。
  void _scheduleRecheck() {
    _recheck?.cancel();
    _recheck = Timer(const Duration(milliseconds: 360), () {
      if (mounted && _pendingAnchor != null) _afterLayout(keep: true);
    });
  }

  void _moveTo(int page, {required bool animate}) {
    _page = page.clamp(0, _pages - 1);
    final inner = _innerEl;
    inner.style.transition =
        (animate && widget.spec.pageTurn == ReaderPageTurn.slide)
            ? 'transform ${_turnMs}ms ease-out'
            : 'none';
    inner.style.transform = 'translateX(${-_page * _cols.pageWidth}px)';
    if (!animate) {
      // 强制提交一次，之后的过渡才不会把这次跳转也做成动画
      inner.offsetHeight;
    }
  }

  // ---- 位置锚点：全部用相对坐标，不受当前平移影响 ----

  web.HTMLParagraphElement? _paraAt(int i) =>
      _innerEl.children.item(i) as web.HTMLParagraphElement?;

  /// 段落最后一个片段的矩形（段落跨栏时会有多个片段）。
  web.DOMRect? _lastRect(int i) {
    final rects = _paraAt(i)?.getClientRects();
    if (rects == null || rects.length == 0) return null;
    return rects.item(rects.length - 1);
  }

  /// 文本中 [offset] 处那个字符的矩形（取一个字符宽，折叠的 Range 在 Firefox 里
  /// 量出来是 0×0）。[offset] 超出末尾或没渲染时返回的矩形宽高为 0。
  web.DOMRect? _caretRect(web.Node node, int offset) {
    final range = web.document.createRange();
    try {
      range.setStart(node, offset);
      range.setEnd(node, math.min(offset + 1, node.textContent?.length ?? offset));
      final rects = range.getClientRects();
      return rects.length > 0 ? rects.item(0) : range.getBoundingClientRect();
    } catch (_) {
      return null;
    }
  }

  /// 回退到行首：同一行上更靠前的字符 top 相同。
  int _lineStart(web.Node node, int at, double? top) {
    while (at > 0) {
      final prev = _caretRect(node, at - 1);
      if (top == null || prev == null || prev.top != top) break;
      at--;
    }
    return at;
  }

  /// 第 [c] 栏栏首的位置。
  ReaderAnchor _anchorAtColumn(int c) {
    final inner = _innerEl;
    final count = inner.children.length;
    if (count == 0) return const ReaderAnchor(0, 0);
    final x = inner.getBoundingClientRect().left + c * _cols.step + 1;
    // 二分找第一个有内容落在 x 右侧的段落（内容只会从左往右排）
    var lo = 0, hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      final r = _lastRect(mid);
      if (r != null && r.right > x) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final p = _paraAt(lo);
    final node = p?.firstChild;
    if (p == null || node == null) return const ReaderAnchor(0, 0);
    final rects = p.getClientRects();
    if (rects.length == 0 || rects.item(0)!.left >= x - 1) return ReaderAnchor(lo, 0);
    // 这一段从前面的栏延续过来：找它在本栏里的第一行
    final len = node.textContent?.length ?? 0;
    var a = 0, b = len;
    while (a < b) {
      final m = (a + b) >> 1;
      final r = _caretRect(node, m);
      if (r != null && r.left >= x - 1) {
        b = m;
      } else {
        a = m + 1;
      }
    }
    return ReaderAnchor(lo, _lineStart(node, a, _caretRect(node, a)?.top));
  }

  int _columnOfAnchor(ReaderAnchor a) {
    final inner = _innerEl;
    final count = inner.children.length;
    if (a.isEnd || count == 0) return _columns - 1;
    final p = _paraAt(math.min(a.para, count - 1));
    final node = p?.firstChild;
    if (p == null || node == null) return 0;
    final r = _caretRect(node, a.offset.clamp(0, node.textContent?.length ?? 0));
    if (r == null || (r.width == 0 && r.height == 0)) return 0;
    // 容差取半个汉字宽：打开阅读页时路由还在滑动，平台视图的绝对坐标会整体偏
    // 十几像素；没有容差时恰好落在栏边界前的锚点会被判到上一栏（回到第 1 页）
    const tolerance = 16.0;
    final col =
        ((r.left - inner.getBoundingClientRect().left + tolerance) / _cols.step).floor();
    return col.clamp(0, _columns - 1);
  }

  /// 滚动模式下可视区域顶部第一行的位置。
  ReaderAnchor _anchorAtTop() {
    final count = _innerEl.children.length;
    if (count == 0) return const ReaderAnchor(0, 0);
    final top = _scrollerEl.getBoundingClientRect().top + 1;
    var lo = 0, hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      final r = _lastRect(mid);
      if (r != null && r.bottom > top) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final p = _paraAt(lo);
    final node = p?.firstChild;
    if (p == null || node == null) return const ReaderAnchor(0, 0);
    final rects = p.getClientRects();
    if (rects.length == 0 || rects.item(0)!.top >= top - 1) return ReaderAnchor(lo, 0);
    final len = node.textContent?.length ?? 0;
    var at = 0;
    while (at < len) {
      final r = _caretRect(node, at);
      if (r != null && r.top >= top - 1) break;
      at++;
    }
    return ReaderAnchor(lo, _lineStart(node, at, _caretRect(node, at)?.top));
  }

  void _scrollToAnchor(ReaderAnchor a) {
    final scroller = _scrollerEl;
    final p = _paraAt(math.min(a.para, _innerEl.children.length - 1));
    final node = p?.firstChild;
    if (p == null || node == null) return;
    final caret = _caretRect(node, a.offset.clamp(0, node.textContent?.length ?? 0));
    final rendered = caret != null && (caret.width > 0 || caret.height > 0);
    final top = rendered ? caret.top : p.getBoundingClientRect().top;
    final target =
        top - scroller.getBoundingClientRect().top + scroller.scrollTop;
    scroller.style.scrollBehavior = 'auto';
    _programmaticScroll = true;
    scroller.scrollTop = math.max(0.0, target);
    web.window.requestAnimationFrame(((JSNumber _) {
      _programmaticScroll = false;
    }).toJS);
    scroller.offsetHeight;
    scroller.style.scrollBehavior = 'smooth';
  }

  ReaderAnchor? _currentAnchor() =>
      widget.paginated ? _anchorAtColumn(_page * _cols.count) : _anchorAtTop();

  // ---- 回写 ----

  bool _atBottom() {
    final sc = _scrollerEl;
    return sc.scrollHeight - sc.scrollTop - sc.clientHeight < 2;
  }

  void _reportSoon() {
    if (_reportRaf != null) return;
    _reportRaf = web.window.requestAnimationFrame(((JSNumber _) {
      _reportRaf = null;
      _report();
    }).toJS);
  }

  void _report() {
    if (!mounted) return;
    _c.report(
      page: _page,
      pageCount: _pages,
      complete: widget.paginated || _atBottom(),
      anchor: _currentAnchor() ?? const ReaderAnchor(0, 0),
    );
  }

  // ---- ReaderTextDriver ----

  @override
  void nextPage() {
    _pendingAnchor = null;
    if (!widget.paginated) {
      _scrollBy(1);
      return;
    }
    if (_page < _pages - 1) _moveTo(_page + 1, animate: true);
    _report();
  }

  @override
  void prevPage() {
    _pendingAnchor = null;
    if (!widget.paginated) {
      _scrollBy(-1);
      return;
    }
    if (_page > 0) _moveTo(_page - 1, animate: true);
    _report();
  }

  void _scrollBy(int direction) {
    final sc = _scrollerEl;
    final pitch = widget.spec.fontSize * widget.spec.lineHeight;
    final step = math.max(40.0, sc.clientHeight.toDouble() - 2.4 * pitch);
    sc.scrollTop = sc.scrollTop + direction * step;
  }

  @override
  void goToAnchor(ReaderAnchor anchor) {
    _pendingAnchor = anchor;
    if (widget.paginated) {
      _moveTo(_columnOfAnchor(anchor) ~/ _cols.count, animate: true);
    } else {
      _scrollToAnchor(anchor);
    }
    _report();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // 窗口大小变了（字号/主题等参数没变，不会走 didUpdateWidget）。
        // 不传显式锚点：首帧时还没定位完，读到的「当前位置」会是第 0 页
        if (_lastWidth != null && constraints.maxWidth != _lastWidth) {
          _lastWidth = constraints.maxWidth;
          _afterLayout(keep: true);
        } else {
          _lastWidth = constraints.maxWidth;
        }
        return HtmlElementView(viewType: _viewType);
      },
    );
  }
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
