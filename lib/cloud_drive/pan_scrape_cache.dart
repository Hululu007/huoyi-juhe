/// 网盘刮削持久缓存（调查 §4.6：结果落库缓存、增量刮、
/// 失败负缓存）：SharedPreferences 单键 JSON，按「网盘条
/// 目 ID」存一份、按「刮后番号/TMDB 标识」再索引一份——
/// 同一番号换个文件夹出现直接命中，不重复打站点。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'pan_scrape_models.dart';

/// 刮削规则代次（2026-12-01 刮削重做批）：记录落盘时盖
/// 当代代次；规则升级后，旧代次记录由代次清扫
/// （pan_scrape_sweep.dart）按误判类别审计——该保留的盖
/// 新代次、该作废的失效进重刮队列。老存档无此字段、读
/// 回为 0（最旧代）。
const int panScrapeRulesGeneration = 1;

/// 一条缓存记录：meta 为 null 表示负缓存（刮过但没刮到）。
class PanScrapeCacheRecord {
  const PanScrapeCacheRecord({
    required this.atMs,
    required this.identityKey,
    this.meta,
    this.archivedCategory = '',
    this.fileName = '',
    this.folderId = '',
    this.folderPath = '',
    this.gen = 0,
    this.sizeBytes = 0,
    this.modifiedMs = 0,
  });

  final int atMs;
  final String identityKey;
  final PanScrapedMeta? meta;

  /// 刮削时源文件的大小（字节）与修改时间（毫秒戳）
  /// （2026-12-04 刮削记录不认修复批）：正记录的失效判
  /// 定改认源文件指纹——指纹已知且与当前文件对不上才
  /// 判「源文件变了」允许重刮；0 = 当时没拿到指纹（老
  /// 记录/页面路径刮的），未知不误杀、照常认住。
  final int sizeBytes;
  final int modifiedMs;

  /// 本条记录产出时遵循的刮削规则代次（见
  /// [panScrapeRulesGeneration]）。
  final int gen;

  /// 原始文件名（2026-11-30 镜像批件①）：海报墙点卡直达
  /// 靠它给引擎种条目（引擎详情/播放只认文件名重建的条
  /// 目）。老记录没有这个字段、读回为空串，点卡时如实提
  /// 示、进文件夹打开一次即由重刮补上。
  final String fileName;

  /// 归档标记（2026-11-28 补移动批）：本条目已被真实移动
  /// 归入的分类 id；空 = 未归档。归档幂等靠它：标记与目
  /// 标分类一致时重复执行直接跳过、不重复移。
  final String archivedCategory;

  /// 条目当前所在文件夹 id（2026-11-30 自动整理批）：刮
  /// 削发现时按发现位置写入、整理移动成功后按新位置改
  /// 写——「移动后同步更新刮削记录的位置」的落点。空 =
  /// 还没记过位置（老存档兼容）。播放/海报墙凭条目键取
  /// 数、不依赖本字段，位置只作记账与整理规划的依据。
  final String folderId;

  /// 条目当前所在文件夹全路径（根下相对、段以 / 连，根
  /// 目录为空串），与 [folderId] 同步维护。
  final String folderPath;

  bool get isNegative => meta == null;

  PanScrapeCacheRecord withArchivedCategory(String categoryId) =>
      PanScrapeCacheRecord(
        atMs: atMs,
        identityKey: identityKey,
        meta: meta,
        archivedCategory: categoryId,
        fileName: fileName,
        folderId: folderId,
        folderPath: folderPath,
        gen: gen,
        sizeBytes: sizeBytes,
        modifiedMs: modifiedMs,
      );

  PanScrapeCacheRecord withLocation(String folderId, String folderPath) =>
      PanScrapeCacheRecord(
        atMs: atMs,
        identityKey: identityKey,
        meta: meta,
        archivedCategory: archivedCategory,
        fileName: fileName,
        folderId: folderId,
        folderPath: folderPath,
        gen: gen,
        sizeBytes: sizeBytes,
        modifiedMs: modifiedMs,
      );

  /// 换元数据与代次（代次清扫用：清瞎猜字段时只换 meta、
  /// 其余记账原样保留，落盘时间也不动）。
  PanScrapeCacheRecord withMetaAndGen(PanScrapedMeta? nextMeta, int nextGen) =>
      PanScrapeCacheRecord(
        atMs: atMs,
        identityKey: identityKey,
        meta: nextMeta,
        archivedCategory: archivedCategory,
        fileName: fileName,
        folderId: folderId,
        folderPath: folderPath,
        gen: nextGen,
        sizeBytes: sizeBytes,
        modifiedMs: modifiedMs,
      );

  Map<String, dynamic> toJson() => {
    'at': atMs,
    'idk': identityKey,
    'meta': meta?.toJson(),
    if (archivedCategory.isNotEmpty) 'arc': archivedCategory,
    if (fileName.isNotEmpty) 'fn': fileName,
    if (folderId.isNotEmpty) 'fid': folderId,
    if (folderPath.isNotEmpty) 'fpath': folderPath,
    if (gen > 0) 'gen': gen,
    if (sizeBytes > 0) 'sz': sizeBytes,
    if (modifiedMs > 0) 'mt': modifiedMs,
  };

  factory PanScrapeCacheRecord.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['meta'];
    return PanScrapeCacheRecord(
      atMs: (json['at'] as num?)?.toInt() ?? 0,
      identityKey: json['idk']?.toString() ?? '',
      meta: rawMeta is Map<String, dynamic>
          ? PanScrapedMeta.fromJson(rawMeta)
          : null,
      archivedCategory: json['arc']?.toString() ?? '',
      fileName: json['fn']?.toString() ?? '',
      folderId: json['fid']?.toString() ?? '',
      folderPath: json['fpath']?.toString() ?? '',
      gen: (json['gen'] as num?)?.toInt() ?? 0,
      sizeBytes: (json['sz'] as num?)?.toInt() ?? 0,
      modifiedMs: (json['mt'] as num?)?.toInt() ?? 0,
    );
  }
}

/// 缓存存取（可整体注入内存实现供测试）。
abstract class PanScrapeCache {
  Future<PanScrapeCacheRecord?> byItem(String itemKey);
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey);

  /// 全部记录快照（条目键 → 记录），只读。媒体库海报墙
  /// 枚举刮削成果组墙用；不改任何既有读写语义。
  Future<Map<String, PanScrapeCacheRecord>> allRecords();

  /// 上次加载落盘记录时的损坏说明（整表解码失败/个别
  /// 记录损坏被跳过）；null = 读得干净。页面据此给中文
  /// 提示，不许静默当空表把全库重刮（2026-12-04 修复
  /// 批）。内存实现恒为 null。
  String? get loadError => null;

  /// 写一条记录。[fileName] 是原始文件名（海报墙直达种子
  /// 用）；为空时保留旧记录已有的文件名，不冲掉。
  /// [sizeBytes]/[modifiedMs] 是本次刮削时源文件的指纹
  /// （0 = 没拿到）：新值已知才覆盖旧指纹，未知不冲掉
  /// 已存的指纹。
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    int sizeBytes = 0,
    int modifiedMs = 0,
  });

  /// 给条目打归档标记（记录不存在时不动）。同一条目重复
  /// 刮削（put 覆盖）时，只要识别钥匙没变，标记保留——
  /// 幂等不因重刮失效；钥匙变了（改名/换内容）标记作废。
  Future<void> markArchived(String itemKey, String categoryId);

  /// 同步条目的当前位置（记录不存在时不动）：刮削发现
  /// 时按发现位置对齐、整理移动成功后按新位置改写。put
  /// 覆盖时与归档标记同口径——钥匙没变保留位置（位置的
  /// 权威更新走本方法，put 不猜位置）。
  Future<void> markLocation(String itemKey, String folderId, String folderPath);

  /// 整条替换一条已有记录（代次清扫专用：换 meta/代次而
  /// 不动落盘时间与归档/位置记账——put 会刷新时间戳，不
  /// 合清扫口径）。记录不存在时不动。
  Future<void> replaceRecord(String itemKey, PanScrapeCacheRecord record);
  Future<void> remove(String itemKey);
}

/// SharedPreferences 实现：容量上限出厂 0＝不限（不淘
/// 汰任何记录）；只有显式设为正数时才作安全阀（先淘汰
/// 负记录、正记录最后才动）。
class PanScrapePrefsCache implements PanScrapeCache {
  PanScrapePrefsCache({
    Future<SharedPreferences> Function()? prefsProvider,
    this.maxEntries = 0,
    int Function()? nowMs,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance,
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const String storageKey = 'fanren_pan_scrape_cache_v1';

  /// 落盘记录损坏时的备份键：坏串原样存这里留证，页面
  /// 提示的数据来源也是它（见 [loadError]）。
  static const String corruptBackupKey = '${storageKey}_corrupt_backup';

  final Future<SharedPreferences> Function() _prefsProvider;

  /// 条数上限：0＝不限（出厂默认）；正数才启用安全阀淘汰。
  final int maxEntries;
  final int Function() _nowMs;

  Map<String, PanScrapeCacheRecord>? _items;
  Map<String, String>? _identityIndex;
  Future<void>? _loading;
  String? _loadError;

  @override
  String? get loadError => _loadError;

  /// 首载单飞（2026-12-04 修复批）：旧实现在 await 读盘
  /// 之前就把空表挂上 _items，并发读写会把「还没读完」
  /// 的空表当全表落盘、把存量记录整表冲掉。改为所有调
  /// 用共等同一条加载线，解码完成才发布 _items。
  Future<void> _ensureLoaded() {
    if (_items != null) return Future<void>.value();
    return _loading ??= _load();
  }

  Future<void> _load() async {
    final items = <String, PanScrapeCacheRecord>{};
    final identityIndex = <String, String>{};
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map<String, dynamic>) {
            throw const FormatException('刮削记录不是预期的表结构');
          }
          final rawItems = decoded['items'];
          if (rawItems is Map) {
            var skipped = 0;
            for (final entry in rawItems.entries) {
              final value = entry.value;
              if (value is Map<String, dynamic>) {
                final record = PanScrapeCacheRecord.fromJson(value);
                items[entry.key.toString()] = record;
                if (record.identityKey.isNotEmpty) {
                  identityIndex[record.identityKey] = entry.key.toString();
                }
              } else {
                skipped++;
              }
            }
            if (skipped > 0) {
              _loadError = '有 $skipped 条刮削记录损坏、已跳过';
              await _backupCorrupt(prefs, raw);
            }
          }
        } catch (e) {
          // 整表读不出来：不静默当空表——坏串先备份留
          // 证、损坏标记立起来给页面中文提示，本次按空
          // 表起步（新记录照常累积，坏串在备份键里）。
          _loadError = '刮削记录读取失败（$e）';
          await _backupCorrupt(prefs, raw);
        }
      }
    } catch (_) {
      // 读盘本身失败（prefs 拿不到）：按空表起步，不挡
      // 刮削主流程（与旧口径一致，这不是记录损坏）。
    }
    _items = items;
    _identityIndex = identityIndex;
  }

  Future<void> _backupCorrupt(SharedPreferences prefs, String raw) async {
    try {
      await prefs.setString(corruptBackupKey, raw);
    } catch (_) {
      // 备份写不进也不挡主流程：损坏标记已经立起来了。
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await _prefsProvider();
      await prefs.setString(
        storageKey,
        jsonEncode({
          'items': {
            for (final entry in _items!.entries)
              entry.key: entry.value.toJson(),
          },
        }),
      );
    } catch (_) {
      // 缓存写失败不挡刮削主流程。
    }
  }

  @override
  Future<Map<String, PanScrapeCacheRecord>> allRecords() async {
    await _ensureLoaded();
    return Map.unmodifiable(_items!);
  }

  @override
  Future<PanScrapeCacheRecord?> byItem(String itemKey) async {
    await _ensureLoaded();
    return _items![itemKey];
  }

  @override
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey) async {
    await _ensureLoaded();
    final itemKey = _identityIndex![identityKey];
    if (itemKey == null) return null;
    return _items![itemKey];
  }

  @override
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    int sizeBytes = 0,
    int modifiedMs = 0,
  }) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    _items![itemKey] = PanScrapeCacheRecord(
      atMs: _nowMs(),
      identityKey: identityKey,
      meta: meta,
      gen: panScrapeRulesGeneration,
      // 归档标记保留：同一条目、同一识别钥匙的重刮不冲掉
      // 已归档标记（幂等）；钥匙变了标记自然作废。
      archivedCategory:
          previous != null && previous.identityKey == identityKey
          ? previous.archivedCategory
          : '',
      fileName: fileName.isNotEmpty ? fileName : (previous?.fileName ?? ''),
      // 位置同口径保留：put 不知道条目现在在哪，位置由
      // markLocation 按发现/移动事实维护。
      folderId: previous != null && previous.identityKey == identityKey
          ? previous.folderId
          : '',
      folderPath: previous != null && previous.identityKey == identityKey
          ? previous.folderPath
          : '',
      // 指纹：本次已知才更新，未知保留旧指纹（页面路径
      // 拿不到指纹，不许把队列存的指纹冲掉）。
      sizeBytes: sizeBytes > 0 ? sizeBytes : (previous?.sizeBytes ?? 0),
      modifiedMs: modifiedMs > 0 ? modifiedMs : (previous?.modifiedMs ?? 0),
    );
    if (identityKey.isNotEmpty) _identityIndex![identityKey] = itemKey;
    while (maxEntries > 0 && _items!.length > maxEntries) {
      // 安全阀淘汰（2026-12-04 修复批改口径，与四端同
      // 修定版一致；上限对齐批补正数守卫：0＝不限、本
      // 循环不跑，只有显式正数才淘汰）：按档丢最旧——负记录（没刮到不是
      // 成果、6 小时后本就会重试）→ 未归档正记录 →
      // 已归档正记录。旧口径不分正负按时间一刀切，正
      // 记录（刮削成果、含已归档的）会被新条目滚动挤
      // 没、打开即当未刮重刮。
      final victim = _oldestEntry();
      if (victim == null) break;
      _items!.remove(victim.key);
      if (victim.value.identityKey.isNotEmpty) {
        _identityIndex!.remove(victim.value.identityKey);
      }
    }
    await _persist();
  }

  /// 按淘汰档位找最旧一条：负记录 → 未归档正记录 →
  /// 已归档正记录，档内取落盘时间最旧的。
  MapEntry<String, PanScrapeCacheRecord>? _oldestEntry() {
    for (var tier = 0; tier < 3; tier++) {
      MapEntry<String, PanScrapeCacheRecord>? oldest;
      for (final entry in _items!.entries) {
        final record = entry.value;
        final inTier = switch (tier) {
          0 => record.isNegative,
          1 => !record.isNegative && record.archivedCategory.isEmpty,
          _ => !record.isNegative && record.archivedCategory.isNotEmpty,
        };
        if (!inTier) continue;
        if (oldest == null || record.atMs <= oldest.value.atMs) {
          oldest = entry;
        }
      }
      if (oldest != null) return oldest;
    }
    return null;
  }

  @override
  Future<void> markArchived(String itemKey, String categoryId) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    if (previous == null) return;
    _items![itemKey] = previous.withArchivedCategory(categoryId);
    await _persist();
  }

  @override
  Future<void> markLocation(
    String itemKey,
    String folderId,
    String folderPath,
  ) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    if (previous == null) return;
    if (previous.folderId == folderId && previous.folderPath == folderPath) {
      return;
    }
    _items![itemKey] = previous.withLocation(folderId, folderPath);
    await _persist();
  }

  @override
  Future<void> replaceRecord(
    String itemKey,
    PanScrapeCacheRecord record,
  ) async {
    await _ensureLoaded();
    final previous = _items![itemKey];
    if (previous == null) return;
    if (previous.identityKey.isNotEmpty &&
        previous.identityKey != record.identityKey) {
      _identityIndex!.remove(previous.identityKey);
    }
    _items![itemKey] = record;
    if (record.identityKey.isNotEmpty) {
      _identityIndex![record.identityKey] = itemKey;
    }
    await _persist();
  }

  @override
  Future<void> remove(String itemKey) async {
    await _ensureLoaded();
    final removed = _items!.remove(itemKey);
    if (removed != null && removed.identityKey.isNotEmpty) {
      _identityIndex!.remove(removed.identityKey);
    }
    await _persist();
  }
}

/// 内存实现（测试用，语义与持久实现一致）。
class PanScrapeMemoryCache implements PanScrapeCache {
  PanScrapeMemoryCache({int Function()? nowMs})
    : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final int Function() _nowMs;
  final _items = <String, PanScrapeCacheRecord>{};
  final _identityIndex = <String, String>{};

  @override
  String? get loadError => null;

  @override
  Future<Map<String, PanScrapeCacheRecord>> allRecords() async =>
      Map.unmodifiable(_items);

  @override
  Future<PanScrapeCacheRecord?> byItem(String itemKey) async => _items[itemKey];

  @override
  Future<PanScrapeCacheRecord?> byIdentity(String identityKey) async {
    final itemKey = _identityIndex[identityKey];
    return itemKey == null ? null : _items[itemKey];
  }

  @override
  Future<void> put(
    String itemKey,
    String identityKey,
    PanScrapedMeta? meta, {
    String fileName = '',
    int sizeBytes = 0,
    int modifiedMs = 0,
  }) async {
    final previous = _items[itemKey];
    _items[itemKey] = PanScrapeCacheRecord(
      atMs: _nowMs(),
      identityKey: identityKey,
      meta: meta,
      gen: panScrapeRulesGeneration,
      archivedCategory:
          previous != null && previous.identityKey == identityKey
          ? previous.archivedCategory
          : '',
      fileName: fileName.isNotEmpty ? fileName : (previous?.fileName ?? ''),
      folderId: previous != null && previous.identityKey == identityKey
          ? previous.folderId
          : '',
      folderPath: previous != null && previous.identityKey == identityKey
          ? previous.folderPath
          : '',
      sizeBytes: sizeBytes > 0 ? sizeBytes : (previous?.sizeBytes ?? 0),
      modifiedMs: modifiedMs > 0 ? modifiedMs : (previous?.modifiedMs ?? 0),
    );
    if (identityKey.isNotEmpty) _identityIndex[identityKey] = itemKey;
  }

  @override
  Future<void> markArchived(String itemKey, String categoryId) async {
    final previous = _items[itemKey];
    if (previous == null) return;
    _items[itemKey] = previous.withArchivedCategory(categoryId);
  }

  @override
  Future<void> markLocation(
    String itemKey,
    String folderId,
    String folderPath,
  ) async {
    final previous = _items[itemKey];
    if (previous == null) return;
    _items[itemKey] = previous.withLocation(folderId, folderPath);
  }

  @override
  Future<void> replaceRecord(
    String itemKey,
    PanScrapeCacheRecord record,
  ) async {
    final previous = _items[itemKey];
    if (previous == null) return;
    if (previous.identityKey.isNotEmpty &&
        previous.identityKey != record.identityKey) {
      _identityIndex.remove(previous.identityKey);
    }
    _items[itemKey] = record;
    if (record.identityKey.isNotEmpty) {
      _identityIndex[record.identityKey] = itemKey;
    }
  }

  @override
  Future<void> remove(String itemKey) async {
    final removed = _items.remove(itemKey);
    if (removed != null) _identityIndex.remove(removed.identityKey);
  }
}
