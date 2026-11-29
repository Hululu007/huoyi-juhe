import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'actress_models.dart' show canonicalAvCodeKey;

/// 跨站搜线线路缓存（2026-11-29 对齐火蚁移植，用户在火蚁侧
/// 定版「查找线路播放成功要自动保存、下次打开无需重找」）：
///
/// 存储口径（与火蚁 ActressLineCache 同）：
/// - 独立小存储（SharedPreferences 一个键的 JSON），**不写
///   进导入的合并库本体**——用户重导库不会把缓存冲掉，删库
///   也不连带删缓存；
/// - 按番号正番号规范键（[canonicalAvCodeKey]）存，一部作品多源各存
///   一份（按来源 id 一源一份、后成功覆盖先成功）；正番号条目
///   键值与旧口径相同照常命中，早先以带前缀番号存入的条目键
///   对不上自然孤儿化，下次播成按新键重存，无害不迁移；
/// - 读取按「上次成功时间」倒序：上次成功的那家排第一；
/// - 容量封顶（作品数 / 每作品线路数都有上限，作品按最近
///   使用淘汰），不许无限长；
/// - 全部操作吞错：缓存读不到/写不进只当没有缓存，绝不挡
///   详情页与播放。
///
/// 与火蚁的形状差异（凡人详情链的形状决定，不是口径分
/// 叉）：火蚁候选详情是多集 DramaDetail，缓存按集整份存、
/// 每线集数封顶 30；凡人详情页的线路是单地址目标（url +
/// 请求头，见 ActressPlayTarget），一部作品一个来源就一
/// 条地址，没有「集」这一层，故无线内集数封顶。

/// 缓存里的一条线路：一个来源在一部作品上搜到并真播成
/// 功过的一条地址（地址 + 播放请求头原样带回）。
class CachedActressLine {
  const CachedActressLine({
    required this.sourceId,
    required this.sourceLabel,
    required this.url,
    this.headers = const {},
    required this.savedAtMs,
    required this.lastSuccessAtMs,
  });

  /// 来源 id（详情页线路池里的线路 id：dart-* / py-* /
  /// xsite-*，与搜线线路同 id，覆盖与删除都按它对位）。
  final String sourceId;

  /// 来源展示名（存时按当时的线路标签记下）。
  final String sourceLabel;

  /// 播放地址（ActressPlayTarget.url）。
  final String url;

  /// 播放请求头（ActressPlayTarget.headers）。
  final Map<String, String> headers;

  /// 首次保存时间（毫秒）。
  final int savedAtMs;

  /// 最近一次播放成功时间（毫秒）：读取排序与优先级的依据。
  final int lastSuccessAtMs;

  Map<String, dynamic> toJson() => {
    'sourceId': sourceId,
    'sourceLabel': sourceLabel,
    'url': url,
    'headers': headers,
    'savedAtMs': savedAtMs,
    'lastSuccessAtMs': lastSuccessAtMs,
  };

  factory CachedActressLine.fromJson(Map<String, dynamic> json) =>
      CachedActressLine(
        sourceId: json['sourceId'] as String? ?? '',
        sourceLabel: json['sourceLabel'] as String? ?? '',
        url: json['url'] as String? ?? '',
        headers: json['headers'] is Map
            ? {
                for (final entry in (json['headers'] as Map).entries)
                  entry.key.toString(): entry.value.toString(),
              }
            : const {},
        savedAtMs: json['savedAtMs'] as int? ?? 0,
        lastSuccessAtMs: json['lastSuccessAtMs'] as int? ?? 0,
      );
}

typedef LineCacheRead = Future<String?> Function();
typedef LineCacheWrite = Future<void> Function(String value);

/// 线路缓存本体：后端可注入（测试用内存后端），生产走
/// SharedPreferences。所有公开方法串行执行、全部吞错。
class ActressLineCache {
  ActressLineCache({LineCacheRead? read, LineCacheWrite? write, this.clock})
    : _read = read ?? _prefsRead,
      _write = write ?? _prefsWrite;

  static const storageKey = 'actress_line_cache_v1';

  /// 容量封顶：最多存这么多部作品（按最近成功/使用淘汰）。
  static const maxWorks = 200;

  /// 一部作品最多存这么多家来源的线路。
  static const maxLinesPerWork = 4;

  final LineCacheRead _read;
  final LineCacheWrite _write;

  /// 时间源（测试可注入假时钟）；为空用系统时间。
  final DateTime Function()? clock;

  Future<void> _tail = Future.value();

  static Future<String?> _prefsRead() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(storageKey);
  }

  static Future<void> _prefsWrite(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, value);
  }

  int get _nowMs => (clock?.call() ?? DateTime.now()).millisecondsSinceEpoch;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  /// 整份缓存的内存形态：order 是作品键的最近使用序（新在前）。
  ({List<String> order, Map<String, List<CachedActressLine>> works})
  _decode(String? raw) {
    if (raw == null || raw.isEmpty) return (order: [], works: {});
    try {
      final json = jsonDecode(raw);
      if (json is! Map) return (order: [], works: {});
      final works = <String, List<CachedActressLine>>{};
      final rawWorks = json['works'];
      if (rawWorks is Map) {
        for (final entry in rawWorks.entries) {
          final key = entry.key.toString();
          final rows = entry.value;
          if (rows is! List) continue;
          works[key] = [
            for (final row in rows)
              if (row is Map)
                CachedActressLine.fromJson(Map<String, dynamic>.from(row)),
          ]..removeWhere((line) => line.url.trim().isEmpty);
          if (works[key]!.isEmpty) works.remove(key);
        }
      }
      final order = <String>[
        for (final key in json['order'] as List? ?? const [])
          if (key is String && works.containsKey(key)) key,
        for (final key in works.keys)
          if (!(json['order'] as List? ?? const []).contains(key)) key,
      ];
      return (order: order, works: works);
    } catch (_) {
      return (order: [], works: {});
    }
  }

  String _encode(
    List<String> order,
    Map<String, List<CachedActressLine>> works,
  ) {
    return jsonEncode({
      'order': order,
      'works': {
        for (final entry in works.entries)
          entry.key: [for (final line in entry.value) line.toJson()],
      },
    });
  }

  /// 读一部作品的缓存线路：按上次成功时间倒序（上次成功
  /// 的那家排第一）。没有/读坏回空表。
  Future<List<CachedActressLine>> linesFor(String code) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return const [];
    return _serialized(() async {
      try {
        final data = _decode(await _read());
        final lines = [...(data.works[key] ?? const <CachedActressLine>[])];
        lines.sort((a, b) => b.lastSuccessAtMs.compareTo(a.lastSuccessAtMs));
        return lines;
      } catch (_) {
        return const <CachedActressLine>[];
      }
    });
  }

  /// 记一次播放成功：同作品同来源覆盖旧的那份（新地址、
  /// 新请求头），成功时间刷新、作品提到最近使用序最前；
  /// 超容量的作品按最近使用淘汰。
  Future<void> recordSuccess(String code, CachedActressLine line) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty || line.url.trim().isEmpty) return;
    await _serialized(() async {
      try {
        final data = _decode(await _read());
        final works = data.works;
        final lines = [...(works[key] ?? const <CachedActressLine>[])];
        final existing = lines.indexWhere(
          (row) => row.sourceId == line.sourceId,
        );
        final merged = existing >= 0
            ? CachedActressLine(
                sourceId: line.sourceId,
                sourceLabel: line.sourceLabel,
                url: line.url,
                headers: line.headers,
                savedAtMs: lines[existing].savedAtMs,
                lastSuccessAtMs: _nowMs,
              )
            : CachedActressLine(
                sourceId: line.sourceId,
                sourceLabel: line.sourceLabel,
                url: line.url,
                headers: line.headers,
                savedAtMs: line.savedAtMs == 0 ? _nowMs : line.savedAtMs,
                lastSuccessAtMs: _nowMs,
              );
        if (existing >= 0) {
          lines[existing] = merged;
        } else {
          lines.add(merged);
        }
        lines.sort((a, b) => b.lastSuccessAtMs.compareTo(a.lastSuccessAtMs));
        works[key] = lines.take(maxLinesPerWork).toList();
        final order = [key, ...data.order.where((row) => row != key)];
        for (final stale in order.skip(maxWorks)) {
          works.remove(stale);
        }
        await _write(_encode(order.take(maxWorks).toList(), works));
      } catch (_) {
        // 缓存写不进不挡播放。
      }
    });
  }

  /// 删掉一部作品某来源的缓存线路（点播失败确认是死线时
  /// 用）：删完该作品没有线路了就整部移出。
  Future<void> removeLine(String code, String sourceId) async {
    final key = canonicalAvCodeKey(code);
    if (key.isEmpty) return;
    await _serialized(() async {
      try {
        final data = _decode(await _read());
        final lines = data.works[key];
        if (lines == null) return;
        lines.removeWhere((row) => row.sourceId == sourceId);
        if (lines.isEmpty) {
          data.works.remove(key);
          data.order.remove(key);
        }
        await _write(_encode(data.order, data.works));
      } catch (_) {
        // 删不掉不挡回落搜线。
      }
    });
  }
}
