import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/app_state.dart';
import 'book_api.dart';

/// 读书服务客户端（随 base/token 重建）。token 为空时返回 null。
final bookApiProvider = Provider<BookApi?>((ref) {
  final api = ref.watch(apiProvider);
  final token = api?.token;
  if (api == null || token == null || token.isEmpty) return null;
  return BookApi(base: api.base, token: token);
});

/// 当前用户能否使用阅读功能（后端未配置或非服主 → false，图标不显示）。
final booksAvailableProvider = FutureProvider<bool>((ref) async {
  final api = ref.watch(bookApiProvider);
  if (api == null) return false;
  return api.ping();
});
