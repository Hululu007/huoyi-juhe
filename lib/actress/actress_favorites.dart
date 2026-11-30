import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_adapter_models.dart' show Drama;

/// 演员库普通收藏（2026-11-30 游戏整套删除后恢复）：用户在作品
/// 卡上点星标收藏什么，收藏页签就显什么。快照落
/// SharedPreferences（键 actress_favorite_works_v1），只存卡片与
/// 点播所需的字段；与已删除的游戏掉落收藏（actress_drop_* 键）
/// 无关，那套键留置不读。
class ActressFavorites extends ChangeNotifier {
  ActressFavorites._();

  static final ActressFavorites instance = ActressFavorites._();

  static const String storageKey = 'actress_favorite_works_v1';

  final List<Drama> _works = <Drama>[];
  bool _loaded = false;

  /// 已收藏作品（最新收藏在前）。
  List<Drama> get works => List<Drama>.unmodifiable(_works);

  bool isFavorite(String dramaId) =>
      dramaId.isNotEmpty && _works.any((work) => work.id == dramaId);

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _works
        ..clear()
        ..addAll([
          for (final entry in decoded)
            if (entry is Map<String, dynamic>) _dramaFromJson(entry),
        ]);
      notifyListeners();
    } catch (_) {
      // 收藏读不出来就当没有收藏，不挡演员库打开。
    }
  }

  /// 星标切换：已收藏则取消，未收藏则收进（置顶）。
  Future<void> toggle(Drama drama) async {
    if (drama.id.isEmpty) return;
    if (isFavorite(drama.id)) {
      _works.removeWhere((work) => work.id == drama.id);
    } else {
      _works.insert(0, drama);
    }
    notifyListeners();
    await _persist();
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        storageKey,
        jsonEncode([for (final work in _works) _dramaToJson(work)]),
      );
    } catch (_) {
      // 落盘失败只影响下次打开的收藏列表，本次内存态照常。
    }
  }

  static Map<String, dynamic> _dramaToJson(Drama drama) => <String, dynamic>{
    'id': drama.id,
    'source': drama.source,
    'sourceId': drama.sourceId,
    'title': drama.title,
    'cover': drama.cover,
    'onlineDate': drama.onlineDate,
    'category': drama.category,
    'tags': drama.tags,
    'kind': drama.kind,
    'folderId': drama.folderId,
    'episodes': drama.episodes,
  };

  static Drama _dramaFromJson(Map<String, dynamic> json) => Drama(
    id: json['id'] as String? ?? '',
    source: json['source'] as String? ?? '',
    sourceId: json['sourceId'] as String? ?? '',
    title: json['title'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    onlineDate: json['onlineDate'] as String? ?? '',
    category: json['category'] as String? ?? '',
    tags: <String>[
      for (final tag in (json['tags'] as List?) ?? const [])
        if (tag is String) tag,
    ],
    kind: json['kind'] as String? ?? 'video',
    folderId: json['folderId'] as String? ?? '',
    episodes: (json['episodes'] as num?)?.toInt() ?? 0,
  );
}
