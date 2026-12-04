import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'engine_plugin_host.dart';
import 'engine_plugin_index.dart';
import 'engine_plugin_trust.dart';

/// 引擎包账目（引擎外置第 0 步）：一条记录 = 一个凡人引擎包名。
/// 系统登记（PackageManager）是「装没装、什么版本」的唯一真相，
/// 本账目只记系统查不到的：从哪条索引装的、装时版本、用户自己
/// 的停用开关。两边对账以系统为准（用户在系统设置里卸了引擎，
/// 账目在下一次 refresh 时自动收口），见 [EnginePluginManager]。
class EngineInstallRecord {
  const EngineInstallRecord({
    required this.packageName,
    this.indexId = '',
    this.pluginVersion = '',
    this.enabled = true,
    this.source = 'market',
    this.installedAtMs = 0,
  });

  final String packageName;

  /// 来源索引条目 id（本地文件装的为空）。
  final String indexId;

  /// 装入时索引登记的插件版本（仅作账面参考；协商以系统回读
  /// 的 versionName 为准——凡人引擎包发包规矩是 versionName 与
  /// pluginVersion 同步升版，两者同口径）。
  final String pluginVersion;

  /// 用户级停用开关（停用 ≠ 卸载：包还在，只是不启用）。
  final bool enabled;

  /// market / local。
  final String source;
  final int installedAtMs;

  EngineInstallRecord copyWith({bool? enabled, String? pluginVersion}) =>
      EngineInstallRecord(
        packageName: packageName,
        indexId: indexId,
        pluginVersion: pluginVersion ?? this.pluginVersion,
        enabled: enabled ?? this.enabled,
        source: source,
        installedAtMs: installedAtMs,
      );

  Map<String, dynamic> toJson() => {
    'packageName': packageName,
    'indexId': indexId,
    'pluginVersion': pluginVersion,
    'enabled': enabled,
    'source': source,
    'installedAtMs': installedAtMs,
  };

  factory EngineInstallRecord.fromJson(Map<String, dynamic> json) =>
      EngineInstallRecord(
        packageName: '${json['packageName'] ?? ''}',
        indexId: '${json['indexId'] ?? ''}',
        pluginVersion: '${json['pluginVersion'] ?? ''}',
        enabled: json['enabled'] != false,
        source: '${json['source'] ?? 'market'}',
        installedAtMs: (json['installedAtMs'] as num?)?.toInt() ?? 0,
      );
}

/// 版本协商结果（索引条目 × 系统登记 × 账目 → 一个状态）。
enum EngineNegotiation {
  /// 未装，且有官方条目可装。
  notInstalled,

  /// 未装，也没有官方条目（索引里还没有凡人引擎包）。
  notOffered,

  /// 条目不是凡人官方引擎（包名不在登记表）：不给装。
  notOfficial,

  /// 条目与本机平台/ABI 不符或已下架。
  unavailableHere,

  /// 宿主版本低于条目 minApp：置灰，等宿主升级。
  hostTooOld,

  /// 已装，索引有更高版本可覆盖装。
  updateAvailable,

  /// 已装且为当前版本（含索引无此条目但本地装着的）。
  current,

  /// 已装，但被系统停用（应用信息里 enabled=false）。
  disabledBySystem,

  /// 已装，但签名与宿主不一致：占着凡人引擎包名的外来包，
  /// 绝不能启用，必须提示用户卸载。
  untrustedInstalled,
}

/// 协商纯函数：判定顺序先安全（已装先验签）、再状态、后版本。
/// [ownCertLineageSha256] 宿主签名血统：已装引擎包由血统内凡
/// 人钥签出（轮换前旧钥单签包）同样可信，不误判外来包。
EngineNegotiation negotiateEngine({
  required EnginePluginEntry? entry,
  required EnginePackageInfo installed,
  required String? ownCertSha256,
  required String hostVersion,
  Iterable<String> ownCertLineageSha256 = const [],
  String platform = 'android',
  String abi = '',
}) {
  if (installed.installed) {
    if (!EngineTrust.isTrusted(
      info: installed,
      ownCertSha256: ownCertSha256,
      ownCertLineageSha256: ownCertLineageSha256,
    )) {
      return EngineNegotiation.untrustedInstalled;
    }
    if (!installed.enabled) return EngineNegotiation.disabledBySystem;
    if (entry != null && isFanrenOfficialEngine(entry)) {
      final availability = evaluateEngineEntryAvailability(
        entry,
        hostVersion: hostVersion,
        platform: platform,
        abi: abi,
      );
      if (availability == EngineEntryAvailability.available &&
          compareEngineVersions(entry.version, installed.versionName) > 0) {
        return EngineNegotiation.updateAvailable;
      }
    }
    return EngineNegotiation.current;
  }
  if (entry == null) return EngineNegotiation.notOffered;
  if (!isFanrenOfficialEngine(entry)) return EngineNegotiation.notOfficial;
  final availability = evaluateEngineEntryAvailability(
    entry,
    hostVersion: hostVersion,
    platform: platform,
    abi: abi,
  );
  return switch (availability) {
    EngineEntryAvailability.available => EngineNegotiation.notInstalled,
    EngineEntryAvailability.hostTooOld => EngineNegotiation.hostTooOld,
    _ => EngineNegotiation.unavailableHere,
  };
}

/// 一个引擎的完整状态快照（管理面渲染与运行时判定共用）。
class EngineState {
  const EngineState({
    required this.spec,
    required this.negotiation,
    this.entry,
    this.record,
    this.packageInfo,
  });

  final FanrenEngineSpec spec;
  final EngineNegotiation negotiation;
  final EnginePluginEntry? entry;
  final EngineInstallRecord? record;
  final EnginePackageInfo? packageInfo;

  bool get installed => packageInfo?.installed ?? false;

  /// 用户级开关是否停用（账目在且 enabled=false）。
  bool get disabledByUser => record != null && !record!.enabled;
}

class EnginePluginManager {
  EnginePluginManager({EnginePluginHost? host})
    : _host = host ?? EnginePluginHost();

  final EnginePluginHost _host;

  static const String recordsPrefsKey = 'engine_plugin_records_v1';

  Future<Map<String, EngineInstallRecord>> _readRecordMap() async {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(recordsPrefsKey);
    if (text == null || text.isEmpty) return {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map) return {};
      return {
        for (final entry in decoded.entries)
          if (entry.value is Map)
            '${entry.key}': EngineInstallRecord.fromJson(
              (entry.value as Map).cast<String, dynamic>(),
            ),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _writeRecordMap(
    Map<String, EngineInstallRecord> records,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      recordsPrefsKey,
      jsonEncode({
        for (final entry in records.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  Future<List<EngineInstallRecord>> readRecords() async =>
      (await _readRecordMap()).values.toList();

  Future<EngineInstallRecord?> recordOf(String packageName) async =>
      (await _readRecordMap())[packageName];

  /// 记一笔装入（安装链在系统确认装上后调用）。
  Future<void> recordInstall({
    required String packageName,
    required String indexId,
    required String pluginVersion,
    String source = 'market',
  }) async {
    final records = await _readRecordMap();
    final existing = records[packageName];
    records[packageName] = EngineInstallRecord(
      packageName: packageName,
      indexId: indexId,
      pluginVersion: pluginVersion,
      enabled: existing?.enabled ?? true,
      source: source,
      installedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _writeRecordMap(records);
  }

  Future<void> setRecordEnabled(String packageName, bool enabled) async {
    final records = await _readRecordMap();
    final existing = records[packageName];
    if (existing == null) return;
    records[packageName] = existing.copyWith(enabled: enabled);
    await _writeRecordMap(records);
  }

  Future<void> dropRecord(String packageName) async {
    final records = await _readRecordMap();
    if (records.remove(packageName) != null) {
      await _writeRecordMap(records);
    }
  }

  /// 对账：逐个登记表引擎查系统登记＋索引条目＋账目，出状态
  /// 快照。系统说没装而账目还在的，顺手把账目收口（删记录）——
  /// 用户在系统侧卸载不需要回 App 里再删一遍账。
  Future<List<EngineState>> refreshStates({
    required EnginePluginIndex? index,
    required String hostVersion,
    String abi = '',
  }) async {
    final ownCert = await _host.ownCertSha256();
    final ownLineage = await _host.ownCertLineageSha256();
    final records = await _readRecordMap();
    final states = <EngineState>[];
    var recordsChanged = false;
    for (final spec in fanrenEngineSpecs) {
      final info = await _host.packageInfo(spec.packageName);
      var record = records[spec.packageName];
      if (!info.installed && record != null) {
        records.remove(spec.packageName);
        record = null;
        recordsChanged = true;
      }
      final entry = index?.byPackage(spec.packageName);
      final negotiation = negotiateEngine(
        entry: entry,
        installed: info,
        ownCertSha256: ownCert,
        hostVersion: hostVersion,
        ownCertLineageSha256: ownLineage,
        abi: abi,
      );
      // 已装却无账（本地文件装的、或装完没走确认链）：按系统
      // 真相自动建账，让启停开关与来源登记有着落；验签不过的
      // 占名包不建账（它不是资产是风险，只报状态）。
      if (info.installed &&
          record == null &&
          negotiation != EngineNegotiation.untrustedInstalled) {
        record = EngineInstallRecord(
          packageName: spec.packageName,
          indexId: entry?.id ?? '',
          pluginVersion: info.versionName,
          source: entry != null ? 'market' : 'local',
          installedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        records[spec.packageName] = record;
        recordsChanged = true;
      }
      states.add(
        EngineState(
          spec: spec,
          entry: entry,
          record: record,
          packageInfo: info,
          negotiation: negotiation,
        ),
      );
    }
    if (recordsChanged) await _writeRecordMap(records);
    return states;
  }

  /// 安装成功后的落账＋复核：系统确认装上且版本对得上才记账；
  /// 装完验签不过回 untrustedInstalled 状态给调用方拦截。
  Future<EngineNegotiation> confirmInstalled({
    required EnginePluginEntry entry,
    required String hostVersion,
  }) async {
    final ownCert = await _host.ownCertSha256();
    final ownLineage = await _host.ownCertLineageSha256();
    final info = await _host.packageInfo(entry.pkg ?? '');
    final negotiation = negotiateEngine(
      entry: entry,
      installed: info,
      ownCertSha256: ownCert,
      hostVersion: hostVersion,
      ownCertLineageSha256: ownLineage,
    );
    if (info.installed &&
        negotiation != EngineNegotiation.untrustedInstalled) {
      await recordInstall(
        packageName: info.packageName,
        indexId: entry.id,
        pluginVersion: entry.version,
      );
    }
    return negotiation;
  }

  /// 调起系统卸载（卸不卸用户在系统弹窗定）；账目等下一次
  /// refresh 对账时自动收口，这里不动。
  Future<bool> requestUninstall(String packageName) =>
      _host.requestUninstall(packageName);
}
