import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'apk_plugin_stations.dart';
import 'idj_plugin_store.dart';

/// APK 站点插件远程仓库（用户 2026-11-30 20:14 定版：插件走远程
/// 仓库分发，不要用户手动找文件；本地选文件装保留作兜底入口）。
///
/// 仓库形态沿 moytv 插件索引路子另立 index.json，地址常量写死在
/// 程序里、界面不显示明文（与 idj 的 idjBuiltInSubscriptionUrl
/// 同落法，只显示仓库名）。
///
/// 索引格式（本批定死）：
/// ```json
/// {
///   "name": "凡人APK站点插件仓库",
///   "plugins": [
///     {"pluginId": "com.fanren.plugin.py.chaoliu", "name": "潮流AV",
///      "version": "1.0.0", "url": "packages/chaoliu.exe", "format": "fxp1",
///      "sha256": "<apk sha256 hex>", "size": 123456, "stations": 1,
///      "updatedAt": "2026-11-30"}
///   ]
/// }
/// ```
/// url 口径定死：以 http(s):// 开头按绝对地址用；否则是相对索引
/// 地址所在目录的相对路径，按索引 URL 解析。一站一包：索引逐包
/// 列条目，pluginId 与包内清单 pluginId 必须一致。**分发包只用
/// 自有 .exe 格式**（2026-11-30 20:20/20:22 定版硬性条款：不用
/// 任何可被安卓系统安装器接管的容器或扩展名）：条目可带 `format`
/// 字段（现行 "fxp1"），缺省按 "fxp1"；声明了其它格式的条目
/// 解析侧直接跳过——索引只列 .exe，zip/APK 只是壳子内部的存量
/// 迁移通道、不进索引、不作分发格式。
///
/// 老规矩三条（用户 2026-11-27 定版，本文件与插件管理面共同落实）：
/// ① 装过的包在索引里出现更高 version 时静默覆盖装新版（保
///    enabled），界面不出现任何「更新」字样；
/// ② 卸载走长按（仓库区/已装列表至少一处，见插件管理面）；
/// ③ 卸载过的包在仓库列表隐藏：本地留 pluginId→卸载时 version
///    记录（见 ApkPluginStations.readUninstalledVersions），仅当
///    索引 version 高于记录版本才重新出现。

/// 内置仓库索引地址（已建仓：hoyittvggfh45/fanren-apk-plugins
/// 公开仓，2026-12-01 随 20261130+3 发版落地，首批 11 个已验
/// 站点包在架；路径已实拉核对）。
const String apkPluginRepoIndexUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

/// 仓库在界面上的显示名（只给名、不给地址）。
const String apkPluginRepoLabel = '凡人站点插件仓库';

/// 索引一条 = 一个独立站点包。
class ApkRepoEntry {
  const ApkRepoEntry({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.url,
    required this.sha256,
    this.size = 0,
    this.stations = 0,
    this.updatedAt = '',
    this.format = 'fxp1',
    this.category = '',
  });

  final String pluginId;
  final String name;

  /// 版本（升级判定以此与已装版本比对）。
  final String version;

  /// 已解析成绝对地址的下载 URL。
  final Uri url;

  /// apk 文件 sha256（hex 小写）：下载后先验它再走安装链。
  final String sha256;
  final int size;
  final int stations;
  final String updatedAt;

  /// 包格式登记（"fxp1"；缺省兼容同值，装载器按魔数嗅探不靠它）。
  final String format;

  /// 索引登记的类目（站点包缺省空；数据包登记「数据」、数据
  /// 库包登记「数据库」——市场面据此把数据库条目单独成组、
  /// 单独走下载导入路，见 plugin_zone_view）。
  final String category;
}

class ApkRepoIndex {
  const ApkRepoIndex({required this.name, required this.entries});

  final String name;
  final List<ApkRepoEntry> entries;

  ApkRepoEntry? byPluginId(String pluginId) {
    for (final entry in entries) {
      if (entry.pluginId == pluginId) return entry;
    }
    return null;
  }
}

/// 解析仓库索引（纯函数）：整份不是 JSON 对象抛 FormatException；
/// 单条缺 pluginId/version/url/sha256 的跳过不整份失败。
ApkRepoIndex parseApkRepoIndex(String text, {required String indexUrl}) {
  final decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw const FormatException('仓库索引不是 JSON 对象');
  }
  final base = Uri.parse(indexUrl);
  final entries = <ApkRepoEntry>[];
  final rawPlugins = decoded['plugins'];
  if (rawPlugins is List) {
    for (final raw in rawPlugins) {
      if (raw is! Map) continue;
      final pluginId = '${raw['pluginId'] ?? ''}'.trim();
      final version = '${raw['version'] ?? ''}'.trim();
      final urlText = '${raw['url'] ?? ''}'.trim();
      final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
      if (pluginId.isEmpty || version.isEmpty || urlText.isEmpty ||
          sha.isEmpty) {
        continue;
      }
      // 分发格式硬性条款：索引只列 .exe；声明了非 fxp1 格式的
      // 条目不进列表（缺省字段按 fxp1 兼容）。
      final format = '${raw['format'] ?? 'fxp1'}'.trim();
      if (format != 'fxp1') continue;
      final url = urlText.startsWith('http://') ||
              urlText.startsWith('https://')
          ? Uri.parse(urlText)
          : base.resolve(urlText);
      entries.add(
        ApkRepoEntry(
          pluginId: pluginId,
          name: '${raw['name'] ?? pluginId}',
          version: version,
          url: url,
          sha256: sha,
          size: (raw['size'] as num?)?.toInt() ?? 0,
          stations: (raw['stations'] as num?)?.toInt() ?? 0,
          updatedAt: '${raw['updatedAt'] ?? ''}',
          format: '${raw['format'] ?? 'fxp1'}',
          category: '${raw['category'] ?? ''}'.trim(),
        ),
      );
    }
  }
  return ApkRepoIndex(
    name: '${decoded['name'] ?? apkPluginRepoLabel}',
    entries: entries,
  );
}

/// 索引版本是否高于已装版本（自动覆盖装的判定，纯函数）。
bool apkRepoUpdateAvailable({
  required String installedVersion,
  required String indexVersion,
}) =>
    IdjPluginManifest.compareVersions(indexVersion, installedVersion) > 0;

/// 「已卸载隐藏」判定（与 idj 的 marketEntryHiddenAfterUninstall
/// 同口径）：有已卸载记录且索引版本不高于卸载时版本 → 隐藏；
/// 索引出了更高版本 → 重新出现。
bool apkRepoEntryHiddenAfterUninstall({
  required String indexVersion,
  required String? uninstalledVersion,
}) {
  if (uninstalledVersion == null) return false;
  return IdjPluginManifest.compareVersions(indexVersion, uninstalledVersion) <=
      0;
}

/// 条目在凡人里是否可装（2026-12-03 瘦身步骤 2 顺手堵）：共用
/// 仓里混着鸿蒙专用的模块包（com.fanren.plugin.module.*）与
/// 海阔规则包（com.fanren.plugin.hiker.*），它们满足凡人索引
/// 格式会出现在凡人市场列表里，但凡人装载器没有对应装载路，
/// 点装必失败——市场层直接不摆。真有点装到（侧载/旧版列表），
/// 装载器也会给明确中文原因（见 parseFxpPackage）。
bool apkRepoEntrySupportedInFanren(ApkRepoEntry entry) =>
    !entry.pluginId.contains('.module.') &&
    !entry.pluginId.contains('.hiker.');

/// 仓库列表实际可见条目：摘「已卸载隐藏」与「凡人装不了的
/// 鸿蒙专用包」，其余（含已装的，界面标已装态）全列。
List<ApkRepoEntry> visibleApkRepoEntries(
  List<ApkRepoEntry> entries, {
  required Map<String, String> uninstalledVersions,
}) => [
  for (final entry in entries)
    if (apkRepoEntrySupportedInFanren(entry) &&
        !apkRepoEntryHiddenAfterUninstall(
          indexVersion: entry.version,
          uninstalledVersion: uninstalledVersions[entry.pluginId],
        ))
      entry,
];

typedef ApkRepoIndexFetcher = Future<String> Function(Uri uri);
typedef ApkRepoPackageFetcher = Future<List<int>> Function(Uri uri);

/// 仓库客户端：拉索引 / 下载安装 / 静默对账新版。网络层可注入
/// （测试用假索引/假包，不真联网）。
class ApkPluginRepo {
  ApkPluginRepo({
    ApkRepoIndexFetcher? indexFetcher,
    ApkRepoPackageFetcher? packageFetcher,
    ApkPluginStations? stations,
    this.indexUrl = apkPluginRepoIndexUrl,
  }) : _indexFetcher = indexFetcher ?? _defaultFetchIndex,
       _packageFetcher = packageFetcher ?? _defaultFetchPackage,
       _stations = stations ?? ApkPluginStations.instance;

  final String indexUrl;
  final ApkRepoIndexFetcher _indexFetcher;
  final ApkRepoPackageFetcher _packageFetcher;
  final ApkPluginStations _stations;

  static Future<String> _defaultFetchIndex(Uri uri) async {
    final response = await http
        .get(uri)
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw FormatException('仓库索引拉取失败（HTTP ${response.statusCode}）');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  static Future<List<int>> _defaultFetchPackage(Uri uri) async {
    final response = await http
        .get(uri)
        .timeout(const Duration(seconds: 60));
    if (response.statusCode != 200) {
      throw FormatException('插件包下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  /// 拉索引并解析。失败抛中文 FormatException，调用方提示即可。
  Future<ApkRepoIndex> fetchIndex() async {
    final text = await _indexFetcher(Uri.parse(indexUrl));
    return parseApkRepoIndex(text, indexUrl: indexUrl);
  }

  /// 下载 → 校验 sha256 与索引一致 → 落临时文件（供仓库点装
  /// 向导用：下载完的文件再走安装向导的批量队列，仍汇到
  /// installFromFile 同一条链）。哈希不符直接抛、不留半成品；
  /// 调用方用完删临时文件所在目录。
  Future<File> downloadToTempFile(ApkRepoEntry entry) async {
    final bytes = await _packageFetcher(entry.url);
    final actual = sha256.convert(bytes).toString();
    if (actual != entry.sha256) {
      throw const FormatException('插件包校验失败：下载内容与仓库登记不一致，已取消安装');
    }
    final tempDir = await Directory.systemTemp.createTemp('apk_plugin_repo');
    try {
      final tempFile = File('${tempDir.path}/package.exe');
      await tempFile.writeAsBytes(bytes, flush: true);
      return tempFile;
    } catch (_) {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
      rethrow;
    }
  }

  /// 下载 → 校验 → 落临时文件 → 走 installFromFile 同一安装链
  /// （不另写第二条）。临时文件无论成败都删。
  Future<ApkPluginInstall> installFromRepo(
    ApkRepoEntry entry, {
    void Function(ApkInstallProgress progress)? onProgress,
    ApkInstallCancelToken? cancelToken,
  }) async {
    final tempFile = await downloadToTempFile(entry);
    try {
      return await _stations.installFromFile(
        tempFile,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    } finally {
      final tempDir = tempFile.parent;
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  }

  /// 静默对账新版：已装包在索引里有更高 version 的逐个覆盖装
  /// （installFromApk 本身保 enabled），单个失败不拦其余、不抛。
  /// 返回实际装上新版的 pluginId 清单（只供日志/测试，界面不展示
  /// 任何「更新」字样）。
  Future<List<String>> autoUpdateInstalled(
    ApkRepoIndex index, {
    void Function(String pluginId, ApkInstallProgress progress)? onProgress,
  }) async {
    final updated = <String>[];
    final accounts = await _stations.listInstalled();
    for (final account in accounts) {
      final entry = index.byPluginId(account.pluginId);
      if (entry == null) continue;
      if (!apkRepoUpdateAvailable(
        installedVersion: account.version,
        indexVersion: entry.version,
      )) {
        continue;
      }
      try {
        await installFromRepo(
          entry,
          onProgress: onProgress == null
              ? null
              : (progress) => onProgress(account.pluginId, progress),
        );
        updated.add(account.pluginId);
      } catch (error) {
        // 静默：失败只记日志、不打扰用户，留旧版下次拉索引再对账。
        debugPrint('站点插件静默装新版失败（${account.pluginId}）：$error');
      }
    }
    return updated;
  }

  /// 启动后后台检查（用户 2026-12-01 令「站点在线更新」）：拉一次
  /// 索引并对已装包静默对账新版。全程不抛、不弹窗、界面不出现
  /// 任何「更新」字样；失败只记日志。触发时机仅两处：本入口在
  /// 启动后由 main 挂一次，另一处是进插件仓库区段时的同一条
  /// 对账——不做高频轮询。
  Future<List<String>> checkForUpdatesSilently() async {
    try {
      final index = await fetchIndex();
      return await autoUpdateInstalled(index);
    } catch (error) {
      debugPrint('站点插件启动后台检查失败：$error');
      return const [];
    }
  }
}
