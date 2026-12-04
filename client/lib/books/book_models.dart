/// 读书服务（talebook-go `/v1`）的数据模型。
library;

class Book {
  final int id;
  final String stableId;
  final String title;
  final String author;
  final String format;
  final int chapterCount;
  final bool readable;

  const Book({
    required this.id,
    required this.stableId,
    required this.title,
    required this.author,
    required this.format,
    required this.chapterCount,
    required this.readable,
  });

  factory Book.fromJson(Map<String, dynamic> j) {
    final t = (j['title'] as String?)?.trim() ?? '';
    return Book(
      id: j['id'] as int? ?? 0,
      stableId: j['stable_id'] as String? ?? '',
      title: t.isEmpty ? '（未命名）' : t,
      author: (j['author'] as String?)?.trim() ?? '',
      format: j['format'] as String? ?? '',
      chapterCount: j['chapter_count'] as int? ?? 0,
      readable: j['readable'] as bool? ?? false,
    );
  }
}

class BookChapter {
  final int index;
  final String title;
  final int chars;

  const BookChapter({required this.index, required this.title, required this.chars});

  factory BookChapter.fromJson(Map<String, dynamic> j) => BookChapter(
        index: j['index'] as int? ?? 0,
        title: (j['title'] as String?)?.trim() ?? '',
        chars: j['chars'] as int? ?? 0,
      );
}

/// 章节里的一小块内容：文字段或插图。talebook-go 的 content 接口现在会返回 blocks，
/// 老版本只返回 text，客户端按 blocks 优先、text 兜底。
class BookBlock {
  final String type;
  final String text;
  final String src;
  final String alt;

  const BookBlock({required this.type, this.text = '', this.src = '', this.alt = ''});

  bool get isImage => type == 'image';

  factory BookBlock.fromJson(Map<String, dynamic> j) => BookBlock(
        type: j['type'] as String? ?? 'text',
        text: j['text'] as String? ?? '',
        src: j['src'] as String? ?? '',
        alt: j['alt'] as String? ?? '',
      );
}

class BookContent {
  final int index;
  final String title;
  final String text;
  final int prev;
  final int next;
  final int total;
  final List<BookBlock> blocks;

  const BookContent({
    required this.index,
    required this.title,
    required this.text,
    required this.prev,
    required this.next,
    required this.total,
    this.blocks = const [],
  });

  factory BookContent.fromJson(Map<String, dynamic> j) => BookContent(
        index: j['chapter'] as int? ?? 0,
        title: (j['title'] as String?)?.trim() ?? '',
        text: j['text'] as String? ?? '',
        prev: j['prev'] as int? ?? -1,
        next: j['next'] as int? ?? -1,
        total: j['total'] as int? ?? 0,
        blocks: (j['blocks'] as List? ?? const [])
            .whereType<Map>()
            .map((e) => BookBlock.fromJson(Map<String, dynamic>.from(e)))
            .toList(),
      );
}

class BookProgress {
  final int chapter;
  final int offset;
  final double percent;
  final String status;

  const BookProgress({
    required this.chapter,
    required this.offset,
    required this.percent,
    required this.status,
  });

  factory BookProgress.fromJson(Map<String, dynamic> j) => BookProgress(
        chapter: j['chapter'] as int? ?? 0,
        offset: j['offset'] as int? ?? 0,
        percent: (j['percent'] as num?)?.toDouble() ?? 0,
        status: j['status'] as String? ?? 'reading',
      );
}
