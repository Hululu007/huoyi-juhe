import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import '../src/rust/frb_generated.dart';
import 'app_update.dart';
import 'core_library_manager.dart';

/// 插件仓库索引里的「核心」条目（imported core 上市场，用户
/// 2026-12-03 19:43 令）：索引 JSON 顶层另开 `cores` 段，与 `plugins`
/// （站点包）并列。
///
/// 兼容过滤（结构性）：没有导入核心功能的旧版壳只解析 `plugins` 段，
/// 对 `cores` 段天然不可见、点不到；带功能的壳再经本文件的平台过滤
/// 与契约哈希前置校验两道闸。核心条目只由用户点装触发，**不进**
/// 站点包的静默自动对账（换核心必须经用户确认与重启，不许静默换）。
///
/// 条目格式已按三壳统一口径对齐（2026-12-04，规范全文见对比报告
/// `xiuxian_hmtomato_market_core_compare_20261204/REPORT.md`）：同一条目
/// 同时带两套历史字段名（id/pluginId、version/coreVersion、
/// platform/abi、frbHash/fingerprint），外加归属 `shell` 与最低壳版本
/// `shellCompat`。本解析器两套键都认；归属/版本门在点装时把关——
/// 格式三壳通读，装不装由门决定，不许为了通读拆门。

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
    this.shell = '',
    this.shellCompat = '',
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

  /// 核心归属壳标识（统一格式 `shell`，如 fanren / hongmeng-yingshi）。
  /// 非空且与本机壳不一致时点装前置拒绝——两条产品线的芯 FRB 桥哈希
  /// 恰好同值，桥面哈希分不出归属，归属以此字段为准。缺省（旧条目
  /// 无此字段）不拦，仍由 frbHash 与 shellCompat 两道门把关。
  final String shell;

  /// 最低壳版本要求（统一格式 `shellCompat`，如 `>=2026.12.19`，
  /// 逗号分隔多段）。缺省/为空 = 不挑壳版本。
  final String shellCompat;
}

/// 本机壳的归属标识，与条目 `shell` 字段对位。
const String currentCoreShellId = 'fanren';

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

/// 另一套口径的 ABI 名 → 本文件 platform 标识（统一格式里两个字段
/// 并存，此为只有 abi 时的兜底换算）。认不出的原样返回——与本机
/// platform 对不上，自然在可见过滤里落选，不误放行。
String corePlatformFromAbi(String abi) {
  return switch (abi.trim()) {
    'arm64-v8a' => 'android-arm64',
    'armeabi-v7a' => 'android-armv7',
    'x86_64' => 'android-x64',
    _ => abi.trim(),
  };
}

/// 版本串 → 可比较的数字段：兼容 `2026.12.02`、`20261202+5`、
/// `20261202`、`0.1.0` 四种写法（剥 `+构建号`；8 位纯数字按
/// 年月日切分）。解析不出回空列表。
List<int> coreVersionSegments(String raw) {
  var text = raw.trim();
  final plus = text.indexOf('+');
  if (plus >= 0) text = text.substring(0, plus);
  if (text.isEmpty) return const [];
  if (!text.contains('.') && RegExp(r'^\d{8}$').hasMatch(text)) {
    return [
      int.parse(text.substring(0, 4)),
      int.parse(text.substring(4, 6)),
      int.parse(text.substring(6, 8)),
    ];
  }
  final segments = <int>[];
  for (final part in text.split('.')) {
    final value = int.tryParse(part.trim());
    if (value == null) return const [];
    segments.add(value);
  }
  return segments;
}

int _compareVersionSegments(List<int> a, List<int> b) {
  final length = a.length > b.length ? a.length : b.length;
  for (var i = 0; i < length; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    if (av != bv) return av < bv ? -1 : 1;
  }
  return 0;
}

/// `shellCompat` 判定（与鸿蒙影视侧 coreShellCompatAllows 同口径）：
/// 空 = 不挑；逗号分隔多段、每段形如 `>=2026.12.19`，全段满足才
/// 放行；写了读不懂（格式坏/版本解析不出）按不放行——宁可拦下，
/// 不许猜着放行。
bool coreShellCompatAllows(String spec, String shellVersion) {
  final text = spec.trim();
  if (text.isEmpty) return true;
  final host = coreVersionSegments(shellVersion);
  if (host.isEmpty) return false;
  for (final rawPart in text.split(',')) {
    final part = rawPart.trim();
    if (part.isEmpty) continue;
    final match = RegExp(r'^(>=|<=|>|<|==|=)?\s*(\S+)$').firstMatch(part);
    if (match == null) return false;
    // 无运算符 = 精确等值（与鸿蒙影视侧同口径：其默认 op 为 ==）。
    final op = match.group(1) ?? '==';
    final target = coreVersionSegments(match.group(2)!);
    if (target.isEmpty) return false;
    final cmp = _compareVersionSegments(host, target);
    final ok = switch (op) {
      '>=' => cmp >= 0,
      '=' || '==' => cmp == 0,
      '<=' => cmp <= 0,
      '>' => cmp > 0,
      '<' => cmp < 0,
      _ => false,
    };
    if (!ok) return false;
  }
  return true;
}

/// cores 段一条被跳过条目的账（2026-12-04 三端统一市场规格：
/// 解析层不许静默丢条目——跳过要留账、市场里以不可装形态
/// 明示原因；校验本身不放松）。
class CoreRepoSkip {
  const CoreRepoSkip({required this.id, required this.name, required this.reason});

  /// 条目 id（登记缺失时为空串）。
  final String id;

  /// 条目名（登记缺失时为空串；核心名牌不许用 id 顶替，缺名
  /// 本身就是一条跳过原因）。
  final String name;

  /// 中文跳过原因（市场红点点开原样给用户看）。
  final String reason;
}

/// 解析索引顶层 `cores` 段（纯函数）：整段缺失/不是列表回空；
/// 单条缺 id/version/url/sha256/platform 的跳过，不整份失败。
/// 统一格式两套键都认：id↔pluginId、version↔coreVersion、
/// platform↔abi、frbHash↔fingerprint。`protocol` 非 frb 的条目
/// 不是 FRB 核心（如火蚁形态的 FFI 芯），整条跳过——那是另一种
/// 协议的芯，不归本导入链管。
List<CoreRepoEntry> parseCoreRepoEntries(
  Object? rawCores, {
  required String indexUrl,
}) =>
    parseCoreRepoEntriesDetailed(rawCores, indexUrl: indexUrl).entries;

/// 带跳过账的 cores 解析：与 [parseCoreRepoEntries] 同一校验
/// 口径（校验不放松），但每条被跳过的条目都回一条
/// [CoreRepoSkip]——`protocol` 非 frb（FFI 形态）、缺必填字段、
/// 缺核心名称（名牌不许 id 顶替）各记各的原因。市场层据此把
/// 被跳条目以红点不可装形态明示，设置页核心库等旧消费方仍
/// 走 [parseCoreRepoEntries] 只取可装条目。
({List<CoreRepoEntry> entries, List<CoreRepoSkip> skips})
parseCoreRepoEntriesDetailed(
  Object? rawCores, {
  required String indexUrl,
}) {
  if (rawCores is! List) return (entries: const [], skips: const []);
  final base = Uri.parse(indexUrl);
  final entries = <CoreRepoEntry>[];
  final skips = <CoreRepoSkip>[];
  for (final raw in rawCores) {
    if (raw is! Map) continue;
    final id = '${raw['id'] ?? raw['pluginId'] ?? ''}'.trim();
    final name = '${raw['name'] ?? ''}'.trim();
    final protocol = '${raw['protocol'] ?? ''}'.trim();
    if (protocol.isNotEmpty && protocol != 'frb') {
      skips.add(
        CoreRepoSkip(
          id: id,
          name: name,
          reason: '这是 ${protocol.toUpperCase()} 形态的核心，本机是 FRB 壳，装不了',
        ),
      );
      continue;
    }
    final version = '${raw['version'] ?? raw['coreVersion'] ?? ''}'.trim();
    final urlText = '${raw['url'] ?? ''}'.trim();
    final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    var platform = '${raw['platform'] ?? ''}'.trim();
    if (platform.isEmpty) {
      platform = corePlatformFromAbi('${raw['abi'] ?? ''}');
    }
    if (id.isEmpty ||
        version.isEmpty ||
        urlText.isEmpty ||
        sha.isEmpty ||
        platform.isEmpty) {
      skips.add(
        CoreRepoSkip(
          id: id,
          name: name,
          reason: '这条核心登记不全（缺 id/版本/地址/校验/平台中的一项），暂时装不了',
        ),
      );
      continue;
    }
    if (name.isEmpty) {
      skips.add(
        CoreRepoSkip(
          id: id,
          name: '',
          reason: '这条核心没登记名称，暂时装不了',
        ),
      );
      continue;
    }
    final url = urlText.startsWith('http://') || urlText.startsWith('https://')
        ? Uri.parse(urlText)
        : base.resolve(urlText);
    entries.add(
      CoreRepoEntry(
        id: id,
        name: name,
        version: version,
        url: url,
        sha256: sha,
        platform: platform,
        frbHash: (raw['frbHash'] as num?)?.toInt() ??
            (raw['fingerprint'] as num?)?.toInt(),
        size: (raw['size'] as num?)?.toInt() ?? 0,
        updatedAt: '${raw['updatedAt'] ?? ''}',
        shell: '${raw['shell'] ?? ''}'.trim(),
        shellCompat: '${raw['shellCompat'] ?? ''}'.trim(),
      ),
    );
  }
  return (entries: entries, skips: skips);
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
    Future<String> Function()? shellVersion,
  }) : _manager = manager ?? CoreLibraryManager.instance,
       _packageFetcher = packageFetcher ?? _defaultFetchPackage,
       _shellFrbHash =
           shellFrbHash ?? (() => RustLib.instance.rustContentHash),
       _shellVersion = shellVersion ?? _defaultShellVersion;

  final CoreLibraryManager _manager;
  final CorePackageFetcher _packageFetcher;
  final int Function() _shellFrbHash;
  final Future<String> Function() _shellVersion;

  /// 本机壳版本（点分三段）：走现行 AppUpdateBridge 的 appInfo 通道。
  /// 桥缺失时回 0.0.0，点装链按「版本未知」跳过 shellCompat 门
  /// （仍有归属门/frbHash 门/导入链契约关把关，不裸奔）。
  static Future<String> _defaultShellVersion() async {
    final version = await AppUpdateBridge.instance.currentVersion();
    return version.toString();
  }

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
    // 前置校验零（下载前）：归属门。统一格式的 `shell` 非空且不是
    // 本机壳 → 不是给本壳的芯，直接拒。两条产品线的芯 FRB 桥哈希
    // 恰好同值（都是 107169241），哈希门分不出归属，必须先过此门；
    // 旧条目无 shell 字段时跳过此门，靠后面两道门把关。
    if (entry.shell.isNotEmpty && entry.shell != currentCoreShellId) {
      throw FormatException(
        '该核心与当前 App 不兼容：这是「${entry.shell}」的核心，'
        '本机是「$currentCoreShellId」，已取消安装',
      );
    }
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
    // 前置校验二（下载前）：最低壳版本（shellCompat，与鸿蒙影视侧
    // 同口径）。本机版本未知（桥缺失回 0.0.0）时跳过此门。
    if (entry.shellCompat.isNotEmpty) {
      final shellVersion = await _shellVersion();
      final segments = coreVersionSegments(shellVersion);
      final versionKnown =
          segments.isNotEmpty && segments.any((value) => value != 0);
      if (versionKnown &&
          !coreShellCompatAllows(entry.shellCompat, shellVersion)) {
        throw FormatException(
          '该核心与当前 App 版本不兼容：核心要求壳版本 '
          '${entry.shellCompat}，当前 App 版本 $shellVersion，已取消安装',
        );
      }
    }
    final bytes = await _packageFetcher(entry.url);
    // 前置校验三：sha256 与索引登记一致才准进导入链（与站点包同口径）。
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
