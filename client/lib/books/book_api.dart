import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'book_models.dart';

class BookApiException implements Exception {
  final int status;
  final String message;
  BookApiException(this.status, this.message);
  @override
  String toString() => message;
}

/// 读书服务客户端。所有请求经 Chord 后端反代（/api/books/*），
/// 带 Chord 的登录 token；后端负责换发 talebook-go 认识的 token。
class BookApi {
  final String base;
  final String token;
  final http.Client _http = http.Client();
  final Map<String, Future<Uint8List?>> _coverFutures = {};
  final Map<String, Future<Uint8List?>> _assetFutures = {};

  BookApi({required this.base, required this.token});

  Uri _uri(String path, [Map<String, String>? q]) =>
      Uri.parse('$base/api$path').replace(queryParameters: q);

  Map<String, String> get _headers => {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      };

  dynamic _decode(http.Response resp) {
    final text = utf8.decode(resp.bodyBytes);
    if (resp.statusCode >= 400) {
      var msg = '书库请求失败 (${resp.statusCode})';
      try {
        final map = jsonDecode(text) as Map<String, dynamic>;
        msg = map['error'] as String? ?? msg;
      } catch (_) {}
      throw BookApiException(resp.statusCode, msg);
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  Future<dynamic> _get(String path, {Map<String, String>? q}) async {
    final resp = await _http
        .get(_uri(path, q), headers: _headers)
        .timeout(const Duration(seconds: 30));
    return _decode(resp);
  }

  /// 书库列表 / 搜索。
  Future<List<Book>> books({String query = '', int page = 1, int size = 100}) async {
    final r = (await _get('/books', q: {
      'q': query,
      'page': '$page',
      'size': '$size',
    })) as Map<String, dynamic>;
    final items = (r['items'] as List? ?? const []).cast<Map<String, dynamic>>();
    return items.map(Book.fromJson).toList();
  }

  /// 探测阅读功能是否可用（未配置 / 非服主都会抛异常）。
  Future<bool> ping() async {
    try {
      await books(size: 1);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Book> book(String sid) async {
    final r = (await _get('/books/$sid')) as Map<String, dynamic>;
    return Book.fromJson(Map<String, dynamic>.from(r['book'] as Map));
  }

  Future<List<BookChapter>> chapters(String sid) async {
    final r = (await _get('/books/$sid/chapters')) as Map<String, dynamic>;
    final list = (r['chapters'] as List? ?? const []).cast<Map<String, dynamic>>();
    return list.map(BookChapter.fromJson).toList();
  }

  Future<BookContent> content(String sid, int chapter) async {
    final r = (await _get('/books/$sid/content', q: {'chapter': '$chapter'}))
        as Map<String, dynamic>;
    return BookContent.fromJson(r);
  }

  Future<BookProgress?> progress(String sid) async {
    final r = (await _get('/books/$sid/progress')) as Map<String, dynamic>;
    final p = r['progress'];
    if (p is! Map) return null;
    return BookProgress.fromJson(Map<String, dynamic>.from(p));
  }

  /// 同步阅读进度；失败不抛出（阅读不能被进度上报卡住）。
  Future<void> saveProgress(String sid,
      {required int chapter, required double percent}) async {
    try {
      await _http
          .post(_uri('/books/$sid/progress'),
              headers: _headers,
              body: jsonEncode({
                'chapter': chapter,
                'offset': 0,
                'percent': percent,
                'status': 'reading',
              }))
          .timeout(const Duration(seconds: 15));
    } catch (_) {}
  }

  /// 章节插图字节（EPUB 内的图片；内存缓存，同一章来回翻不会重复下载）。
  /// 只留最近 24 张：一本书几十章的插图全缓存会占上百 MB。
  static const _assetCacheLimit = 24;

  Future<Uint8List?> asset(String sid, String path) {
    final key = '$sid\u0000$path';
    if (!_assetFutures.containsKey(key) && _assetFutures.length >= _assetCacheLimit) {
      _assetFutures.remove(_assetFutures.keys.first);
    }
    return _assetFutures.putIfAbsent(key, () async {
      try {
        final resp = await _http
            .get(_uri('/books/$sid/asset', {'path': path}), headers: _headers)
            .timeout(const Duration(seconds: 30));
        if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
        return resp.bodyBytes;
      } catch (_) {
        return null;
      }
    });
  }

  /// 导入一本书（EPUB/TXT）。成功后返回新书，书库里立刻可用。
  Future<Book> importBook(String filename, Uint8List bytes) async {
    final req = http.MultipartRequest('POST', _uri('/books/import'))
      ..headers['Authorization'] = 'Bearer $token'
      ..files.add(http.MultipartFile.fromBytes('file', bytes, filename: filename));
    final streamed = await _http.send(req).timeout(const Duration(minutes: 3));
    final resp = await http.Response.fromStream(streamed);
    final r = _decode(resp) as Map<String, dynamic>;
    return Book.fromJson(Map<String, dynamic>.from(r['book'] as Map));
  }

  /// 删除一本书（文件 + 索引）。不可撤销。
  Future<void> deleteBook(String sid) async {
    final resp = await _http
        .delete(_uri('/books/$sid'), headers: _headers)
        .timeout(const Duration(seconds: 30));
    _decode(resp);
  }

  /// 重新扫描书库目录（手动放书进去后不用重启服务），返回书的总数。
  Future<int> rescan() async {
    final resp = await _http
        .post(_uri('/books/rescan'), headers: _headers)
        .timeout(const Duration(seconds: 60));
    final r = _decode(resp) as Map<String, dynamic>;
    return (r['total'] as num?)?.toInt() ?? 0;
  }

  /// 封面字节（内存缓存；返回 null 表示没有封面/拉取失败）。
  Future<Uint8List?> cover(String sid) {
    return _coverFutures.putIfAbsent(sid, () async {
      try {
        final resp = await _http
            .get(_uri('/books/$sid/cover'), headers: _headers)
            .timeout(const Duration(seconds: 20));
        if (resp.statusCode != 200 || resp.bodyBytes.isEmpty) return null;
        return resp.bodyBytes;
      } catch (_) {
        return null;
      }
    });
  }
}
