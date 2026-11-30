/// 网盘自动整理（2026-11-30 用户定版，镜像火蚁同令）：
/// 刮削识别成功（有番号）的视频自动归入「媒体库」结构——
///
/// - 每家网盘根目录建「媒体库」，内先按女优分专辑（一名
///   女优一个专辑夹），专辑内一个番号一夹，夹名「番号 女
///   优名」（多女优取主女优＝元数据第一位）；没有女优信
///   息的按「番号 标题」建夹直接放媒体库下；
/// - 文件本来就在用户现成的女优专辑里（父夹名＝元数据女
///   优名单中任意一位）的不往外搬，只在专辑内归番号夹；
///   父夹名恰等于目标番号夹名＝已整理过，跳过；
/// - 只移动不改名；同番号多份同夹并存（各自一条刮削记录
///   与一条整理账，互不覆盖）；
/// - 每次移动留日志（原位置→新位置）可回退；动不了的
///   （分享/转存/接口拒绝）跳过记账、不硬来不重试风暴；
/// - 整理排在刮削＋广告处置之后低优先跑（编排在
///   pan_scrape_auto_queue），移动后同步更新刮削记录的位
///   置（pan_scrape_cache 的 folderId/folderPath），海报
///   墙点卡凭条目键直达、不因移位失效；
/// - 未识别文件维持广告处置口径不变；非视频文件不整理。
///
/// 本文件只放「规划＋账本＋结果型」：规划是纯函数（可单
/// 测钉死），移动执行经引擎 organizeMoveToFolderPath
/// （cloud_drive_engine）落到各家 provider。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 媒体库根夹名（每家网盘根目录下建）。
const panMediaLibraryFolderName = '媒体库';

/// 夹名片段清洗：路径分隔符会打断「逐级找夹/建夹」的路径
/// 语义，换成空格；其余字符原样（各家网盘都容忍）。首尾
/// 与连续空白一并收拢，保证「已整理过」的等名判定稳定。
String panOrganizeSanitizeSegment(String raw) {
  var s = raw.replaceAll(RegExp(r'[/\\]'), ' ');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return s;
}

/// 整理规划的动作判定。
enum PanOrganizeAction {
  /// 要移动：从 [PanOrganizePlan.anchorFolderId] 起逐级
  /// 确保 [PanOrganizePlan.segments] 存在，再把文件移入
  /// 最末一级。
  move,

  /// 已经在目标番号夹里，不动。
  alreadyInPlace,

  /// 不整理（没有番号等），原因在 [PanOrganizePlan.reason]。
  skip,
}

/// 一条整理规划（纯函数产出，执行层照此落）。
class PanOrganizePlan {
  const PanOrganizePlan({
    required this.action,
    required this.anchorFolderId,
    required this.segments,
    required this.codeFolderName,
    required this.reason,
  });

  final PanOrganizeAction action;

  /// 起点夹 id：空串＝网盘根目录；非空＝锚定的现成女优
  /// 专辑夹（只在专辑内归夹、不外搬）。
  final String anchorFolderId;

  /// 从锚点起要逐级确保存在的夹名列（最末一级即番号夹）。
  final List<String> segments;

  /// 目标番号夹名（「番号 女优名」或「番号 标题」）。
  final String codeFolderName;

  final String reason;
}

/// 整理规划器（纯函数）：给一个已识别条目算它该去哪。
///
/// - [code] 刮削元数据的番号（空＝不整理：整理只管带番
///   号的条目，夹名无从起）；
/// - [actresses] 元数据女优名单（有序，第一位＝主女优）；
/// - [currentFolderId]/[currentFolderName] 条目当前所在
///   夹的 id 与名（根目录名为空串）。
PanOrganizePlan panOrganizePlanFor({
  required String code,
  required String title,
  required List<String> actresses,
  required String currentFolderId,
  required String currentFolderName,
}) {
  final cleanCode = panOrganizeSanitizeSegment(code);
  if (cleanCode.isEmpty) {
    return const PanOrganizePlan(
      action: PanOrganizeAction.skip,
      anchorFolderId: '',
      segments: [],
      codeFolderName: '',
      reason: '没有番号，不整理',
    );
  }
  final cleanActresses = <String>[
    for (final name in actresses)
      if (panOrganizeSanitizeSegment(name).isNotEmpty)
        panOrganizeSanitizeSegment(name),
  ];
  final mainActress = cleanActresses.isEmpty ? '' : cleanActresses.first;
  final cleanTitle = panOrganizeSanitizeSegment(title);
  final codeFolderName = mainActress.isNotEmpty
      ? '$cleanCode $mainActress'
      : (cleanTitle.isNotEmpty ? '$cleanCode $cleanTitle' : cleanCode);
  final currentName = panOrganizeSanitizeSegment(currentFolderName);
  if (currentName == codeFolderName) {
    return PanOrganizePlan(
      action: PanOrganizeAction.alreadyInPlace,
      anchorFolderId: currentFolderId,
      segments: const [],
      codeFolderName: codeFolderName,
      reason: '已在目标番号夹内',
    );
  }
  if (currentName.isNotEmpty && cleanActresses.contains(currentName)) {
    return PanOrganizePlan(
      action: PanOrganizeAction.move,
      anchorFolderId: currentFolderId,
      segments: [codeFolderName],
      codeFolderName: codeFolderName,
      reason: '已在现成女优专辑内，只在专辑内归夹',
    );
  }
  if (mainActress.isNotEmpty) {
    return PanOrganizePlan(
      action: PanOrganizeAction.move,
      anchorFolderId: '',
      segments: [panMediaLibraryFolderName, mainActress, codeFolderName],
      codeFolderName: codeFolderName,
      reason: '归入媒体库女优专辑',
    );
  }
  return PanOrganizePlan(
    action: PanOrganizeAction.move,
    anchorFolderId: '',
    segments: [panMediaLibraryFolderName, codeFolderName],
    codeFolderName: codeFolderName,
    reason: '无女优信息，按番号＋标题归入媒体库',
  );
}

/// 一次整理移动的结果（引擎/执行器回执）。
class PanOrganizeMoveResult {
  const PanOrganizeMoveResult({
    required this.moved,
    this.targetFolderId = '',
    this.targetFolderPath = '',
    this.reason = '',
  });

  final bool moved;

  /// 移动落点夹 id（成功时）。
  final String targetFolderId;

  /// 移动落点全路径（成功时，根下相对路径、段以 / 连）。
  final String targetFolderPath;

  /// 失败原因（成功时为结果说明）。
  final String reason;
}

/// 整理移动（注入点）：从 [anchorFolderId]（空＝根）起
/// 逐级确保 [segments] 存在并把文件移入最末一级。
typedef PanOrganizeMover =
    Future<PanOrganizeMoveResult> Function({
      required String providerId,
      required String fileId,
      required String anchorFolderId,
      required List<String> segments,
    });

/// 一条整理账（移动日志）：成功与跳过都记——成功的可回
/// 退，跳过的留原因备查（动不了不硬来、也不静默吞）。
class PanOrganizeRecord {
  const PanOrganizeRecord({
    required this.itemKey,
    required this.providerId,
    required this.fileId,
    required this.name,
    required this.fromFolderId,
    required this.fromFolderPath,
    required this.toFolderId,
    required this.toFolderPath,
    required this.ok,
    required this.reason,
    required this.atMs,
    this.restored = false,
  });

  /// 网盘条目键（与刮削缓存同键）。
  final String itemKey;
  final String providerId;
  final String fileId;

  /// 整理时的文件名（只移动不改名，此名始终有效）。
  final String name;

  /// 原所在夹 id 与全路径（回退目标）。
  final String fromFolderId;
  final String fromFolderPath;

  /// 新所在夹 id 与全路径（跳过时为空）。
  final String toFolderId;
  final String toFolderPath;

  /// 是否真的移动成功（false＝跳过记账）。
  final bool ok;

  /// 结果/跳过原因。
  final String reason;

  final int atMs;

  /// 是否已回退（回退后不再算「已整理」）。
  final bool restored;

  PanOrganizeRecord withRestored() => PanOrganizeRecord(
    itemKey: itemKey,
    providerId: providerId,
    fileId: fileId,
    name: name,
    fromFolderId: fromFolderId,
    fromFolderPath: fromFolderPath,
    toFolderId: toFolderId,
    toFolderPath: toFolderPath,
    ok: ok,
    reason: reason,
    atMs: atMs,
    restored: true,
  );

  Map<String, dynamic> toJson() => {
    'k': itemKey,
    'p': providerId,
    'f': fileId,
    'n': name,
    'ff': fromFolderId,
    'fp': fromFolderPath,
    'tf': toFolderId,
    'tp': toFolderPath,
    'ok': ok ? 1 : 0,
    'r': reason,
    'at': atMs,
    if (restored) 'back': 1,
  };

  factory PanOrganizeRecord.fromJson(Map<String, dynamic> json) {
    return PanOrganizeRecord(
      itemKey: json['k']?.toString() ?? '',
      providerId: json['p']?.toString() ?? '',
      fileId: json['f']?.toString() ?? '',
      name: json['n']?.toString() ?? '',
      fromFolderId: json['ff']?.toString() ?? '',
      fromFolderPath: json['fp']?.toString() ?? '',
      toFolderId: json['tf']?.toString() ?? '',
      toFolderPath: json['tp']?.toString() ?? '',
      ok: json['ok'] == 1,
      reason: json['r']?.toString() ?? '',
      atMs: (json['at'] as num?)?.toInt() ?? 0,
      restored: json['back'] == 1,
    );
  }
}

/// 整理账本存取（可整体注入内存实现供测试）。
abstract class PanOrganizeStore {
  /// 全部记录（日志口径，含跳过与已回退的）。
  Future<List<PanOrganizeRecord>> all();

  /// 条目是否已整理成功且未回退（防重复整理）。
  Future<bool> hasActiveOrganized(String itemKey);

  /// 记一条（同条目已有未回退的成功记录时不重复记成功；
  /// 跳过记录总是追加备查）。
  Future<void> record(PanOrganizeRecord record);

  /// 销账（回退成功后）：成功记录标 restored 保留作日志。
  Future<void> markRestored(String itemKey);
}

/// SharedPreferences 实现：单键 JSON 数组（与广告处置账
/// 本同款）。
class PanOrganizePrefsStore implements PanOrganizeStore {
  PanOrganizePrefsStore({
    Future<SharedPreferences> Function()? prefsProvider,
  }) : _prefsProvider = prefsProvider ?? SharedPreferences.getInstance;

  static const String storageKey = 'fanren_pan_organize_v1';

  final Future<SharedPreferences> Function() _prefsProvider;
  List<PanOrganizeRecord>? _records;

  Future<List<PanOrganizeRecord>> _ensureLoaded() async {
    final existing = _records;
    if (existing != null) return existing;
    var loaded = <PanOrganizeRecord>[];
    try {
      final prefs = await _prefsProvider();
      final raw = prefs.getString(storageKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          loaded = [
            for (final row in decoded)
              if (row is Map<String, dynamic>) PanOrganizeRecord.fromJson(row),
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
      // 账本写失败不挡整理主流程（内存里仍有记录）。
    }
  }

  @override
  Future<List<PanOrganizeRecord>> all() async =>
      List.unmodifiable(await _ensureLoaded());

  @override
  Future<bool> hasActiveOrganized(String itemKey) async {
    final records = await _ensureLoaded();
    return records.any((r) => r.itemKey == itemKey && r.ok && !r.restored);
  }

  @override
  Future<void> record(PanOrganizeRecord record) async {
    final records = await _ensureLoaded();
    if (record.ok &&
        records.any(
          (r) => r.itemKey == record.itemKey && r.ok && !r.restored,
        )) {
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
      if (records[i].itemKey == itemKey &&
          records[i].ok &&
          !records[i].restored) {
        records[i] = records[i].withRestored();
        changed = true;
      }
    }
    if (changed) await _persist();
  }
}

/// 内存实现（测试用，语义与持久实现一致）。
class PanOrganizeMemoryStore implements PanOrganizeStore {
  final _records = <PanOrganizeRecord>[];

  @override
  Future<List<PanOrganizeRecord>> all() async => List.unmodifiable(_records);

  @override
  Future<bool> hasActiveOrganized(String itemKey) async =>
      _records.any((r) => r.itemKey == itemKey && r.ok && !r.restored);

  @override
  Future<void> record(PanOrganizeRecord record) async {
    if (record.ok &&
        _records.any(
          (r) => r.itemKey == record.itemKey && r.ok && !r.restored,
        )) {
      return;
    }
    _records.add(record);
  }

  @override
  Future<void> markRestored(String itemKey) async {
    for (var i = 0; i < _records.length; i++) {
      if (_records[i].itemKey == itemKey &&
          _records[i].ok &&
          !_records[i].restored) {
        _records[i] = _records[i].withRestored();
      }
    }
  }
}
