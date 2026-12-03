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

class BookContent {
  final int index;
  final String title;
  final String text;
  final int prev;
  final int next;
  final int total;

  const BookContent({
    required this.index,
    required this.title,
    required this.text,
    required this.prev,
    required this.next,
    required this.total,
  });

  factory BookContent.fromJson(Map<String, dynamic> j) => BookContent(
        index: j['chapter'] as int? ?? 0,
        title: (j['title'] as String?)?.trim() ?? '',
        text: j['text'] as String? ?? '',
        prev: j['prev'] as int? ?? -1,
        next: j['next'] as int? ?? -1,
        total: j['total'] as int? ?? 0,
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
