import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../source_registry.dart';
import 'fxp_package.dart';

/// 模块包消费链（换底段3 R23）：底树格式层全通（FXPK module
/// 载荷 + 头部 module 声明 + 白名单 [fxpKnownModuleIds]），但
/// 没有消费端——市场装模块包时 stations 为空必失败。本文件补
/// 最小消费链：module.json 解析验明 → 模块文件落盘
/// （<appSupport>/fxp_modules/<pluginId>/）→ py 源按
/// `seed_<文件 stem>` 钉死 id 登记进站点表（演员库 py 桥按
/// seed_missav / seed_chaoliu 找站，见 ActressPyBridge）→
/// 已装账（fxp_module_installed_v1）→ 卸载成批摘源 + 删目录
/// + 销账。海阔模块（hiker）无 py 源：只落盘 + 落账，规则
/// 文件随模块目录在位（本树无海阔引擎消费端，不冒充已接通）。

/// module.json 里一条源声明。
class FxpModuleSource {
  const FxpModuleSource({
    required this.file,
    required this.name,
    this.homeUrl = '',
  });

  /// 包内相对路径（如 py/missav.py，相对模块载荷目录）。
  final String file;
  final String name;
  final String homeUrl;

  /// 登记进站点表的钉死 id：`seed_<文件 stem>`（missav.py →
  /// seed_missav），与凡人种子站 id 惯例一致——演员库 py 桥
  /// 按此 id 取站，模块包不显式声明站 id 时以此为准。
  String get siteId {
    final base = file.split('/').last;
    final stem = base.endsWith('.py')
        ? base.substring(0, base.length - '.py'.length)
        : base;
    return 'seed_$stem';
  }

  bool get isPy => file.endsWith('.py');
}

/// module.json 解析结果（模块自述：id/名/源清单）。
class FxpModuleJson {
  const FxpModuleJson({
    required this.id,
    required this.name,
    required this.sources,
  });

  final String id;
  final String name;
  final List<FxpModuleSource> sources;
}

/// 解析 module.json（纯函数）：id 缺失/源行形态不对抛
/// FormatException（中文原因），不静默吞行。
FxpModuleJson parseFxpModuleJson(String text) {
  final Object? decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw const FormatException('模块包清单（module.json）损坏');
  }
  final map = Map<String, dynamic>.from(decoded);
  final id = '${map['id'] ?? ''}'.trim();
  if (id.isEmpty) {
    throw const FormatException('模块包清单（module.json）缺少模块 id');
  }
  final sources = <FxpModuleSource>[];
  final rawSources = map['sources'];
  if (rawSources is List) {
    for (final raw in rawSources) {
      if (raw is! Map) {
        throw const FormatException('模块包清单源行不是 JSON 对象');
      }
      final row = Map<String, dynamic>.from(raw);
      final file = '${row['file'] ?? ''}'.trim();
      if (file.isEmpty) {
        throw const FormatException('模块包清单源行缺少 file');
      }
      sources.add(
        FxpModuleSource(
          file: file,
          name: '${row['name'] ?? file}'.trim(),
          homeUrl: '${row['homeUrl'] ?? ''}'.trim(),
        ),
      );
    }
  }
  return FxpModuleJson(
    id: id,
    name: '${map['name'] ?? id}'.trim(),
    sources: sources,
  );
}

/// 模块已装账一条。
class FxpModuleRecord {
  const FxpModuleRecord({
    required this.pluginId,
    required this.moduleId,
    required this.version,
    required this.files,
    required this.sourceIds,
    required this.installedAtMs,
  });

  final String pluginId;
  final String moduleId;
  final String version;
  final List<String> files;
  final List<String> sourceIds;
  final int installedAtMs;

  Map<String, Object?> toJson() => {
    'pluginId': pluginId,
    'moduleId': moduleId,
    'version': version,
    'files': files,
    'sourceIds': sourceIds,
    'installedAtMs': installedAtMs,
  };

  static FxpModuleRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final pluginId = '${raw['pluginId'] ?? ''}';
    if (pluginId.isEmpty) return null;
    List<String> strings(Object? value) => [
      if (value is List)
        for (final item in value) '$item',
    ];
    return FxpModuleRecord(
      pluginId: pluginId,
      moduleId: '${raw['moduleId'] ?? ''}',
      version: '${raw['version'] ?? ''}',
      files: strings(raw['files']),
      sourceIds: strings(raw['sourceIds']),
      installedAtMs: (raw['installedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

class FxpModuleInstaller {
  FxpModuleInstaller._();

  static const String ledgerKey = 'fxp_module_installed_v1';

  /// 测试接缝：非 null 时用注入的目录代替真实模块根目录。
  static Future<Directory> Function()? debugRootProvider;

  static String _dirName(String pluginId) =>
      pluginId.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  /// 模块落盘目录：`<appSupport>/fxp_modules/<pluginId>/`。
  static Future<Directory> moduleDir(String pluginId) async {
    final provider = debugRootProvider;
    if (provider != null) {
      return Directory('${(await provider()).path}/${_dirName(pluginId)}');
    }
    final support = await getApplicationSupportDirectory();
    return Directory('${support.path}/fxp_modules/${_dirName(pluginId)}');
  }

  static Future<Map<String, FxpModuleRecord>> ledger() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(ledgerKey);
    if (raw == null || raw.isEmpty) return <String, FxpModuleRecord>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, FxpModuleRecord>{};
      return {
        for (final e in decoded.entries)
          if (FxpModuleRecord.fromJson(e.value) case final record?)
            e.key: record,
      };
    } catch (_) {
      return <String, FxpModuleRecord>{};
    }
  }

  static Future<void> _writeLedger(
    Map<String, FxpModuleRecord> records,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      ledgerKey,
      jsonEncode({
        for (final e in records.entries) e.key: e.value.toJson(),
      }),
    );
  }

  /// 装一个模块包（[manifest]/[files] 来自 parseFxpPackage 的
  /// 全校验结果）：验明 module.json 与头部声明一致 → 文件落
  /// 盘 → py 源登记 → 落账。回登记上的源数与落盘文件数。
  /// 任一步失败抛 FormatException（中文原因），调用方如实报。
  static Future<({int sources, int files})> install({
    required String pluginId,
    required String version,
    required FxpManifest manifest,
    required Map<String, List<int>> files,
  }) async {
    final moduleId = manifest.moduleId;
    if (moduleId.isEmpty || !fxpKnownModuleIds.contains(moduleId)) {
      throw FormatException('暂不支持的模块：$moduleId');
    }
    final jsonBytes = files['$fxpModuleDir/module.json'];
    if (jsonBytes == null) {
      throw const FormatException('模块包缺少 module.json 清单');
    }
    final moduleJson = parseFxpModuleJson(
      utf8.decode(jsonBytes, allowMalformed: true),
    );
    if (moduleJson.id != moduleId) {
      throw const FormatException('模块包清单与头部声明对不上，已拒装');
    }
    final dir = await moduleDir(pluginId);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);
    var landed = 0;
    for (final name in manifest.moduleFiles) {
      final bytes = files['$fxpModuleDir/$name'];
      if (bytes == null) {
        throw FormatException('模块包缺少文件：$name');
      }
      final target = File('${dir.path}/$name');
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
      landed++;
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    final sourceIds = <String>[];
    for (final source in moduleJson.sources) {
      if (!source.isPy) continue;
      final bytes = files['$fxpModuleDir/${source.file}'];
      if (bytes == null) {
        throw FormatException('模块包缺少源文件：${source.file}');
      }
      await registry.addModulePyImport(
        id: source.siteId,
        name: source.name,
        source: utf8.decode(bytes, allowMalformed: true),
        modulePluginId: pluginId,
        homeUrl: source.homeUrl,
      );
      sourceIds.add(source.siteId);
    }
    final records = await ledger();
    records[pluginId] = FxpModuleRecord(
      pluginId: pluginId,
      moduleId: moduleId,
      version: version,
      files: manifest.moduleFiles,
      sourceIds: sourceIds,
      installedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _writeLedger(records);
    return (sources: sourceIds.length, files: landed);
  }

  /// 卸载一个模块包：摘登记源 → 删落盘目录 → 销账。
  /// 回实际摘掉的源数；没装过回 -1（调用方据此给文案）。
  static Future<int> uninstall(String pluginId) async {
    final records = await ledger();
    if (!records.containsKey(pluginId)) return -1;
    final removed = await SourceRegistry.instance.removeModuleSources(
      pluginId,
    );
    final dir = await moduleDir(pluginId);
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {
      // 目录删不掉不挡销账：账面先清，残目录下次装同包时整覆。
    }
    records.remove(pluginId);
    await _writeLedger(records);
    return removed;
  }
}
