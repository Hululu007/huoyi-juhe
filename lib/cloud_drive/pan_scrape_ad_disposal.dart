/// 广告处置账本（2026-11-29 用户令：刮削终局未识别＋番号
/// 夹内非视频类型直判 → 移走集中）：逐条记录每一次处置的
/// 来历与去向，既是「移动日志可回退」的凭据，也是防重复
/// 处置的索引（已处置条目哪怕改名再被判一次也不重复移）。
///
/// 处置两路（判定在 pan_scrape_auto_queue.dart）：
/// - `unidentified`：刮削链走完、重试用尽仍未识别；
/// - `type`：番号文件夹内 exe/apk/html/txt 按类型直判。
/// 去向两式：
/// - `real`：真移进同盘根目录「广告·未识别」夹；
/// - `virtual`：移不动（分享/接口拒绝/引擎缓存查不到）转
///   虚拟集中——文件本体不动，靠本账本在正常目录里隐藏、
///   在未识别集合里呈现。
/// 回退：real 靠账本里的原文件夹 id 走引擎移回；virtual
/// 只需销账。集中夹就在用户盘里，账本之外也可人工移回。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 广告集中文件夹名（同盘根目录，引擎建夹/移动的落点）。
const panAdFolderName = '广告·未识别';

/// 多媒体页里虚拟集中集合的分类 id（与 panScrapeCategories
/// 的归档分类分开：那是刮后归档，这只是广告处置的呈现）。
const panAdCollectionCategoryId = 'ad_unidentified';

/// 广告集中集合的显示名。
const panAdCollectionLabel = '广告·未识别';

/// 一条处置记录。
class PanAdDisposalRecord {
  const PanAdDisposalRecord({
    required this.itemKey,
    required this.providerId,
    required this.fileId,
    required this.name,
    required this.fromFolderId,
    required this.mode,
    required this.reason,
    required this.atMs,
    this.restored = false,
  });

  /// 网盘条目键（providerId|<网盘>:<文件id>，与刮削缓存同键）。
  final String itemKey;
  final String providerId;

  /// 网盘侧文件 id（裸 id）。
  final String fileId;

  /// 处置时的文件名（日志与呈现用；改名后以此为准记账）。
  final String name;

  /// 原所在文件夹 id（回退移回的目标）。
  final String fromFolderId;

  /// 'real'（真移）/ 'virtual'（虚拟集中）。
  final String mode;

  /// 'unidentified'（终局未识别）/ 'type'（类型直判）。
  final String reason;

  final int atMs;

  /// 是否已回退（销账后条目恢复正常呈现，不再算处置中）。
  final bool restored;

  PanAdDisposalRecord withRestored() => PanAdDisposalRecord(
    itemKey: itemKey,
    providerId: providerId,
    fileId: fileId,
    name: name,
    fromFolderId: fromFolderId,
    mode: mode,
    reason: reason,
    atMs: atMs,
    restored: true,
  );

  Map<String, dynamic> toJson() => {
    'k': itemKey,
    'p': providerId,
    'f': fileId,
    'n': name,
    'from': fromFolderId,
    'm': mode,
    'r': reason,
    'at': atMs,
    if (restored) 'back': 1,
  };

  factory PanAdDisposalRecord.fromJson(Map<String, dynamic> json) {
    return PanAdDisposalRecord(
      itemKey: json['k']?.toString() ?? '',
      providerId: json['p']?.toString() ?? '',
      fileId: json['f']?.toString() ?? '',
      name: json['n']?.toString() ?? '',
      fromFolderId: json['from']?.toString() ?? '',
      mode: json['m']?.toString() ?? 'virtual',
      reason: json['r']?.toString() ?? 'unidentified',
      atMs: (json['at'] as num?)?.toInt() ?? 0,
      restored: json['back'] == 1,
    );
  }
}

/// 账本存取（可整体注入内存实现供测试）。
abstract class PanAdDisposalStore {
  /// 全部记录（含已回退的，日志口径）。
  Future<List<PanAdDisposalRecord>> all();

  /// 条目是否处于处置中（有未回退记录）。
  Future<bool> isDisposed(String itemKey);

  /// 处置中的虚拟集中条目键集合（页面隐藏/集合呈现用）。
  Future<Set<String>> virtualItemKeys();

  /// 记一条处置（同 itemKey 已有未回退记录时不重复记）。
  Future<void> record(PanAdDisposalRecord record);

  /// 销账（回退成功后）：记录保留作日志，标 restored。
  Future<void> markRestored(String itemKey);
}

/// SharedPreferences 实现：单键 JSON 数组。
class PanAdDisposalPrefsStore implements PanAdDisposalStore {
  PanAdDisposalPrefsStore({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const String storageKey = 'fanren_pan_ad_disposal_v1';

  final Future<SharedPreferences> Function() _prefsProvider;
  List<PanAdDisposalRecord>? _records;

  Future<List<PanAdDisposalRecord>> _ensureLoaded() async {
    final existing = _records;
    if (existing != null) return existing;
    var loaded = <PanAdDisposalRecord>[];
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          loaded = [
            for (final row in decoded)
              if (row is Map<String, dynamic>)
                PanAdDisposalRecord.fromJson(row),
          ];
        }
      }
    } catch (_) {
      loaded = [];
    }
    _records = loaded;
    return loaded;
  }

  Future<void> _persist() async {
    try {
      final prefs = await _prefsProvider();
      await prefs.setString(
        storageKey,
        jsonEncode([for (final record in _records!) record.toJson()]),
      );
    } catch (_) {
      // 账本写失败不挡处置主流程（内存里仍有记录，本次会话有效）。
    }
  }

  @override
  Future<List<PanAdDisposalRecord>> all() async =>
      List.unmodifiable(await _ensureLoaded());

  @override
  Future<bool> isDisposed(String itemKey) async {
    final records = await _ensureLoaded();
    return records.any((r) => r.itemKey == itemKey && !r.restored);
  }

  @override
  Future<Set<String>> virtualItemKeys() async {
    final records = await _ensureLoaded();
    return {
      for (final record in records)
        if (!record.restored && record.mode == 'virtual') record.itemKey,
    };
  }

  @override
  Future<void> record(PanAdDisposalRecord record) async {
    final records = await _ensureLoaded();
    if (records.any((r) => r.itemKey == record.itemKey && !r.restored)) {
      return;
    }
    records.add(record);
    await _persist();
  }

  @override
  Future<void> markRestored(String itemKey) async {
    final records = await _ensureLoaded();
    var changed = false;
    for (var i = 0; i < records.length; i++) {
      if (records[i].itemKey == itemKey && !records[i].restored) {
        records[i] = records[i].withRestored();
        changed = true;
      }
    }
    if (changed) await _persist();
  }
}

/// 内存实现（测试用，语义与持久实现一致）。
class PanAdDisposalMemoryStore implements PanAdDisposalStore {
  final _records = <PanAdDisposalRecord>[];

  @override
  Future<List<PanAdDisposalRecord>> all() async => List.unmodifiable(_records);

  @override
  Future<bool> isDisposed(String itemKey) async =>
      _records.any((r) => r.itemKey == itemKey && !r.restored);

  @override
  Future<Set<String>> virtualItemKeys() async => {
    for (final record in _records)
      if (!record.restored && record.mode == 'virtual') record.itemKey,
  };

  @override
  Future<void> record(PanAdDisposalRecord record) async {
    if (_records.any((r) => r.itemKey == record.itemKey && !r.restored)) {
      return;
    }
    _records.add(record);
  }

  @override
  Future<void> markRestored(String itemKey) async {
    for (var i = 0; i < _records.length; i++) {
      if (_records[i].itemKey == itemKey && !_records[i].restored) {
        _records[i] = _records[i].withRestored();
      }
    }
  }
}
