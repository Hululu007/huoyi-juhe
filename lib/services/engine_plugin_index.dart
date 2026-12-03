import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'idj_plugin_store.dart';

/// 引擎插件索引解析（引擎外置第 0 步，2026-12-03）：三线共用仓
/// index.json 里除了凡人自有 fxp1 站点条目（见 apk_plugin_repo.dart
/// 的 parseApkRepoIndex），还混有 DS 格式条目（`id`/`type`/
/// `category`/`md5` 一套字段），现行解析器对它们整批跳过。本文件
/// 只补 DS 格式这一支的解析与可用性判定，fxp1 支一字不动。
///
/// DS 条目格式（以共用仓在架条目实物为准）：
/// ```json
/// {"id": "py", "name": "Python 爬虫引擎", "version": "1.2.4",
///  "type": "apk", "category": "env", "url": "packages/py.apk",
///  "size": 17060640, "md5": "<md5 hex>", "platforms": ["android"],
///  "abis": ["arm64-v8a"], "minApp": "1.1.11", "pkg": "可选包名",
///  "delisted": false, "author": "", "desc": "", "icon": "",
///  "tags": [], "changelog": ""}
/// ```
/// type 五值：apk / import / server / source / live；category 两
/// 值：env（引擎与运行时）/ app（独立应用）。凡人引擎路线硬约束
/// （研究批定案）：只走 apk 型通道（现代 targetSdk 下 import 型
/// 的数据目录 exec 路被 W^X 封死），且引擎包必须是凡人自有包名
/// ＋凡人自有钥同签——DS 自家条目（com.dsplayer.* 或无 pkg 登记）
/// 只解析备查，永不判为可装，见 [isFanrenOfficialEngine]。

/// DS 索引里的一条记录（轻量登记，字段与索引实物一一对应）。
class EnginePluginEntry {
  const EnginePluginEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.type,
    required this.category,
    required this.url,
    this.size = 0,
    this.md5 = '',
    this.sha256 = '',
    this.minApp = '',
    this.abis = const [],
    this.platforms = const [],
    this.pkg,
    this.delisted = false,
    this.author = '',
    this.desc = '',
    this.iconUrl,
    this.tags = const [],
    this.changelog = '',
  });

  /// 索引内 id（如 py / mpv）；与 fxp1 条目的 pluginId 不是一回事。
  final String id;
  final String name;

  /// 插件版本（DS 口径：与包内 plugin.json 的 pluginVersion 对应；
  /// 凡人引擎包的发包规矩是 APK versionName 与它同步升版，版本
  /// 协商按此值比，见 engine_plugin_manager.dart）。
  final String version;

  /// apk / import / server / source / live（原样保留，未知值不丢）。
  final String type;

  /// env / app（原样保留）。
  final String category;

  /// 已解析成绝对地址的下载 URL。
  final Uri url;
  final int size;

  /// 包文件 md5（hex 小写，DS 索引的登记口径）。
  final String md5;

  /// 包文件 sha256（hex 小写）：DS 索引无此字段，凡人自发条目可
  /// 附加登记，安装链优先用它校验（见引擎管理件）。
  final String sha256;

  /// 宿主最低版本（高于宿主版本时条目不可装、按钮置灰）。
  final String minApp;

  /// 适用 ABI 清单（空 = 不限）。
  final List<String> abis;

  /// 适用平台清单（如 ['android']；空 = 未登记）。
  final List<String> platforms;

  /// 安卓包名（apk 型条目登记；DS 的 py/mpv 条目未登记此字段）。
  final String? pkg;

  /// 下架标记：仅隐藏，不删条目。
  final bool delisted;
  final String author;
  final String desc;
  final Uri? iconUrl;
  final List<String> tags;
  final String changelog;

  bool get isApkType => type == 'apk';
  bool get isEnvCategory => category == 'env';
}

class EnginePluginIndex {
  const EnginePluginIndex({required this.name, required this.entries});

  final String name;
  final List<EnginePluginEntry> entries;

  EnginePluginEntry? byId(String id) {
    for (final entry in entries) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  EnginePluginEntry? byPackage(String packageName) {
    for (final entry in entries) {
      if (entry.pkg == packageName) return entry;
    }
    return null;
  }

  /// env 类目子集（引擎与运行时）。
  List<EnginePluginEntry> get envEntries =>
      [for (final entry in entries) if (entry.isEnvCategory) entry];
}

/// 解析共用仓索引里的 DS 格式条目（纯函数）：整份不是 JSON 对象
/// 抛 FormatException；fxp1 条目（带 pluginId）与缺 id/type 的
/// 残条跳过不整份失败。与 parseApkRepoIndex 喂同一份索引文本，
/// 两边各取各的形状，互不影响。
EnginePluginIndex parseEnginePluginIndex(
  String text, {
  required String indexUrl,
}) {
  final decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw const FormatException('仓库索引不是 JSON 对象');
  }
  final base = Uri.parse(indexUrl);
  Uri resolve(String text) => text.startsWith('http://') ||
          text.startsWith('https://')
      ? Uri.parse(text)
      : base.resolve(text);
  final entries = <EnginePluginEntry>[];
  final rawPlugins = decoded['plugins'];
  if (rawPlugins is List) {
    for (final raw in rawPlugins) {
      if (raw is! Map) continue;
      // fxp1 条目归 parseApkRepoIndex 管，这边只认 DS 形状。
      if (raw['pluginId'] != null) continue;
      final id = '${raw['id'] ?? ''}'.trim();
      final type = '${raw['type'] ?? ''}'.trim();
      final urlText = '${raw['url'] ?? ''}'.trim();
      if (id.isEmpty || type.isEmpty || urlText.isEmpty) continue;
      List<String> stringList(Object? value) => [
        if (value is List)
          for (final item in value)
            if ('$item'.trim().isNotEmpty) '$item'.trim(),
      ];
      final iconText = '${raw['icon'] ?? ''}'.trim();
      final pkgText = '${raw['pkg'] ?? ''}'.trim();
      entries.add(
        EnginePluginEntry(
          id: id,
          name: '${raw['name'] ?? id}',
          version: '${raw['version'] ?? ''}'.trim(),
          type: type,
          category: '${raw['category'] ?? ''}'.trim(),
          url: resolve(urlText),
          size: (raw['size'] as num?)?.toInt() ?? 0,
          md5: '${raw['md5'] ?? ''}'.trim().toLowerCase(),
          sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
          minApp: '${raw['minApp'] ?? ''}'.trim(),
          abis: stringList(raw['abis']),
          platforms: stringList(raw['platforms']),
          pkg: pkgText.isEmpty ? null : pkgText,
          delisted: raw['delisted'] == true,
          author: '${raw['author'] ?? ''}',
          desc: '${raw['desc'] ?? ''}',
          iconUrl: iconText.isEmpty ? null : resolve(iconText),
          tags: stringList(raw['tags']),
          changelog: '${raw['changelog'] ?? ''}',
        ),
      );
    }
  }
  return EnginePluginIndex(
    name: '${decoded['name'] ?? ''}',
    entries: entries,
  );
}

/// 版本归一化：剥掉 `+构建号` 后缀再比（DS 官方 1.2.6 修过的
/// 「构建后缀版本号误判更新」前科；现行 compareVersions 对
/// "1.0.207+212" 的第三段 int 解析会失败归零，不剥必误判）。
String normalizeEngineVersion(String version) {
  var text = version.trim();
  final plus = text.indexOf('+');
  if (plus >= 0) text = text.substring(0, plus);
  return text.trim();
}

/// 引擎版本比较（归一化后走全仓统一的 compareVersions 口径）。
int compareEngineVersions(String a, String b) =>
    IdjPluginManifest.compareVersions(
      normalizeEngineVersion(a),
      normalizeEngineVersion(b),
    );

/// 条目对当前宿主的可用性（纯判定，UI 与协商共用）。
enum EngineEntryAvailability {
  /// 可进入安装/协商流程。
  available,

  /// 已下架：列表里不出现。
  delisted,

  /// 平台不符（如 win32 条目出现在安卓宿主）。
  wrongPlatform,

  /// ABI 不符（如 32 位包出现在 64 位设备）。
  wrongAbi,

  /// 宿主版本低于条目 minApp：出现但置灰（DS 市场同口径）。
  hostTooOld,
}

EngineEntryAvailability evaluateEngineEntryAvailability(
  EnginePluginEntry entry, {
  required String hostVersion,
  String platform = 'android',
  String abi = '',
}) {
  if (entry.delisted) return EngineEntryAvailability.delisted;
  if (entry.platforms.isNotEmpty && !entry.platforms.contains(platform)) {
    return EngineEntryAvailability.wrongPlatform;
  }
  if (abi.isNotEmpty && entry.abis.isNotEmpty && !entry.abis.contains(abi)) {
    return EngineEntryAvailability.wrongAbi;
  }
  if (entry.minApp.isNotEmpty &&
      compareEngineVersions(entry.minApp, hostVersion) > 0) {
    return EngineEntryAvailability.hostTooOld;
  }
  return EngineEntryAvailability.available;
}

/// 当前设备的安卓 ABI 名（索引 abis 口径：arm64-v8a 等）；非安卓
/// 或识别不了回空串（判定侧按「不限」处理）。
String currentEngineAbi() {
  if (!Platform.isAndroid) return '';
  return switch (ffi.Abi.current()) {
    ffi.Abi.androidArm64 => 'arm64-v8a',
    ffi.Abi.androidArm => 'armeabi-v7a',
    ffi.Abi.androidX64 => 'x86_64',
    ffi.Abi.androidIA32 => 'x86',
    _ => '',
  };
}

/// 凡人自有引擎的身份登记（第 0 步定死的契约）：引擎包一律用
/// 凡人自有包名、凡人自有钥同签；后续步（MPV 第 1 步、Python
/// 第 3 步）发包必须照此登记，管理件只认这张表里的包名。
class FanrenEngineSpec {
  const FanrenEngineSpec({
    required this.kind,
    required this.packageName,
    required this.displayName,
  });

  /// 引擎种类（python / mpv；与索引 id 的对应不写死，认包名）。
  final String kind;

  /// 凡人自有包名。
  final String packageName;

  /// 界面显示名。
  final String displayName;
}

const List<FanrenEngineSpec> fanrenEngineSpecs = [
  FanrenEngineSpec(
    kind: 'python',
    packageName: 'com.fanren.engine.python',
    displayName: 'Python 引擎',
  ),
  FanrenEngineSpec(
    kind: 'mpv',
    packageName: 'com.fanren.engine.mpv',
    displayName: 'MPV 播放内核',
  ),
];

FanrenEngineSpec? fanrenEngineSpecForPackage(String packageName) {
  for (final spec in fanrenEngineSpecs) {
    if (spec.packageName == packageName) return spec;
  }
  return null;
}

/// 条目是否是「凡人官方引擎包」：env 类目＋apk 型＋包名在自有
/// 登记表内，三条全中才算。DS 自家条目（无 pkg 登记或包名是
/// com.dsplayer.*）永远为 false——它们只解析备查，不进安装链。
bool isFanrenOfficialEngine(EnginePluginEntry entry) =>
    entry.isEnvCategory &&
    entry.isApkType &&
    entry.pkg != null &&
    fanrenEngineSpecForPackage(entry.pkg!) != null;
