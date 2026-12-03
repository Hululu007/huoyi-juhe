import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import '../src/rust/frb_generated.dart';
import 'core_library_manager.dart';

/// 插件仓库索引里的「核心」条目（imported core 上市场，用户
/// 2026-12-03 19:43 令）：索引 JSON 顶层另开 `cores` 段，与 `plugins`
/// （站点包）并列。
///
/// 兼容过滤（结构性）：没有导入核心功能的旧版壳只解析 `plugins` 段，
/// 对 `cores` 段天然不可见、点不到；带功能的壳再经本文件的平台过滤
/// 与契约哈希前置校验两道闸。核心条目只由用户点装触发，**不进**
/// 站点包的静默自动对账（换核心必须经用户确认与重启，不许静默换）。

/// 本壳是否编译了导入核心功能。旧壳没有这段代码（见文件头注）；
/// 带功能的壳若将来要关停市场核心条目，改这一处。
const bool importedCoreFeatureEnabled = true;

/// 索引一条 = 一个可下载的核心文件（按平台分条）。
class CoreRepoEntry {
  const CoreRepoEntry({
    required this.id,
    required this.name,
    required this.version,
    required this.url,
    required this.sha256,
    required this.platform,
    this.frbHash,
    this.size = 0,
    this.updatedAt = '',
  });

  final String id;
  final String name;

  /// 展示与登记版本（构建来源的壳版本；兼容判定不看它，看 frbHash）。
  final String version;

  /// 已解析成绝对地址的下载 URL。
  final Uri url;

  /// 核心文件 sha256（hex 小写）：下载后先验它再走导入链。
  final String sha256;

  /// 平台标识（android-arm64 / windows-x64 / macos-arm64 / linux-x64…），
  /// 与本机不一致的条目不露出。
  final String platform;

  /// 该核心的 FRB 内容哈希（核心自报值）。与本机壳编译的哈希不一致
  /// 说明接口面对不上，点装时在下载前就拒绝（见 CoreMarketInstaller）。
  final int? frbHash;

  final int size;
  final String updatedAt;
}

/// 本机核心平台标识，与索引条目的 platform 对位。
String currentCorePlatformId() {
  if (Platform.isAndroid) {
    return switch (ffi.Abi.current()) {
      ffi.Abi.androidArm64 => 'android-arm64',
      ffi.Abi.androidArm => 'android-armv7',
      ffi.Abi.androidX64 => 'android-x64',
      _ => 'android',
    };
  }
  if (Platform.isWindows) return 'windows-x64';
  if (Platform.isMacOS) {
    return ffi.Abi.current() == ffi.Abi.macosArm64
        ? 'macos-arm64'
        : 'macos-x64';
  }
  if (Platform.isLinux) {
    return ffi.Abi.current() == ffi.Abi.linuxArm64 ? 'linux-arm64' : 'linux-x64';
  }
  if (Platform.isIOS) return 'ios';
  return 'unknown';
}

/// 解析索引顶层 `cores` 段（纯函数）：整段缺失/不是列表回空；
/// 单条缺 id/version/url/sha256/platform 的跳过，不整份失败。
List<CoreRepoEntry> parseCoreRepoEntries(
  Object? rawCores, {
  required String indexUrl,
}) {
  if (rawCores is! List) return const [];
  final base = Uri.parse(indexUrl);
  final entries = <CoreRepoEntry>[];
  for (final raw in rawCores) {
    if (raw is! Map) continue;
    final id = '${raw['id'] ?? ''}'.trim();
    final version = '${raw['version'] ?? ''}'.trim();
    final urlText = '${raw['url'] ?? ''}'.trim();
    final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    final platform = '${raw['platform'] ?? ''}'.trim();
    if (id.isEmpty ||
        version.isEmpty ||
        urlText.isEmpty ||
        sha.isEmpty ||
        platform.isEmpty) {
      continue;
    }
    final url = urlText.startsWith('http://') || urlText.startsWith('https://')
        ? Uri.parse(urlText)
        : base.resolve(urlText);
    entries.add(
      CoreRepoEntry(
        id: id,
        name: '${raw['name'] ?? id}',
        version: version,
        url: url,
        sha256: sha,
        platform: platform,
        frbHash: (raw['frbHash'] as num?)?.toInt(),
        size: (raw['size'] as num?)?.toInt() ?? 0,
        updatedAt: '${raw['updatedAt'] ?? ''}',
      ),
    );
  }
  return entries;
}

/// 市场实际可见的核心条目：功能未编译/关停 → 空；平台不一致 → 滤掉。
List<CoreRepoEntry> visibleCoreRepoEntries(
  List<CoreRepoEntry> entries, {
  String? platform,
}) {
  if (!importedCoreFeatureEnabled) return const [];
  final host = platform ?? currentCorePlatformId();
  return [for (final entry in entries) if (entry.platform == host) entry];
}

typedef CorePackageFetcher = Future<List<int>> Function(Uri uri);

/// 核心条目点装链：下载 → 两道前置校验 → 走现行导入链
/// （CoreLibraryManager.importCoreFile 的四关：格式/架构/落盘/FRB 契约），
/// 不另起一套。任一关不过抛中文错误，不落半成品。
class CoreMarketInstaller {
  CoreMarketInstaller({
    CoreLibraryManager? manager,
    CorePackageFetcher? packageFetcher,
    int Function()? shellFrbHash,
  }) : _manager = manager ?? CoreLibraryManager.instance,
       _packageFetcher = packageFetcher ?? _defaultFetchPackage,
       _shellFrbHash =
           shellFrbHash ?? (() => RustLib.instance.rustContentHash);

  final CoreLibraryManager _manager;
  final CorePackageFetcher _packageFetcher;
  final int Function() _shellFrbHash;

  static Future<List<int>> _defaultFetchPackage(Uri uri) async {
    final response = await http.get(uri).timeout(const Duration(seconds: 180));
    if (response.statusCode != 200) {
      throw FormatException('核心文件下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  /// 平台对应的核心文件扩展名（导入链按扩展名认平台）。
  static String _extensionFor(String platform) {
    if (platform.startsWith('windows')) return '.dll';
    if (platform.startsWith('macos')) return '.dylib';
    return '.so';
  }

  Future<CoreLibraryImportResult> install(CoreRepoEntry entry) async {
    // 前置校验一（下载前）：FRB 契约哈希。条目登记哈希与本机壳编译
    // 哈希不一致 = 接口面对不上，注定过不了导入链的契约关，先拒、
    // 不浪费下载，并把两个哈希都写进原因让用户看清。
    final listedHash = entry.frbHash;
    if (listedHash != null) {
      final shellHash = _shellFrbHash();
      if (listedHash != shellHash) {
        throw FormatException(
          '该核心与当前 App 接口不兼容：核心登记哈希 $listedHash 与本机壳哈希 '
          '$shellHash 不一致，已取消安装',
        );
      }
    }
    final bytes = await _packageFetcher(entry.url);
    // 前置校验二：sha256 与索引登记一致才准进导入链（与站点包同口径）。
    final actual = sha256.convert(bytes).toString();
    if (actual != entry.sha256) {
      throw const FormatException(
        '核心文件校验失败：下载内容与仓库登记不一致（sha256 不符），已取消安装',
      );
    }
    final tempDir = await Directory.systemTemp.createTemp('core_market');
    try {
      final tempFile = File(
        '${tempDir.path}/libfqapi_core${_extensionFor(entry.platform)}',
      );
      await tempFile.writeAsBytes(bytes, flush: true);
      return await _manager.importCoreFile(XFile(tempFile.path));
    } finally {
      if (await tempDir.exists()) await tempDir.delete(recursive: true);
    }
  }
}
