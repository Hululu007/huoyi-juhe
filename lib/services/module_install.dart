import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'apk_plugin_stations.dart' show fxpFormatVersion, fxpMagic;
import 'builtin_stations.dart';
import 'source_registry.dart';

/// 模块包消费链（2026-12-05 回贴，源出换底段3 R23；用户
/// 2026-12-04 定性「演员库是模块」＋「不能安装的全部要修复
/// 让他安装」）：老树此前只有拒装没有消费端——市场把关对
/// `.module.` 条目一律判死、装载器 parseFxpPackage 见
/// type=module 载荷再抛。本文件补齐消费端：
///
/// - [parseFxpModulePackage]：模块包自解析（不走站点链，与
///   数据库包 _extractPayload 自解析同形态）：魔数 → 版本 →
///   头长 → 全文件哈希 → 逐载荷哈希全验，头部 module 声明
///   与 type=module 载荷成对校验；
/// - [FxpModuleInstaller.install]：验明 module.json 与头部
///   声明一致 → 模块文件落 `<appSupport>/fxp_modules/` 下
///   以 pluginId 命名的目录 → py 源按 `seed_<文件 stem>`
///   钉死 id 登记进站点表（演员库 py 桥按 seed_missav /
///   seed_chaoliu 找站，见 ActressPyBridge）→ 已装账
///   （fxp_module_installed_v1）；重装整目录覆盖；
/// - [FxpModuleInstaller.uninstall]：摘登记源 → 删目录 →
///   销账 → 触发内置对账把被顶替的内置种子行补回（演员库
///   回落内置蜘蛛，不留死站）。
///
/// parseFxpPackage 的 module 拒装保留：误入站点链的模块包
/// 仍在那儿拿到明确中文原因，模块正路只走本文件。

/// 模块载荷在解析结果 files 映射里的目录（与新底 fxp 格式
/// 层同值）。
const String fxpModuleDir = 'assets/stations/module';

/// 本版本认领的模块 id 集：id 决定壳里哪个预埋面消费
/// （actress＝演员库、hiker＝海阔规则）。集外模块在解析期
/// 就给明确中文原因，不装半截。
const Set<String> fxpKnownModuleIds = {'actress', 'hiker'};

/// 解析一个模块包（纯函数）：校验口径与 parseFxpPackage
/// 钉死的顺序一致（魔数 → 版本 → 头长 → 全文件哈希 → 逐
/// 载荷哈希），任一不过抛 FormatException（中文原因）。
/// 只收 type=module 载荷进 files（键
/// `$fxpModuleDir/<name>`）；其余类型载荷同样逐段验哈希
/// （整包完整性不打折），但不进模块文件表。
FxpModulePackage parseFxpModulePackage(List<int> bytes) {
  if (bytes.length < 4 + 2 + 4 + 32) {
    throw const FormatException('模块包太小，不是完整的模块包');
  }
  for (var i = 0; i < 4; i++) {
    if (bytes[i] != fxpMagic[i]) {
      throw const FormatException('模块包魔数不对，不是凡人模块包');
    }
  }
  final version = bytes[4] | (bytes[5] << 8);
  if (version != fxpFormatVersion) {
    throw FormatException('模块包格式版本不支持：v$version');
  }
  final headerLength =
      bytes[6] | (bytes[7] << 8) | (bytes[8] << 16) | (bytes[9] << 24);
  final headerEnd = 10 + headerLength;
  if (headerLength <= 0 || headerEnd > bytes.length - 32) {
    throw const FormatException('模块包头长度不对，包已损坏');
  }
  final trailer = bytes.sublist(bytes.length - 32);
  final actualTrailer = sha256.convert(bytes.sublist(0, bytes.length - 32));
  if (actualTrailer.toString() !=
      trailer.map((b) => b.toRadixString(16).padLeft(2, '0')).join()) {
    throw const FormatException('模块包校验失败：文件已损坏或被篡改');
  }
  final Object? headerDecoded;
  try {
    headerDecoded = jsonDecode(utf8.decode(bytes.sublist(10, headerEnd)));
  } catch (_) {
    throw const FormatException('模块包头不是合法 JSON');
  }
  if (headerDecoded is! Map) {
    throw const FormatException('模块包头不是 JSON 对象');
  }
  final header = Map<String, dynamic>.from(headerDecoded);
  final formatVersion = header['formatVersion'];
  if (formatVersion != null && formatVersion != fxpFormatVersion) {
    throw FormatException('模块包格式版本不支持：v$formatVersion');
  }
  final pluginId = '${header['pluginId'] ?? ''}'.trim();
  final pkgVersion = '${header['version'] ?? ''}'.trim();
  if (pluginId.isEmpty || pkgVersion.isEmpty) {
    throw const FormatException('模块包头缺少 pluginId 或 version');
  }
  // 头部 module.id 声明与 type='module' 载荷必须成对出现——
  // 只声明没载荷、或有载荷没声明，都不是完整的模块包。
  var moduleId = '';
  final rawModule = header['module'];
  if (rawModule is Map) {
    moduleId = '${rawModule['id'] ?? ''}'.trim();
  }
  final rawPayloads = header['payloads'];
  if (rawPayloads is! List) {
    throw const FormatException('模块包没有任何载荷');
  }
  final files = <String, List<int>>{};
  final moduleFiles = <String>[];
  for (final raw in rawPayloads) {
    if (raw is! Map) {
      throw const FormatException('模块包载荷登记不合法');
    }
    final type = '${raw['type'] ?? ''}'.trim();
    final name = '${raw['name'] ?? ''}'.trim();
    final offset = (raw['offset'] as num?)?.toInt() ?? -1;
    final length = (raw['length'] as num?)?.toInt() ?? -1;
    final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    if (name.isEmpty ||
        offset < headerEnd ||
        length < 0 ||
        offset + length > bytes.length - 32) {
      throw FormatException('模块包载荷范围不对：$name');
    }
    final payload = bytes.sublist(offset, offset + length);
    if (sha.isEmpty || sha256.convert(payload).toString() != sha) {
      throw FormatException('模块包载荷校验失败：$name');
    }
    if (type == 'module') {
      moduleFiles.add(name);
      files['$fxpModuleDir/$name'] = payload;
    }
  }
  if (moduleId.isEmpty) {
    throw const FormatException('模块包缺少 module.id 声明');
  }
  if (!fxpKnownModuleIds.contains(moduleId)) {
    throw FormatException(
      '暂不支持的模块：$moduleId（本版本只认 ${fxpKnownModuleIds.join('/')} 模块）',
    );
  }
  if (moduleFiles.isEmpty) {
    throw const FormatException('模块包没有任何模块文件');
  }
  if (!moduleFiles.contains('module.json')) {
    throw const FormatException('模块包缺少 module.json 清单');
  }
  for (final name in moduleFiles) {
    if (name.startsWith('/') || name.split('/').contains('..')) {
      throw FormatException('模块包文件名不合法：$name');
    }
  }
  return FxpModulePackage(
    pluginId: pluginId,
    name: '${header['name'] ?? pluginId}',
    version: pkgVersion,
    moduleId: moduleId,
    moduleFiles: moduleFiles,
    files: files,
  );
}

/// 模块包解析结果（头部身份 + 模块声明 + 已全验的模块文件）。
class FxpModulePackage {
  const FxpModulePackage({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.moduleId,
    required this.moduleFiles,
    required this.files,
  });

  final String pluginId;
  final String name;
  final String version;

  /// 头部 module 声明的模块 id（已过 [fxpKnownModuleIds] 认领）。
  final String moduleId;

  /// 模块载荷文件名表（相对 [fxpModuleDir]，可带子路径如
  /// py/missav.py），必含 module.json。
  final List<String> moduleFiles;

  /// 模块文件内容（键 `$fxpModuleDir/<name>`，逐段哈希已验）。
  final Map<String, List<int>> files;
}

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

  /// 装一个模块包（字节入口）：自解析包头（不走站点链）后
  /// 走 [install]。
  static Future<({int sources, int files})> installFromBytes(
    List<int> bytes,
  ) async {
    return install(package: parseFxpModulePackage(bytes));
  }

  /// 装一个模块包（文件入口，本地直装/市场下载落盘共用）。
  static Future<({int sources, int files})> installFromFile(
    File file,
  ) async {
    return installFromBytes(await file.readAsBytes());
  }

  /// 装一个已解析的模块包：验明 module.json 与头部声明
  /// 一致 → 文件落盘 → py 源登记 → 落账。回登记上的源数
  /// 与落盘文件数。任一步失败抛 FormatException（中文
  /// 原因），调用方如实报。海阔模块（hiker）无 py 源：只
  /// 落盘 + 落账，规则文件随模块目录在位（本树无海阔引擎
  /// 消费端，不冒充已接通）。
  static Future<({int sources, int files})> install({
    required FxpModulePackage package,
  }) async {
    final pluginId = package.pluginId;
    final moduleId = package.moduleId;
    final jsonBytes = package.files['$fxpModuleDir/module.json'];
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
    for (final name in package.moduleFiles) {
      final bytes = package.files['$fxpModuleDir/$name'];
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
      final bytes = package.files['$fxpModuleDir/${source.file}'];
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
      version: package.version,
      files: package.moduleFiles,
      sourceIds: sourceIds,
      installedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _writeLedger(records);
    return (sources: sourceIds.length, files: landed);
  }

  /// 卸载一个模块包：摘登记源 → 删落盘目录 → 销账 → 触发
  /// 内置对账把被顶替的内置种子行补回（fail-soft：对账失败
  /// 不挡卸载，下次启动对账自会补齐）。回实际摘掉的源数；
  /// 没装过回 -1（调用方据此给文案）。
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
    try {
      await BuiltinStations.instance.syncBuiltinStations();
    } catch (_) {
      // 对账 fail-soft 在其内部已兜底，这里再包一层防意外
      // 异常拖住卸载收尾。
    }
    return removed;
  }
}
