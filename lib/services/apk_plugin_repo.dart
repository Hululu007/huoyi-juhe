import 'dart:convert';
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'apk_plugin_stations.dart';
import 'core_market.dart';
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
/// 字段（现行 "fxp1"），缺省按 "fxp1"；zip/APK 只是壳子内部的存量
/// 迁移通道、不进索引、不作分发格式。2026-12-04 三端统一市场
/// 规格补一条：声明了其它格式的条目解析侧**不再跳过**——照常
/// 进列表、以红点＋中文原因明示装不了（格式门不变，只是把
/// 「不认」摆到明面上，不许静默丢条目）。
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

/// DS 条目在凡人里的兼容判定（用户 2026-12-03 20:47 定版：
/// 插件市场条目带兼容标记——本 App 能用的绿点、不能用的
/// 红点，红点点开给中文原因）。判定走载荷实质、不按条目
/// 自称的标签：apk 型是零耦合独立应用（绿）；import/server/
/// source 型长在 DS 的服务宿主与源桥上，凡人没有对应件
/// （红，原因逐类写死在解析里）。
enum DsEntryCompat { usable, blocked }

/// DS 市场登记格式的应用条目（2026-12-03 DS 应用插件适配）：
/// 共用仓 index 里混排着 DS 市场原样条目（`id + md5 + type /
/// category` 登记，与凡人 fxp1 条目两套格式）。本模型收
/// `category=app` 与 `category=env` 两类：app 的 apk 型解析
/// 为可用条目（点装走系统安装器，见 DsAppInstaller）；其余
/// 类型与 env 类目解析为红点条目——可见、点开只出中文原因、
/// 不出安装动作（见 [blockReason]；env 的原因指路引擎区）。
class DsMarketEntry {
  const DsMarketEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.url,
    required this.md5,
    required this.compat,
    this.type = '',
    this.blockReason = '',
    this.size = 0,
    this.pkg,
    this.delisted = false,
  });

  /// DS 索引里的条目 id（如 aigw、lemuroid、frp）。
  final String id;
  final String name;
  final String version;

  /// DS 登记的原始 type（apk/import/server/source/live）：
  /// 兼容判定按它走（见 dsCompatFor），界面分流点装通道
  /// （系统安装器 vs 资源包落盘）也按它与 id 区分。
  final String type;

  /// 已解析成绝对地址的下载 URL（口径同 ApkRepoEntry.url）。
  final Uri url;

  /// 索引登记的 md5（hex 小写）：DS 格式只有 md5 没有 sha256，
  /// 下载后按它校验（口径如实，强度弱于 fxp1 的 sha256）。
  final String md5;
  final int size;

  /// 安卓包名（条目声明了才有，如 dev.aigw.app）；本批只登记，
  /// 已装感知要动清单的 queries 声明、不在本批范围。
  final String? pkg;

  /// DS 侧下架标记：下架只隐藏市场展示、条目与包保留在仓里。
  /// 凡人市场同口径——解析保留、列表不摆（下架是 DS 自己的
  /// 展示决定，与兼容红绿点是两回事）。
  final bool delisted;

  /// 兼容判定：usable 绿点可点装；blocked 红点只出原因。
  final DsEntryCompat compat;

  /// 红点原因（compat=blocked 时非空，点卡时原样提示）。
  final String blockReason;

  bool get usable => compat == DsEntryCompat.usable;

  /// 游戏资源包（type=source 里的纯数据包，按 id 逐条圈定）：
  /// 点装走解压落盘通道（DsResourcePackStore），不走系统
  /// 安装器、也不是源码包那种红点。
  bool get isGamePack => type == 'source' && dsGamePackIds.contains(id);
}

/// 按载荷实质给一条 DS app 条目定兼容与原因（纯函数口径，
/// 与核查报告逐类结论一致）：
/// - apk：独立安卓应用，与凡人零耦合 → 可用；
/// - import：二进制服务，靠 DS 服务宿主拉子进程管启停探活；
/// - server：运行时服务，除宿主外还要 Node/PHP 运行时；
/// - source：源码/库包，靠 DS 本体的 Web 源桥或 QJS 库协议
///   （catlib 单独点名库协议，其余按 Web 源桥）；
/// - live 及其它未知类型：市场不直接装，给订阅口径原因。
/// DS 索引里两条游戏资源包的条目 id（type=source 里的纯数据
/// 包，与同类型的源码/库包按 id 逐条区分、不按 type 一刀切）：
/// 内容就是游戏 ROM/jar 文件、零代码零宿主依赖，凡人补一条
/// 解压落盘通道即可用（DsResourcePackStore），判绿点。
const Set<String> dsGamePackIds = {'nes-games', 'j2me-games'};

({DsEntryCompat compat, String reason}) dsCompatFor({
  required String id,
  required String type,
}) {
  if (type == 'source' && dsGamePackIds.contains(id)) {
    return (compat: DsEntryCompat.usable, reason: '');
  }
  switch (type) {
    case 'apk':
      return (compat: DsEntryCompat.usable, reason: '');
    case 'import':
      return (
        compat: DsEntryCompat.blocked,
        reason: '二进制服务插件，靠 DS 的服务宿主运行，凡人暂不支持',
      );
    case 'server':
      return (
        compat: DsEntryCompat.blocked,
        reason: '服务包，靠 DS 的服务宿主和 Node/PHP 运行时，凡人暂不支持',
      );
    case 'source':
      if (id == 'catlib') {
        return (
          compat: DsEntryCompat.blocked,
          reason: '引擎库包，靠 DS 的 QJS 库协议运行，凡人暂不支持',
        );
      }
      return (
        compat: DsEntryCompat.blocked,
        reason: '源码包，靠 DS 本体的 Web 源桥运行，凡人暂不支持',
      );
    default:
      return (
        compat: DsEntryCompat.blocked,
        reason: '这类 DS 插件凡人暂不支持',
      );
  }
}

/// 解析一条 DS 登记条目：收 `category=app` 与 `category=env`
/// 两类（2026-12-04 三端统一市场规格：条目一律可见、装不装
/// 明示把关，不许解析器静默丢条目——env 是运行时组件包，
/// 在凡人市场里以红点条目露出、原因指路引擎区，真安装走
/// engine_plugin_repo 的引擎链）；id/version/url/md5 缺一
/// 回 null（不整份失败）。类型判定走 [dsCompatFor]，不看
/// 条目自称标签之外的字段。
DsMarketEntry? _parseDsMarketEntry(Map raw, Uri base) {
  final category = '${raw['category'] ?? ''}'.trim();
  if (category != 'app' && category != 'env') return null;
  final id = '${raw['id'] ?? ''}'.trim();
  final version = '${raw['version'] ?? ''}'.trim();
  final urlText = '${raw['url'] ?? ''}'.trim();
  final md5 = '${raw['md5'] ?? ''}'.trim().toLowerCase();
  if (id.isEmpty || version.isEmpty || urlText.isEmpty || md5.isEmpty) {
    return null;
  }
  final url = urlText.startsWith('http://') || urlText.startsWith('https://')
      ? Uri.parse(urlText)
      : base.resolve(urlText);
  final pkg = '${raw['pkg'] ?? ''}'.trim();
  final type = '${raw['type'] ?? ''}'.trim();
  final verdict = category == 'env'
      ? (
          compat: DsEntryCompat.blocked,
          reason: '这是运行时组件包（引擎/运行时），不在市场这里装——下方「引擎插件」区有它的安装入口',
        )
      : dsCompatFor(id: id, type: type);
  return DsMarketEntry(
    id: id,
    name: '${raw['name'] ?? id}',
    version: version,
    url: url,
    md5: md5,
    type: type,
    size: (raw['size'] as num?)?.toInt() ?? 0,
    pkg: pkg.isEmpty ? null : pkg,
    delisted: raw['delisted'] == true,
    compat: verdict.compat,
    blockReason: verdict.reason,
  );
}

/// DS 应用条目在凡人市场实际可见的：摘掉 DS 侧已下架的，
/// 其余全列——绿点（可装）与红点（只出原因）都在内。
List<DsMarketEntry> visibleDsMarketEntries(List<DsMarketEntry> entries) => [
  for (final entry in entries)
    if (!entry.delisted) entry,
];

class ApkRepoIndex {
  const ApkRepoIndex({
    required this.name,
    required this.entries,
    this.dsEntries = const [],
    this.cores = const [],
  });

  final String name;
  final List<ApkRepoEntry> entries;

  /// 同一索引里 DS 登记格式的应用条目（category=app 全类型，
  /// 含红点条目），与 [entries] 分型存放；老索引没有这类
  /// 条目时为空。
  final List<DsMarketEntry> dsEntries;

  /// 顶层 `cores` 段的核心条目（imported core 上市场）。旧版壳的
  /// 解析器没有这一段，天然不可见；解析与点装见 core_market.dart。
  final List<CoreRepoEntry> cores;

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
  final dsEntries = <DsMarketEntry>[];
  final rawPlugins = decoded['plugins'];
  if (rawPlugins is List) {
    for (final raw in rawPlugins) {
      if (raw is! Map) continue;
      // DS 登记格式条目（有 id 没 pluginId）分流到 DS 应用
      // 解析：category=app 与 env 都收（绿点可装与红点只出
      // 原因都在内，判定见 dsCompatFor 与 _parseDsMarketEntry
      // 的 env 口径）。
      if (raw['pluginId'] == null && raw['id'] != null) {
        final dsEntry = _parseDsMarketEntry(raw, base);
        if (dsEntry != null) dsEntries.add(dsEntry);
        continue;
      }
      final pluginId = '${raw['pluginId'] ?? ''}'.trim();
      final version = '${raw['version'] ?? ''}'.trim();
      final urlText = '${raw['url'] ?? ''}'.trim();
      final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
      if (pluginId.isEmpty || version.isEmpty || urlText.isEmpty) {
        continue;
      }
      // 三端统一市场规格（2026-12-04）：条目一律可见、装不装
      // 明示把关——声明了非 fxp1 分发格式、或缺 sha256 校验
      // 登记的条目不再被解析器静默丢弃，照常进列表，由
      // fanrenBlockReasonOf 以红点＋中文原因把关（格式硬性
      // 条款不变：索引分发仍只认 fxp1，只是「不认」要明说）。
      final format = '${raw['format'] ?? 'fxp1'}'.trim();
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
          format: format,
          category: '${raw['category'] ?? ''}'.trim(),
        ),
      );
    }
  }
  return ApkRepoIndex(
    name: '${decoded['name'] ?? apkPluginRepoLabel}',
    entries: entries,
    dsEntries: dsEntries,
    cores: parseCoreRepoEntries(decoded['cores'], indexUrl: indexUrl),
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

/// 条目在凡人里是否可装：共用仓里混着海阔规则包
/// （com.fanren.plugin.hiker.*），凡人装载器没有对应装载路。
/// 2026-12-03 20:47 用户定版后口径变更：这类条目不再从市场
/// 列表摘掉，而是**可见＋红点**，点开给中文原因（见
/// [fanrenBlockReasonOf]，与装载器 parseFxpPackage 的拒装
/// 文案同口径）；本函数只答「能不能装」供标记与点装分流。
/// 模块包（com.fanren.plugin.module.*）不在此列：2026-12-05
/// 模块消费链回贴后（module_install.dart），自家模块条目走
/// 市场 module 分流点装，认不认由安装器按模块 id 白名单在
/// 装时判（与核心三道门「下载前/装时分层判」同形态）。
bool apkRepoEntrySupportedInFanren(ApkRepoEntry entry) =>
    fanrenBlockReasonOf(entry).isEmpty;

/// 红点原因（凡人格式条目）：可装回空串；不可装回中文原因，
/// 市场点卡时原样提示。判定顺序：分发格式 → 校验登记 →
/// 海阔专用包（与装载器拒装同口径）。
String fanrenBlockReasonOf(ApkRepoEntry entry) {
  if (entry.format != 'fxp1') {
    return '这个包的分发格式是「${entry.format}」，本机只认 fxp1 格式的包';
  }
  if (entry.sha256.isEmpty) {
    return '这条登记缺文件校验信息，暂时装不了';
  }
  if (entry.pluginId.contains('.hiker.')) {
    return '这是海阔规则包，凡人影视不支持安装这种包';
  }
  return '';
}

/// 仓库列表实际可见条目：只摘「已卸载隐藏」，其余全列——
/// 含已装的（界面标已装态）与装不了的鸿蒙专用包（红点＋
/// 点开给原因，见 fanrenBlockReasonOf）。
List<ApkRepoEntry> visibleApkRepoEntries(
  List<ApkRepoEntry> entries, {
  required Map<String, String> uninstalledVersions,
}) => [
  for (final entry in entries)
    if (!apkRepoEntryHiddenAfterUninstall(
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
       _customPackageFetcher = packageFetcher != null,
       _stations = stations ?? ApkPluginStations.instance;

  final String indexUrl;
  final ApkRepoIndexFetcher _indexFetcher;
  final ApkRepoPackageFetcher _packageFetcher;

  /// 是否注入了自定义整包取数（测试假包）：注入时下载走
  /// 字节路（取数方自备字节）；未注入的生产路走流式落盘
  /// （见 [downloadToTempFile]）。
  final bool _customPackageFetcher;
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

  /// 流式下载落盘（与数据库包 ActressDbMarketImport 同一
  /// 口径，2026-12-05 对齐）：边下边写文件边算 sha256，不
  /// 整包进内存、不设总时长上限——只有停滞超时（120 秒没
  /// 有新数据才判失败），慢网长下不误报。下完即验整包哈希
  /// （[expectedSha256] 非空时），不符抛中文原因；临时文件
  /// 的清理归调用方。
  static Future<void> _defaultFetchPackageToFile(
    Uri uri,
    File target,
    String expectedSha256,
  ) async {
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', uri));
      if (response.statusCode != 200) {
        throw FormatException('插件包下载失败（HTTP ${response.statusCode}）');
      }
      final hashAccumulator = AccumulatorSink<Digest>();
      final hashSink = sha256.startChunkedConversion(hashAccumulator);
      final out = target.openWrite();
      try {
        await for (final chunk in response.stream.timeout(
          const Duration(seconds: 120),
        )) {
          out.add(chunk);
          hashSink.add(chunk);
        }
      } finally {
        await out.close();
      }
      hashSink.close();
      if (expectedSha256.isNotEmpty &&
          hashAccumulator.events.single.toString() != expectedSha256) {
        throw const FormatException(
          '插件包校验失败：下载内容与仓库登记不一致，已取消安装',
        );
      }
    } finally {
      client.close();
    }
  }

  /// 拉索引并解析。失败抛中文 FormatException，调用方提示即可。
  Future<ApkRepoIndex> fetchIndex() async {
    final text = await _indexFetcher(Uri.parse(indexUrl));
    return parseApkRepoIndex(text, indexUrl: indexUrl);
  }

  /// 拉索引原文（市场 store 的缓存层用：缓存的是原文、解析
  /// 仍走 parseApkRepoIndex 同一口径，不另立第二份解析）。
  Future<String> fetchIndexText() => _indexFetcher(Uri.parse(indexUrl));

  /// 下载 → 校验 sha256 与索引一致 → 落临时文件（供仓库点装
  /// 向导用：下载完的文件再走安装向导的批量队列，仍汇到
  /// installFromFile 同一条链）。哈希不符直接抛、不留半成品；
  /// 调用方用完删临时文件所在目录。生产路走流式落盘
  /// （[_defaultFetchPackageToFile]：不整包进内存、无总时长
  /// 上限，治 34MB 级数据包慢网下 60 秒整包超时误报失败）；
  /// 注入了自定义取数的（测试）仍走字节路、校验口径不变。
  Future<File> downloadToTempFile(ApkRepoEntry entry) async {
    final tempDir = await Directory.systemTemp.createTemp('apk_plugin_repo');
    try {
      final tempFile = File('${tempDir.path}/package.exe');
      if (_customPackageFetcher) {
        final bytes = await _packageFetcher(entry.url);
        final actual = sha256.convert(bytes).toString();
        if (actual != entry.sha256) {
          throw const FormatException(
            '插件包校验失败：下载内容与仓库登记不一致，已取消安装',
          );
        }
        await tempFile.writeAsBytes(bytes, flush: true);
      } else {
        await _defaultFetchPackageToFile(entry.url, tempFile, entry.sha256);
      }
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
      // 非 fxp1 登记不走自动装新版（点装侧有红点原因，静默路
      // 不硬闯格式门）。
      if (entry.format != 'fxp1' || entry.sha256.isEmpty) continue;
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
