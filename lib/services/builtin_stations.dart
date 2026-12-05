import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'app_update.dart';
import 'live_sources.dart';
import 'source_registry.dart';
import 'zakatv_builtin.dart';

/// 新内置站注册（2026-11-30 阶段 1）：删除站点库体系后，包内
/// 站点改走「assets/stations/ 文件 + manifest.json 注册」——
/// py 蜘蛛与直播 m3u 清单以文件形态随包，jar 站只登记元数据
/// （jar 本体仍在 assets/jars/，见 zakatv_builtin.dart）。
///
/// 本文件职责：
/// 1. 读 assets/stations/manifest.json（行字段见
///    [BuiltinStationRow]）；
/// 2. py / m3u 文件从 rootBundle 拷落盘到
///    `<appSupport>/builtin_stations/code/`（sha256 戳判重，
///    内容没变不重写）；全量物化后另留整包戳（清单哈希＋包
///    版本＋逐文件大小/哈希），下程冷启验戳通过即直接复用
///    落盘文件，不再全量读资产算哈希（整包指纹快路）；
/// 3. 产登记行 [SourceEntry]：extra 与旧 buildSqlSiteEntries
///    逐键一致，仅 sqlManaged 改名 builtinManaged、bundled 改名
///    builtin，另加 internal 标记（演员库内部借用的行不在用户
///    分区/弹窗出列）；
/// 4. [BuiltinStations.syncBuiltinStations] 对账：只动
///    builtinManaged 行、保留用户 enabled、装载失败不撤行；
/// 5. 直播组装：manifest 直播行写进 [LiveSources.manifestSources]
///    （liveM3u 端点＝落盘文件路径，livePlatform 按 ext JSON
///    还原，逻辑自旧 site_library.dart 迁入）。

/// manifest 一行。
class BuiltinStationRow {
  const BuiltinStationRow({
    required this.id,
    required this.name,
    required this.zone,
    required this.contentType,
    required this.adult,
    required this.sort,
    required this.kind,
    this.file,
    this.className,
    this.jarAssetId,
    this.ext,
    this.internal = false,
  });

  /// 登记 id：py 站 `seed_<canon>`、jar 站 `jar:<资产>:<类名>`、
  /// 直播行用库内原 id（canon）。
  final String id;
  final String name;

  /// 分区：video/drama/novel/comic/audio/live。
  final String zone;
  final String contentType;
  final bool adult;
  final int sort;

  /// pyImport/legadoImport/jarImport/liveM3u/livePlatform。
  final String kind;

  /// py/m3u 的 assets 文件名（相对 assets/stations/，直播在
  /// live/ 子目录）；jar 行无文件。
  final String? file;
  final String? className;
  final String? jarAssetId;

  /// jar 行的小 ext 直带；livePlatform 行是还原 LiveSource 的
  /// ext JSON 全文。
  final String? ext;

  /// 演员库内部借用：建登记行供 clientFor 取客户端，但不在
  /// 用户分区/弹窗内置区出列。
  final bool internal;

  /// 归一裸 id（旧 sqlCanon 口径）：py 剥 seed_ 前缀，jar 取
  /// 类名段去 zaka 前缀小写，直播即原 id。
  String get canon {
    if (id.startsWith('seed_')) return id.substring('seed_'.length);
    if (id.startsWith('jar:')) {
      var tail = id.split(':').last.toLowerCase();
      if (tail.startsWith('zaka')) tail = tail.substring(4);
      return tail;
    }
    return id;
  }
}

/// 解析 manifest 文本（纯函数）：顶层数组，坏行跳过不整份失败。
List<BuiltinStationRow> parseBuiltinManifest(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! List) return const [];
  final out = <BuiltinStationRow>[];
  for (final raw in decoded) {
    if (raw is! Map) continue;
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) continue;
    final adultRaw = raw['adult'];
    out.add(
      BuiltinStationRow(
        id: id,
        name: '${raw['name'] ?? id}',
        zone: '${raw['zone'] ?? 'video'}',
        contentType: '${raw['contentType'] ?? 'video'}',
        adult: adultRaw == true || adultRaw == 1 || adultRaw == '1',
        sort: (raw['sort'] as num?)?.toInt() ?? 0,
        kind: '${raw['kind'] ?? ''}',
        file: (raw['file'] as String?)?.isNotEmpty == true
            ? raw['file'] as String
            : null,
        className: raw['className'] as String?,
        jarAssetId: raw['jarAssetId'] as String?,
        ext: raw['ext'] as String?,
        internal: raw['internal'] == true,
      ),
    );
  }
  return out;
}

/// jar 资产对位：jarAssetId（'jar:zakatv' 或 'zakatv'）→
/// (configId, asset 路径, md5)。md5 与 asset 取
/// zakatv_builtin.dart 的三 jar 常量表。（自旧
/// sqlJarSpecForAssetId 改名迁入，逻辑不变。）
({String configId, String asset, String md5}) builtinJarSpecForAssetId(
  String jarAssetId,
) {
  final id = jarAssetId.startsWith('jar:')
      ? jarAssetId.substring('jar:'.length)
      : jarAssetId;
  return switch (id) {
    'zakatv' => (
      configId: zakatvJarId,
      asset: zakatvJarAsset,
      md5: zakatvJarMd5,
    ),
    'youtube' => (
      configId: youtubeJarId,
      asset: youtubeJarAsset,
      md5: youtubeJarMd5,
    ),
    'one' => (configId: oneJarId, asset: oneJarAsset, md5: oneJarMd5),
    _ => (configId: id, asset: 'assets/jars/$id.jar', md5: ''),
  };
}

/// manifest 行 → 登记行（纯函数，落盘路径由调用方先行算好放进
/// [codePaths]：id → 本地代码文件路径）。extra 与旧
/// buildSqlSiteEntries 逐键一致，仅 sqlManaged→builtinManaged、
/// bundled→builtin，另加 internal 标记。直播行不建登记行。
List<SourceEntry> buildBuiltinSiteEntries(
  List<BuiltinStationRow> rows, {
  Map<String, String> codePaths = const {},
}) {
  final entries = <SourceEntry>[];
  for (final row in rows) {
    final contentType = row.contentType.isEmpty ? 'video' : row.contentType;
    switch (row.kind) {
      case 'pyImport':
      case 'legadoImport':
        final kind = row.kind == 'pyImport'
            ? SourceKind.pyImport
            : SourceKind.legadoImport;
        entries.add(
          SourceEntry(
            id: row.id,
            name: row.name,
            kind: kind,
            address: row.file ?? '',
            detail: '内置站',
            extra: {
              'path': codePaths[row.id] ?? '',
              'ext': row.ext ?? '',
              'contentType': contentType,
              'builtinManaged': true,
              'builtin': true,
              'canon': row.canon,
              'sqlCanon': row.canon,
              'isAdult': row.adult,
              'internal': row.internal,
              if (kind == SourceKind.legadoImport) 'hasExplore': true,
            },
          ),
        );
      case 'jarImport':
        final jar = builtinJarSpecForAssetId(row.jarAssetId ?? '');
        entries.add(
          SourceEntry(
            id: row.id,
            name: row.name,
            kind: SourceKind.jarImport,
            address: jar.asset,
            detail: '内置 jar · ${row.className ?? ''}',
            extra: {
              'configId': jar.configId,
              'className': row.className ?? '',
              'jarUrl': 'asset:${jar.asset}',
              'md5': jar.md5,
              'ext': row.ext ?? '',
              'contentType': contentType,
              'builtinManaged': true,
              'builtin': true,
              'canon': row.canon,
              'sqlCanon': row.canon,
              'isAdult': row.adult,
              'internal': row.internal,
            },
          ),
        );
      default:
        // 直播行与未知 kind 不建登记行：直播走 LiveSources 组装。
        break;
    }
  }
  return entries;
}

/// 按 ext JSON 还原平台型直播源（自旧 site_library.dart 的
/// liveSourceFromExtJson 原样迁入）。JSON 字段与 LiveSource
/// 对位：name/description/protocol(pingtai|list|api)/endpoints/
/// script/headers/epg/proxies/group/adult。解析不出端点返回 null。
LiveSource? liveSourceFromExtJson({
  required String siteId,
  required String fallbackName,
  required bool fallbackAdult,
  required String extJson,
}) {
  Object? decoded;
  try {
    decoded = jsonDecode(extJson);
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final endpoints = (decoded['endpoints'] as List?)
      ?.whereType<String>()
      .where((e) => e.isNotEmpty)
      .toList();
  if (endpoints == null || endpoints.isEmpty) return null;
  final protocolName = '${decoded['protocol'] ?? 'pingtai'}';
  final protocol = LiveProtocol.values.firstWhere(
    (p) => p.name == protocolName,
    orElse: () => LiveProtocol.pingtai,
  );
  final headersRaw = decoded['headers'];
  return LiveSource(
    id: siteId,
    name: '${decoded['name'] ?? fallbackName}',
    description: '${decoded['description'] ?? ''}',
    protocol: protocol,
    endpoints: endpoints,
    script: '${decoded['script'] ?? ''}',
    headers: headersRaw is Map
        ? headersRaw.map((k, v) => MapEntry(k.toString(), v.toString()))
        : const {},
    epg: '${decoded['epg'] ?? ''}',
    proxies: (decoded['proxies'] as List?)?.whereType<String>().toList() ??
        const [],
    group: '${decoded['group'] ?? ''}',
    adult: decoded['adult'] == true || fallbackAdult,
  );
}

class BuiltinStations {
  BuiltinStations._();

  static final BuiltinStations instance = BuiltinStations._();

  static const manifestAsset = 'assets/stations/manifest.json';
  static const stationsAssetDir = 'assets/stations';

  /// 测试接缝：非 null 时用注入的资产读取代替 rootBundle。
  static Future<String> Function(String asset)? debugAssetLoader;
  static Future<ByteData> Function(String asset)? debugAssetBytesLoader;

  /// 测试接缝：非 null 时用注入的支持目录代替 path_provider。
  static Future<Directory> Function()? debugSupportDirectoryProvider;

  /// 测试接缝：非 null 时用注入的包版本标记代替更新桥读数
  /// （整包指纹的包身份一段，见 _BundleStamp）。
  static Future<String> Function()? debugAppVersionProvider;

  List<BuiltinStationRow>? _rowsCache;

  /// manifest 原文的 sha256（整包指纹的清单一段）：随
  /// [manifest] 读入时一并算好，debugResetForTest 随行缓存
  /// 一起清。
  String? _manifestSha256;
  List<SourceEntry> _entries = const [];

  /// 本程装载是否失败（manifest 读不到/解析为空）：对账据此
  /// 保留存量 builtinManaged 行不撤（护栏，仿旧 sql 对账）。
  bool loadFailed = false;

  bool _loaded = false;
  Future<void>? _loadFlight;

  /// 已组装好的登记行（ensureLoaded 后可用）。
  List<SourceEntry> get entries => List.unmodifiable(_entries);

  Future<List<BuiltinStationRow>> manifest() async {
    final cached = _rowsCache;
    if (cached != null) return cached;
    final loader = debugAssetLoader;
    final text = loader != null
        ? await loader(manifestAsset)
        : await rootBundle.loadString(manifestAsset);
    _manifestSha256 = sha256.convert(utf8.encode(text)).toString();
    final rows = parseBuiltinManifest(text);
    _rowsCache = rows;
    return rows;
  }

  /// 当前安装包的版本标记（整包指纹的包身份一段）：包内资产
  /// 只随安装包变化，本项目发版纪律里 versionCode 逐版递增，
  /// 故「清单哈希＋版本标记＋落盘文件大小」能等价认出同一份
  /// 资产内容（见 _tryFastPath 的判据说明）。桥读不到时回
  /// 全零标记：同装同标记、升级必变（安卓桥恒可读）。
  Future<String> _appVersionTag() async {
    final provider = debugAppVersionProvider;
    if (provider != null) return provider();
    final version = await AppUpdateBridge.instance.currentVersion();
    return '${version.major}.${version.minor}.${version.patch}'
        '+${version.build}';
  }

  Future<ByteData> _assetBytes(String asset) {
    final loader = debugAssetBytesLoader;
    if (loader != null) return loader(asset);
    return rootBundle.load(asset);
  }

  Future<Directory> _supportDir() {
    final provider = debugSupportDirectoryProvider;
    if (provider != null) return provider();
    return getApplicationSupportDirectory();
  }

  /// 启动装载：读 manifest → py/m3u 文件拷落盘 → 产登记行 →
  /// 组装直播源。fail-soft：失败只置 [loadFailed]，不抛。
  Future<void> ensureLoaded() {
    final inFlight = _loadFlight;
    if (inFlight != null) return inFlight;
    final flight = _ensureLoadedImpl().whenComplete(() {
      _loadFlight = null;
    });
    _loadFlight = flight;
    return flight;
  }

  Future<void> _ensureLoadedImpl() async {
    if (_loaded) return;
    try {
      final rows = await manifest();
      if (rows.isEmpty) {
        loadFailed = true;
        return;
      }
      final support = await _supportDir();
      final codeDir = Directory('${support.path}/builtin_stations/code');
      // 有落盘文件的行（py/legado/m3u）先成表：整包指纹快路与
      // 全量物化路共用同一份（行 → 资产路径/落盘文件）对位。
      final fileRows = <({BuiltinStationRow row, String asset, File target})>[];
      for (final row in rows) {
        final file = row.file;
        if (file == null) continue;
        final isLive = row.kind == 'liveM3u';
        if (row.kind != 'pyImport' &&
            row.kind != 'legadoImport' &&
            !isLive) {
          continue;
        }
        final asset = isLive
            ? '$stationsAssetDir/live/$file'
            : '$stationsAssetDir/$file';
        final targetDir = isLive
            ? Directory('${codeDir.path}/live')
            : codeDir;
        fileRows.add((
          row: row,
          asset: asset,
          target: File('${targetDir.path}/$file'),
        ));
      }
      // 快路（整包指纹复用）：上一程全量物化留下的整包戳与
      // 当前包对得上、落盘文件逐个在位且大小无差，就直接认
      // 落盘文件、不再把全部资产字节读出来逐个算哈希（旧路
      // 每冷启全量读＋哈希约 41MB，其中直播 m3u 占 38MB，
      // 登记行要等全程跑完才产出——用户报的「每次打开都从
      // 头加载站点」）。判据是内容指纹三段：manifest 原文
      // sha256（清单变即失效）＋安装包版本标记（资产只随包
      // 变、版本逐版递增，包变即失效）＋逐文件落盘大小（文件
      // 被删/截断/换内容改大小即失效）；任一段对不上回全量
      // 路，绝不凭时间戳或恒真标记放行。
      var codePaths = await _tryFastPath(support, fileRows);
      if (codePaths == null) {
        codePaths = <String, String>{};
        final fingerprints = <String, ({int size, String sha256})>{};
        var allMaterialized = true;
        for (final item in fileRows) {
          final result = await _materialize(item.asset, item.target);
          if (result == null) {
            allMaterialized = false;
            continue;
          }
          codePaths[item.row.id] = result.path;
          fingerprints[item.row.id] = (
            size: result.size,
            sha256: result.sha256,
          );
        }
        // 全数落位成功才写整包戳：缺一站就不留戳，下一程仍
        // 走全量路把缺口补上，不让快路把残缺状态钉死。
        if (allMaterialized) {
          await _writeBundleStamp(support, fingerprints);
        }
      }
      _entries = buildBuiltinSiteEntries(rows, codePaths: codePaths);
      _assembleLiveSources(rows, codePaths);
      loadFailed = false;
      _loaded = true;
    } catch (_) {
      loadFailed = true;
    }
  }

  /// 整包戳文件：`<appSupport>/builtin_stations/bundle_stamp.json`。
  static File _bundleStampFile(Directory support) =>
      File('${support.path}/builtin_stations/bundle_stamp.json');

  /// 读整包戳并逐项验快路判据（见 _ensureLoadedImpl 快路注）：
  /// 全过回 id → 落盘路径，任一不过回 null 走全量路。戳文件
  /// 缺失/内容损坏/形态不对一律回 null——快路只是省事，验
  /// 不过就老实全量，绝不抛错挡装载。
  Future<Map<String, String>?> _tryFastPath(
    Directory support,
    List<({BuiltinStationRow row, String asset, File target})> fileRows,
  ) async {
    try {
      final stampFile = _bundleStampFile(support);
      if (!await stampFile.exists()) return null;
      final decoded = jsonDecode(await stampFile.readAsString());
      if (decoded is! Map) return null;
      if (decoded['manifestSha256'] != _manifestSha256) return null;
      if (decoded['appVersion'] != await _appVersionTag()) return null;
      final files = decoded['files'];
      if (files is! Map) return null;
      final codePaths = <String, String>{};
      for (final item in fileRows) {
        final record = files[item.row.id];
        if (record is! Map) return null;
        final size = (record['size'] as num?)?.toInt();
        if (size == null) return null;
        if (!await item.target.exists()) return null;
        if (await item.target.length() != size) return null;
        codePaths[item.row.id] = item.target.path;
      }
      return codePaths;
    } catch (_) {
      return null;
    }
  }

  /// 写整包戳（全量物化全数成功后）：记清单哈希、包版本标记
  /// 与逐文件（大小＋内容 sha256）。写失败不挡装载（下一程
  /// 无戳可验、自然走全量路）。
  Future<void> _writeBundleStamp(
    Directory support,
    Map<String, ({int size, String sha256})> fingerprints,
  ) async {
    try {
      final stampFile = _bundleStampFile(support);
      await stampFile.parent.create(recursive: true);
      await stampFile.writeAsString(
        jsonEncode({
          'manifestSha256': _manifestSha256,
          'appVersion': await _appVersionTag(),
          'files': {
            for (final entry in fingerprints.entries)
              entry.key: {
                'size': entry.value.size,
                'sha256': entry.value.sha256,
              },
          },
        }),
        flush: true,
      );
    } catch (_) {
      // 戳写不下只是下程多走一遍全量路，不算装载失败。
    }
  }

  /// asset 文件拷落盘：同目录留 `<file>.sha256` 戳，戳一致且
  /// 文件在则跳过。单文件失败回 null（只丢这一站，不整表归零）。
  /// 成功回落盘路径＋内容指纹（大小＋sha256），供整包戳登记。
  Future<({String path, int size, String sha256})?> _materialize(
    String asset,
    File target,
  ) async {
    try {
      final data = await _assetBytes(asset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      final hash = sha256.convert(bytes).toString();
      final stamp = File('${target.path}.sha256');
      if (await target.exists() && await stamp.exists()) {
        // 戳对得上还要核落盘大小：旧路只认戳，落盘文件被截断/
        // 损坏（戳完好）时会被原样放行、坏文件永远修不回来；
        // 大小对不上就走下面的重写（缓存损坏回退全量口径）。
        if ((await stamp.readAsString()).trim() == hash &&
            await target.length() == bytes.length) {
          return (path: target.path, size: bytes.length, sha256: hash);
        }
      }
      await target.parent.create(recursive: true);
      await target.writeAsBytes(bytes, flush: true);
      await stamp.writeAsString(hash, flush: true);
      return (path: target.path, size: bytes.length, sha256: hash);
    } catch (_) {
      return null;
    }
  }

  /// 直播组装：写 [LiveSources.manifestSources]（替代旧
  /// sqlSources 的位置与拼接序）。liveM3u 端点＝落盘文件路径；
  /// livePlatform 按 ext JSON 还原。
  void _assembleLiveSources(
    List<BuiltinStationRow> rows,
    Map<String, String> codePaths,
  ) {
    final sources = <LiveSource>[];
    for (final row in rows) {
      if (row.kind == 'liveM3u') {
        final path = codePaths[row.id];
        if (path == null) continue;
        sources.add(
          LiveSource(
            id: row.id,
            name: row.name,
            description: '内置直播清单 · 点开即播',
            protocol: LiveProtocol.list,
            endpoints: [path],
            group: row.name,
            adult: row.adult,
          ),
        );
      } else if (row.kind == 'livePlatform') {
        final extText = row.ext;
        if (extText == null) continue;
        final restored = liveSourceFromExtJson(
          siteId: row.id,
          fallbackName: row.name,
          fallbackAdult: row.adult,
          extJson: extText,
        );
        if (restored != null) sources.add(restored);
      }
    }
    LiveSources.manifestSources = sources;
  }

  Future<void>? _syncFlight;

  /// 内置站对账（公开口，并发共飞）：把 [entries] 与登记表里
  /// 现有 builtinManaged 行对账——只动 builtinManaged 行，
  /// 用户自导/插件行不碰；已有行的 enabled（用户开关）与后来
  /// 补的 extractedCategories 保留；本程装载失败且存量行非空
  /// 时保留存量行、不落盘清除（护栏，仿旧 _syncSqlSitesImpl）。
  Future<void> syncBuiltinStations() {
    final inFlight = _syncFlight;
    if (inFlight != null) return inFlight;
    final flight = _syncBuiltinStationsImpl().whenComplete(() {
      _syncFlight = null;
    });
    _syncFlight = flight;
    return flight;
  }

  /// 登记表 load() 尾链专用口：直接走对账本体、不走共飞口——
  /// 本体开头会 await 登记表 load()，若 load 尾链走共飞口，
  /// 对账在飞时 load 会等一程正在等 load 的对账，自等死锁
  /// （旧 syncSqlSites 同款纪律）。
  Future<void> syncBuiltinStationsForRegistryLoad() =>
      _syncBuiltinStationsImpl();

  Future<void> _syncBuiltinStationsImpl() async {
    try {
      final registry = SourceRegistry.instance;
      await registry.load();
      await ensureLoaded();
      final oldBuiltin = <String, SourceEntry>{
        for (final entry in registry.custom)
          if (entry.extra['builtinManaged'] == true) entry.id: entry,
      };
      if (loadFailed && oldBuiltin.isNotEmpty) {
        // 撤行护栏：包内 manifest 本程读失败——保留存量行原样。
        return;
      }
      // 模块包顶替中的 id（模块消费链装上同 id 模块行时，
      // 如演员库模块的 seed_missav）：对账跳过这些 id——
      // 模块行不是 builtinManaged、对账本就不动它；但若
      // 照常把内置行补回就会同 id 双行。模块卸载摘行后
      // 标记消失，下一程对账自动把内置行补回。
      final moduleHeldIds = <String>{
        for (final entry in registry.custom)
          if (entry.extra['moduleManaged'] == true) entry.id,
      };
      final wanted = <String, SourceEntry>{};
      final oldById = {for (final entry in registry.custom) entry.id: entry};
      for (final entry in _entries) {
        if (moduleHeldIds.contains(entry.id)) continue;
        final old = oldById[entry.id];
        var merged = entry;
        final extracted = old?.extra['extractedCategories'];
        if (extracted != null) {
          merged = SourceEntry(
            id: entry.id,
            name: entry.name,
            kind: entry.kind,
            address: entry.address,
            detail: entry.detail,
            enabled: entry.enabled,
            extra: {...entry.extra, 'extractedCategories': extracted},
          );
        }
        wanted[entry.id] =
            old != null && !old.enabled
                ? merged.copyWith(enabled: false)
                : merged;
      }
      var changed = oldBuiltin.length != wanted.length;
      if (!changed) {
        for (final item in wanted.entries) {
          final old = oldBuiltin[item.key];
          if (old == null ||
              old.name != item.value.name ||
              old.kind != item.value.kind ||
              old.address != item.value.address ||
              old.enabled != item.value.enabled ||
              !_builtinExtraEquals(old.extra, item.value.extra)) {
            changed = true;
            break;
          }
        }
      }
      if (!changed) return;
      await registry.applyBuiltinSync([
        for (final entry in registry.custom)
          if (entry.extra['builtinManaged'] != true) entry,
        ...wanted.values,
      ]);
    } catch (_) {
      // 对账失败不打断启动与选站；下次启动/打开弹窗会再对账。
    }
  }

  /// 对账 extra 比较：只比对账自己写的那批键，分类提取后来补
  /// 的 extractedCategories 不算变化。
  static bool _builtinExtraEquals(
    Map<String, dynamic> a,
    Map<String, dynamic> b,
  ) {
    const keys = [
      'path',
      'ext',
      'extPath',
      'contentType',
      'builtin',
      'builtinManaged',
      'canon',
      'sqlCanon',
      'isAdult',
      'internal',
      'hasExplore',
      'verifyNote',
      'configId',
      'className',
      'jarUrl',
      'md5',
    ];
    for (final key in keys) {
      if (a[key] != b[key]) return false;
    }
    return true;
  }

  /// 测试专用重置：清掉缓存与装载状态。生产代码不调。
  void debugResetForTest() {
    _rowsCache = null;
    _manifestSha256 = null;
    _entries = const [];
    loadFailed = false;
    _loaded = false;
    _loadFlight = null;
    _syncFlight = null;
  }
}
