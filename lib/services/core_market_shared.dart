import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import '../src/rust/frb_generated.dart';
import 'app_update.dart';
import 'core_library_manager.dart';
import 'fxp/plugin_market_store.dart';

/// 内核市场的**第二通道**（换底段4 R8 收敛）：读三端共享仓索引
/// （fanren-apk-plugins，与插件市场同一份 index.json）顶层 `cores`
/// 段，与底自有 manifest 通道（core_market.dart）双通道并列。
///
/// 通道分工：manifest 通道是底 fqapi-core 仓的版本清单；共享通道是
/// 三端统一格式条目（同一条目两套键同值并存＋归属 `shell` 与最低
/// 壳版本 `shellCompat`）。两条通道的条目在内核分区同列展示、归属
/// 明示；装不装由门决定，不许为了通读拆门，也不许解析层静默丢
/// 条目——被跳的条目带跳过账在页面上以不可装形态明示原因。
///
/// 点装把关（凡人三道前置门，下载前拒、中文报因）：
/// ① 归属门：条目 `shell` 非空且不是本机壳 → 拒。两条产品线的芯
///    FRB 桥哈希恰好同值（都是 107169241），哈希门分不出归属，
///    必须先过此门；旧条目无 shell 字段时跳过此门，靠后两道门。
/// ② FRB 哈希门：条目登记哈希与本机壳编译哈希不一致 → 拒。
/// ③ shellCompat 门：最低壳版本不满足 → 拒（口径与鸿蒙影视侧
///    coreShellCompatAllows 一致；本机版本未知时跳过此门）。
/// 三门全过才下载，下载后 sha256 与索引登记对平才准进
/// CoreLibraryManager 的导入链（格式/架构/落盘/FRB 契约四关），
/// 不另起一套校验。

/// 本机壳的归属标识，与条目 `shell` 字段对位。
const String currentCoreShellId = 'fanren';

/// 归属标识 → 给人看的产品名（未知归属原样显示登记值）。
String coreShellDisplayName(String shell) => switch (shell.trim()) {
  'fanren' => '凡人影视',
  'hongmeng-yingshi' => '鸿蒙影视',
  'hongmeng' => '鸿蒙',
  '' => '未登记归属',
  final other => other,
};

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
    return ffi.Abi.current() == ffi.Abi.linuxArm64
        ? 'linux-arm64'
        : 'linux-x64';
  }
  if (Platform.isIOS) return 'ios';
  return 'unknown';
}

/// 另一套口径的 ABI 名 → platform 标识（统一格式里两个字段并存，
/// 此为只有 abi 时的兜底换算）。认不出的原样返回——与本机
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

/// `shellCompat` 判定（与鸿蒙影视侧同口径）：空 = 不挑；逗号分隔
/// 多段、每段形如 `>=2026.12.19`，全段满足才放行；写了读不懂
/// （格式坏/版本解析不出）按不放行——宁可拦下，不许猜着放行。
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

/// 共享索引一条 = 一个可下载的核心文件（按平台分条）。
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
  /// 说明接口面对不上，点装时在下载前就拒绝（见三道门）。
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

  String get sizeLabel {
    if (size <= 0) return '';
    if (size >= 1024 * 1024) {
      return '${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(size / 1024).toStringAsFixed(0)} KB';
  }
}

/// cores 段一条被跳过条目的账（三端统一市场规格：解析层不许静默
/// 丢条目——跳过要留账、市场里以不可装形态明示原因；校验本身
/// 不放松）。
class CoreRepoSkip {
  const CoreRepoSkip({
    required this.id,
    required this.name,
    required this.reason,
  });

  /// 条目 id（登记缺失时为空串）。
  final String id;

  /// 条目名（登记缺失时为空串；核心名牌不许用 id 顶替，缺名
  /// 本身就是一条跳过原因）。
  final String name;

  /// 中文跳过原因（市场红点点开原样给用户看）。
  final String reason;
}

/// 带跳过账的 cores 解析：与 [parseCoreRepoEntries] 同一校验口径
/// （校验不放松），但每条被跳过的条目都回一条 [CoreRepoSkip]——
/// `protocol` 非 frb（FFI 形态）、缺必填字段、缺核心名称各记各的
/// 原因。市场层据此把被跳条目以红点不可装形态明示。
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
        frbHash:
            (raw['frbHash'] as num?)?.toInt() ??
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

/// 解析索引顶层 `cores` 段（纯函数）：整段缺失/不是列表回空；
/// 单条不合格的跳过（原因见 [parseCoreRepoEntriesDetailed] 的账），
/// 不整份失败。统一格式两套键都认：id↔pluginId、version↔coreVersion、
/// platform↔abi、frbHash↔fingerprint。
List<CoreRepoEntry> parseCoreRepoEntries(
  Object? rawCores, {
  required String indexUrl,
}) => parseCoreRepoEntriesDetailed(rawCores, indexUrl: indexUrl).entries;

/// 市场实际可见的共享核心条目：平台不一致 → 滤掉（平台是设备
/// 事实、不是兼容判定，不进红点账；归属/哈希/版本不合的条目
/// 照样露出、由三道门在条目上明示把关）。
List<CoreRepoEntry> visibleCoreRepoEntries(
  List<CoreRepoEntry> entries, {
  String? platform,
}) {
  final host = platform ?? currentCorePlatformId();
  return [for (final entry in entries) if (entry.platform == host) entry];
}

/// 三道前置门的纯判定（页面兼容点与点装链共用同一口径，免得两边
/// 各写一套漂移）：全过回 null；被拒回中文原因（下载前拒，不浪费
/// 流量）。[shellVersion] 是本机壳版本（点分三段）；版本未知
/// （解析不出或全 0）时跳过 shellCompat 门——仍有归属门、哈希门
/// 与导入链的 FRB 契约关把关，不裸奔。
String? sharedCoreGateFailure(
  CoreRepoEntry entry, {
  required int shellFrbHash,
  required String shellVersion,
}) {
  // 门一（归属）：条目登记了归属且不是本机壳 → 不是给本壳的芯。
  if (entry.shell.isNotEmpty && entry.shell != currentCoreShellId) {
    return '该核心与当前 App 不兼容：这是「${coreShellDisplayName(entry.shell)}」的核心，'
        '本机是「${coreShellDisplayName(currentCoreShellId)}」，已取消安装';
  }
  // 门二（FRB 契约哈希）：登记哈希与本机壳编译哈希不一致 =
  // 接口面对不上，注定过不了导入链的契约关，先拒。
  final listedHash = entry.frbHash;
  if (listedHash != null && listedHash != shellFrbHash) {
    return '该核心与当前 App 接口不兼容：核心登记哈希 $listedHash 与本机壳哈希 '
        '$shellFrbHash 不一致，已取消安装';
  }
  // 门三（最低壳版本 shellCompat）。
  if (entry.shellCompat.isNotEmpty) {
    final segments = coreVersionSegments(shellVersion);
    final versionKnown =
        segments.isNotEmpty && segments.any((value) => value != 0);
    if (versionKnown &&
        !coreShellCompatAllows(entry.shellCompat, shellVersion)) {
      return '该核心与当前 App 版本不兼容：核心要求壳版本 '
          '${entry.shellCompat}，当前 App 版本 $shellVersion，已取消安装';
    }
  }
  return null;
}

/// 共享通道的一次拉取结果：可装条目＋跳过账＋实际命中的索引地址。
class SharedCoreIndex {
  const SharedCoreIndex({
    required this.entries,
    required this.skips,
    required this.sourceUrl,
  });

  final List<CoreRepoEntry> entries;
  final List<CoreRepoSkip> skips;
  final String sourceUrl;
}

/// 共享通道索引拉取：与插件市场同一份 index.json（单一事实源
/// [kPluginMarketIndexUrl]），直连失败换 jsDelivr 镜像再试。
class SharedCoreMarket {
  SharedCoreMarket({http.Client? client}) : _client = client ?? http.Client();

  static final _defaultInstance = SharedCoreMarket();
  static SharedCoreMarket _instance = _defaultInstance;

  static SharedCoreMarket get instance => _instance;

  static void setInstanceForTest(SharedCoreMarket? value) {
    _instance = value ?? _defaultInstance;
  }

  final http.Client _client;

  static const _mirrorIndexUrl =
      'https://cdn.jsdelivr.net/gh/hoyittvggfh45/fanren-apk-plugins@main/index.json';

  Future<SharedCoreIndex> fetchIndex({String? overrideUrl}) async {
    final candidates = <String>[
      if (overrideUrl != null) overrideUrl,
      kPluginMarketIndexUrl,
      _mirrorIndexUrl,
    ];
    Object? lastError;
    for (final url in candidates) {
      try {
        return await _fetchOne(url);
      } catch (error) {
        lastError = error;
      }
    }
    throw CoreMarketSharedException(
      lastError is CoreMarketSharedException
          ? lastError.message
          : '共享核心市场暂时连不上，稍后再试',
    );
  }

  Future<SharedCoreIndex> _fetchOne(String url) async {
    final response = await _client
        .get(Uri.parse(url), headers: const {'Cache-Control': 'no-cache'})
        .timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw CoreMarketSharedException('共享核心索引读取失败（${response.statusCode}）');
    }
    Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on FormatException {
      throw const CoreMarketSharedException('共享核心索引格式不对');
    }
    if (decoded is! Map) {
      throw const CoreMarketSharedException('共享核心索引格式不对');
    }
    final parsed = parseCoreRepoEntriesDetailed(
      decoded['cores'],
      indexUrl: url,
    );
    return SharedCoreIndex(
      entries: parsed.entries,
      skips: parsed.skips,
      sourceUrl: url,
    );
  }

  void close() => _client.close();
}

class CoreMarketSharedException implements Exception {
  const CoreMarketSharedException(this.message);

  final String message;

  @override
  String toString() => message;
}

typedef SharedCorePackageFetcher = Future<List<int>> Function(Uri uri);

/// 共享条目点装链：三道前置门（下载前）→ 下载 → sha256 对平 →
/// 走 CoreLibraryManager 现行导入链（格式/架构/落盘/FRB 契约），
/// 不另起一套。任一关不过抛中文错误，不落半成品。
class SharedCoreInstaller {
  SharedCoreInstaller({
    CoreLibraryManager? manager,
    SharedCorePackageFetcher? packageFetcher,
    int Function()? shellFrbHash,
    Future<String> Function()? shellVersion,
  }) : _manager = manager ?? CoreLibraryManager.instance,
       _packageFetcher = packageFetcher ?? _defaultFetchPackage,
       _shellFrbHash = shellFrbHash ?? (() => RustLib.instance.rustContentHash),
       _shellVersion = shellVersion ?? _defaultShellVersion;

  final CoreLibraryManager _manager;
  final SharedCorePackageFetcher _packageFetcher;
  final int Function() _shellFrbHash;
  final Future<String> Function() _shellVersion;

  /// 本机壳版本（点分三段）：走现行 AppUpdateBridge 的 appInfo 通道。
  /// 桥缺失时回 0.0.0，点装链按「版本未知」跳过 shellCompat 门。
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
    final shellVersion = await _shellVersion();
    final failure = sharedCoreGateFailure(
      entry,
      shellFrbHash: _shellFrbHash(),
      shellVersion: shellVersion,
    );
    if (failure != null) throw FormatException(failure);
    final bytes = await _packageFetcher(entry.url);
    // 下载后校验：sha256 与索引登记一致才准进导入链。
    final actual = sha256.convert(bytes).toString();
    if (actual != entry.sha256) {
      throw const FormatException(
        '核心文件校验失败：下载内容与仓库登记不一致（sha256 不符），已取消安装',
      );
    }
    final tempDir = await Directory.systemTemp.createTemp('core_market_shared');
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
