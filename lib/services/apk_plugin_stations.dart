import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_db_package.dart';
import '../actress/index_data_store.dart';
import '../actress/jav_code_meta.dart';
import '../actress/whos_json_index.dart';
import 'app_log.dart';
import 'idj_plugin_store.dart';
import 'live_sources.dart';
import 'public_folder.dart';
import 'routed_file_import.dart';
import 'source_registry.dart';

/// 站点插件包装载器（2026-11-30 SCHEME_APK 定版 + 批量一期产品化）。
///
/// 形态定版（用户 2026-11-30 19:33–20:20 连令）：
/// - 外壳是自有单文件格式 **.exe**（魔数 FXPK + 头 JSON + 载荷区 +
///   全文件 SHA-256 尾，规格见 [parseFxpPackage]）。**扩展名定版
///   （用户 2026-11-30 21:58）**：文件扩展名用 .exe（用户定的名，
///   此前一期曾用 .fxp、同日改定）；内部格式标识 fxp1 与魔数
///   FXPK 是内容结构版本、**不随文件名变**（索引 format 字段、
///   头 formatVersion、符号名 parseFxpPackage 等均保留 fxp 口径）。
///   .exe 不是 Windows PE：点到非本格式的真 .exe 文件时魔数校验
///   不过，装载链给中文「不是凡人站点包」提示、不崩。两条硬性钉死
///   （用户 2026-11-30 20:22）：①**能识别**——头 JSON 在固定偏移
///   （魔数 4B + 版本 2B + 头长 4B 之后）可读，任何工具按规格读头
///   长即可解出清单，看得出是哪个站的包；②**系统无法安装**——不
///   使用任何可被安卓系统安装器接管的容器或扩展名（不套 APK/zip
///   外壳分发、不带 AndroidManifest、不声明组件），系统安装器不
///   认它，只有凡人壳子能把它装成站。宿主**文件式装载**，只活在
///   凡人插件管理里。zip/APK（魔数 PK\x03\x04）仅作壳子内部的
///   存量迁移通道识别 PoC 期旧包，不是分发格式；载荷与三桥逻辑
///   与 .exe 完全共用——APK PoC 的作证结论（载荷未变）仍然有效。
/// - py 原文落盘喂 PyBridge、jar 本体落盘喂 JarBridge 现行
///   DexClassLoader 路、JS 插件（.idjplugin）原样转交
///   IdjPluginStore 现行安装链。
/// - **一站一包**为常态：pluginId = `com.fanren.plugin.<形态>.<canon>`
///   （py/jar/idj），清单 stations 数组单站包就是 1 条；多站包同格式
///   同装法同对账（装载器不写死站数）。
/// - 分发走远程仓库（见 apk_plugin_repo.dart），本地选文件装是兜底。
///
/// 包内钉死布局：
///   assets/stations/manifest.json    站点清单（见 [ApkPluginManifest]）
///   assets/stations/py/<file>.py     py 蜘蛛原文
///   assets/stations/jars/<file>.jar  jar 本体（内须含 classes*.dex）
///   assets/stations/idj/<名>.idjplugin  JS 插件成品（原样，可选区段）
///   assets/stations/icons/<name>     图标（可选，本版只落盘不消费）
///
/// 落盘目录：
///   <appSupport>/apk_plugins/<pluginId>/   py/、icons/、installed.json
///   <appSupport>/apk_plugins/_jars/<jarSha256>.jar
///     jar 本体按内容哈希寻址只存一份，多包共引；每包安装账记自己
///     引用的 jarSha256，卸载时仅当再无其它已装包引用才删。
///   MYTV/plugins（手机根目录，PublicFolder 同口径）  投放夹：
///     用户放 .exe 进来，启动与进插件管理面时扫描对账（见
///     scanDropFolder），装成功即收走源文件（22:00 定版）。
///
/// 对账纪律：只动 `extra['apkPluginManaged']==true` 的登记行，与
/// builtinManaged / idj（kind==idjPlugin）/ 用户导入三套对账互不踩；
/// 同 pluginId 覆盖装新版按新清单重算行集，保留站的 enabled 不重置。

/// 「已卸载」记录的 SharedPreferences 键：`{pluginId: 卸载时版本号}`。
/// 仓库列表据此隐藏（远程 version 高于记录版本才重新出现），与 idj
/// 的 idjUninstalledPrefsKey 同性质、互不共用。
const String apkPluginUninstalledPrefsKey = 'xiuxian_apk_plugin_uninstalled';

/// 已知数据包白名单（2026-12-03 插件化瘦身步骤 2）：带 data 载荷
/// 的包只有名单内的 pluginId 能装，名单外一律拒装给中文原因——
/// 防任意包冒充数据包往女优库数据目录里塞文件。数据包只落文件、
/// 不建站行，落盘约定见 ActressIndexDataStore。
const Set<String> kKnownDataPackageIds = {
  ActressIndexDataStore.packageId,
  // 女优库数据库包（2026-12-03 数据库市场批）：市场一键路在
  // actress_db_market 里流式抽载荷后汇入导入链、不走本装载
  // 器的落盘路；id 进白名单是保持「data 载荷只认名单内包」
  // 的口径一致——万一有人侧载这个包走本地装，装载器也按数
  // 据包口径落盘，不会当站点包拒掉。
  ActressDbPackage.packageId,
};

/// 插件包清单顶层。
class ApkPluginManifest {
  const ApkPluginManifest({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.stations,
    this.filesSha256 = const {},
    this.idjBundles = const [],
    this.dataFiles = const [],
  });

  /// 插件专用 id（一站一包口径：com.fanren.plugin.<形态>.<canon>）。
  final String pluginId;
  final String name;

  /// 插件包版本（semver 文本，升级判定以此为准）。
  final String version;
  final List<ApkStationRow> stations;

  /// 逐文件完整性：包内相对路径 → sha256 hex（小写）。py/jar 文件
  /// 必须登记，未登记拒装。
  final Map<String, String> filesSha256;

  /// idj 区段登记：每个 .idjplugin 文件名 + 其 sha256（与
  /// filesSha256 同纪律：包内 idj 文件未登记或哈希不符拒装整包）。
  final List<ApkIdjBundleRef> idjBundles;

  /// 数据区段登记（2026-12-03 瘦身步骤 2）：数据包的文件名 +
  /// sha256（与 idjBundles 同纪律：包内 data 文件未登记或哈希
  /// 不符拒装整包）。只有白名单内的数据包能带此区段（见
  /// kKnownDataPackageIds），落盘只落文件、不建站行。
  final List<ApkDataFileRef> dataFiles;
}

/// 清单数据区段一行：文件名（相对 assets/data/）+ sha256。
class ApkDataFileRef {
  const ApkDataFileRef({required this.file, required this.sha256});

  final String file;
  final String sha256;
}

/// 清单 idj 区段一行：文件名（相对 assets/stations/idj/）+ sha256。
class ApkIdjBundleRef {
  const ApkIdjBundleRef({required this.file, required this.sha256});

  final String file;
  final String sha256;
}

/// 清单一行 = 一个站。
class ApkStationRow {
  const ApkStationRow({
    required this.id,
    required this.name,
    required this.zone,
    required this.contentType,
    required this.adult,
    required this.sort,
    required this.kind,
    this.file,
    this.jarFile,
    this.className,
    this.jarMd5 = '',
    this.homeUrl = '',
    this.ext = '',
    this.icon,
  });

  /// 登记行 id（打包方钉死）：py 站如 `apk_chaoliu`；jar 站如
  /// `jar:apk:<包标识>:<类名>`。与 builtin 的 seed_/jar:zakatv:
  /// 命名空间不撞、与用户导入行不撞。
  final String id;
  final String name;

  /// 分区：video/drama/novel/comic/audio/live。
  final String zone;
  final String contentType;
  final bool adult;
  final int sort;

  /// pyImport | jarImport | liveM3u（JS 插件不走 stations 行，
  /// 走 idj 区段；liveM3u 行不建登记行，装后组装成直播源，见
  /// ApkPluginStations.refreshPluginLiveSources）。
  final String kind;

  /// py 文件名（相对 assets/stations/py/）。
  final String? file;

  /// jar 文件名（相对 assets/stations/jars/）。
  final String? jarFile;

  /// jar 蜘蛛类名（不带 csp_ 前缀，如 ZakaMjv011Amns2）。
  final String? className;

  /// jar 本体 MD5（JarBridge ensureJar 校验用，可空）。
  final String jarMd5;
  final String homeUrl;
  final String ext;
  final String? icon;

  String get canon {
    if (id.startsWith('jar:')) return id.split(':').last.toLowerCase();
    if (id.startsWith('apk_')) return id.substring('apk_'.length);
    return id;
  }
}

/// 解析插件清单文本（纯函数）：顶层对象
/// {pluginId, name, version, filesSha256:{...}, stations:[...],
///  idjBundles:[{file, sha256}], dataFiles:[{file, sha256}]}。
/// 坏站行跳过；pluginId/version 缺失整份判无效（抛 FormatException）。
ApkPluginManifest parseApkPluginManifest(String text) {
  final decoded = jsonDecode(text);
  if (decoded is! Map) {
    throw const FormatException('插件清单不是 JSON 对象');
  }
  final pluginId = '${decoded['pluginId'] ?? ''}'.trim();
  final version = '${decoded['version'] ?? ''}'.trim();
  if (pluginId.isEmpty || version.isEmpty) {
    throw const FormatException('插件清单缺少 pluginId 或 version');
  }
  final shaRaw = decoded['filesSha256'];
  final filesSha256 = <String, String>{
    if (shaRaw is Map)
      for (final e in shaRaw.entries)
        '${e.key}': '${e.value}'.trim().toLowerCase(),
  };
  final idjBundles = <ApkIdjBundleRef>[];
  final rawIdj = decoded['idjBundles'];
  if (rawIdj is List) {
    for (final raw in rawIdj) {
      if (raw is! Map) continue;
      final file = '${raw['file'] ?? ''}'.trim();
      if (file.isEmpty) continue;
      idjBundles.add(
        ApkIdjBundleRef(
          file: file,
          sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
        ),
      );
    }
  }
  final dataFiles = <ApkDataFileRef>[];
  final rawData = decoded['dataFiles'];
  if (rawData is List) {
    for (final raw in rawData) {
      if (raw is! Map) continue;
      final file = '${raw['file'] ?? ''}'.trim();
      if (file.isEmpty) continue;
      dataFiles.add(
        ApkDataFileRef(
          file: file,
          sha256: '${raw['sha256'] ?? ''}'.trim().toLowerCase(),
        ),
      );
    }
  }
  final stations = <ApkStationRow>[];
  final rawStations = decoded['stations'];
  if (rawStations is List) {
    for (final raw in rawStations) {
      if (raw is! Map) continue;
      final id = '${raw['id'] ?? ''}'.trim();
      final kind = '${raw['kind'] ?? ''}'.trim();
      if (id.isEmpty ||
          (kind != 'pyImport' && kind != 'jarImport' && kind != 'liveM3u')) {
        continue;
      }
      final adultRaw = raw['adult'];
      stations.add(
        ApkStationRow(
          id: id,
          name: '${raw['name'] ?? id}',
          zone: '${raw['zone'] ?? 'video'}',
          contentType: '${raw['contentType'] ?? 'video'}',
          adult: adultRaw == true || adultRaw == 1 || adultRaw == '1',
          sort: (raw['sort'] as num?)?.toInt() ?? 0,
          kind: kind,
          file: (raw['file'] as String?)?.isNotEmpty == true
              ? raw['file'] as String
              : null,
          jarFile: (raw['jarFile'] as String?)?.isNotEmpty == true
              ? raw['jarFile'] as String
              : null,
          className: (raw['className'] as String?)?.isNotEmpty == true
              ? raw['className'] as String
              : null,
          jarMd5: '${raw['jarMd5'] ?? ''}'.trim().toLowerCase(),
          homeUrl: '${raw['homeUrl'] ?? ''}',
          ext: '${raw['ext'] ?? ''}',
          icon: (raw['icon'] as String?)?.isNotEmpty == true
              ? raw['icon'] as String
              : null,
        ),
      );
    }
  }
  return ApkPluginManifest(
    pluginId: pluginId,
    name: '${decoded['name'] ?? pluginId}',
    version: version,
    stations: stations,
    filesSha256: filesSha256,
    idjBundles: idjBundles,
    dataFiles: dataFiles,
  );
}

/// 自有包格式 .exe 的魔数（文件头 4 字节）。
const List<int> fxpMagic = [0x46, 0x58, 0x50, 0x4B]; // 'FXPK'

/// .exe 格式版本（头 uint16 LE；v1 钉死）。
const int fxpFormatVersion = 1;

/// 解析 .exe 包（纯函数）：布局
/// `[魔数 4B "FXPK"][格式版本 uint16 LE][头长 uint32 LE]
///  [头 JSON UTF-8][载荷区][文件尾 32B]`，文件尾 = 尾前全部字节
/// 的 SHA-256。校验顺序钉死：魔数 → 版本 → 头长解析 → 全文件
/// 哈希 → 逐载荷哈希，任一不过抛 FormatException（中文原因）。
/// 头 JSON 的 stations 行与 zip 清单逐键一致；payloads 逐段登记
/// {type: py|jar|idj, name, offset, length, sha256}，offset 为
/// 自文件首字节起算的绝对偏移。返回的 manifest/files 与 zip 分支
/// 同形（filesSha256/idjBundles 由 payloads 登记回填），后续安装
/// 全程共用同一条链。
({ApkPluginManifest manifest, Map<String, List<int>> files}) parseFxpPackage(
  List<int> bytes,
) {
  if (bytes.length < 4 + 2 + 4 + 32) {
    throw const FormatException('插件包太小，不是完整的站点包');
  }
  for (var i = 0; i < 4; i++) {
    if (bytes[i] != fxpMagic[i]) {
      throw const FormatException('插件包魔数不对，不是凡人站点包');
    }
  }
  final version = bytes[4] | (bytes[5] << 8);
  if (version != fxpFormatVersion) {
    throw FormatException('插件包格式版本不支持：v$version');
  }
  final headerLength =
      bytes[6] | (bytes[7] << 8) | (bytes[8] << 16) | (bytes[9] << 24);
  final headerEnd = 10 + headerLength;
  if (headerLength <= 0 || headerEnd > bytes.length - 32) {
    throw const FormatException('插件包头长度不对，包已损坏');
  }
  final trailer = bytes.sublist(bytes.length - 32);
  final actualTrailer = sha256.convert(bytes.sublist(0, bytes.length - 32));
  if (actualTrailer.toString() !=
      trailer.map((b) => b.toRadixString(16).padLeft(2, '0')).join()) {
    throw const FormatException('插件包校验失败：文件已损坏或被篡改');
  }
  final Object? headerDecoded;
  try {
    headerDecoded = jsonDecode(
      utf8.decode(bytes.sublist(10, headerEnd)),
    );
  } catch (_) {
    throw const FormatException('插件包头不是合法 JSON');
  }
  if (headerDecoded is! Map) {
    throw const FormatException('插件包头不是 JSON 对象');
  }
  final header = Map<String, dynamic>.from(headerDecoded);
  final formatVersion = header['formatVersion'];
  if (formatVersion != null && formatVersion != fxpFormatVersion) {
    throw FormatException('插件包格式版本不支持：v$formatVersion');
  }
  final files = <String, List<int>>{};
  final filesSha256 = <String, String>{};
  final idjBundles = <Map<String, String>>[];
  final dataFiles = <Map<String, String>>[];
  final rawPayloads = header['payloads'];
  if (rawPayloads is! List) {
    throw const FormatException('插件包没有任何载荷');
  }
  // 载荷可为空的唯一形态：直播包的远程清单行（stations 行带
  // homeUrl 直链、包里不带文件，见在架的斗果/音果等包）。其余
  // 包没有载荷就是空包，照旧拒。
  final rawStations = header['stations'];
  if (rawPayloads.isEmpty &&
      (rawStations is! List || rawStations.isEmpty)) {
    throw const FormatException('插件包没有任何载荷');
  }
  var iconPayloads = 0;
  for (final raw in rawPayloads) {
    if (raw is! Map) {
      throw const FormatException('插件包载荷登记不合法');
    }
    final type = '${raw['type'] ?? ''}'.trim();
    final name = '${raw['name'] ?? ''}'.trim();
    final offset = (raw['offset'] as num?)?.toInt() ?? -1;
    final length = (raw['length'] as num?)?.toInt() ?? -1;
    final sha = '${raw['sha256'] ?? ''}'.trim().toLowerCase();
    // 鸿蒙专用包形态：共用仓里与凡人包同列，但凡人装载器没有
    // 对应装载路——给明确中文原因，不让用户对着技术报错猜。
    if (type == 'module') {
      throw const FormatException('这是模块包，凡人影视不支持安装这种包');
    }
    if (type == 'hiker') {
      throw const FormatException('这是海阔规则包，凡人影视不支持安装这种包');
    }
    final rel = switch (type) {
      'py' => '$pyDirOfFxp/$name',
      'jar' => 'assets/stations/jars/$name',
      'idj' => 'assets/stations/idj/$name',
      // 直播清单文件（直播包）：落盘后组装成直播源端点。
      'm3u' => 'assets/stations/live/$name',
      // 数据文件（数据包）：只落盘供加载器读，不建站行。
      'data' => 'assets/data/$name',
      // 站点出列图标（可选、至多一段）：stations 行的 icon 字段
      // 指向它，落盘后路径写进登记行 extra['iconPath']。与插件
      // 管理里的凡人软件图标识别图严格分开。
      'icon' => 'assets/stations/icons/$name',
      _ => null,
    };
    if (rel == null || name.isEmpty) {
      throw FormatException('插件包载荷类型不支持：$type');
    }
    if (type == 'icon') {
      iconPayloads++;
      if (iconPayloads > 1) {
        throw const FormatException('插件包图标载荷至多一段');
      }
    }
    if (offset < headerEnd ||
        length < 0 ||
        offset + length > bytes.length - 32) {
      throw FormatException('插件包载荷范围不对：$name');
    }
    final payload = bytes.sublist(offset, offset + length);
    if (sha.isEmpty || sha256.convert(payload).toString() != sha) {
      throw FormatException('插件包载荷校验失败：$name');
    }
    files[rel] = payload;
    if (type == 'idj') {
      idjBundles.add({'file': name, 'sha256': sha});
    } else if (type == 'data') {
      dataFiles.add({'file': name, 'sha256': sha});
      filesSha256[rel] = sha;
    } else if (type == 'py' || type == 'jar' || type == 'm3u') {
      filesSha256[rel] = sha;
    }
  }
  final manifest = parseApkPluginManifest(
    jsonEncode({
      'pluginId': header['pluginId'],
      'name': header['name'],
      'version': header['version'],
      'filesSha256': filesSha256,
      'stations': header['stations'] ?? const [],
      'idjBundles': idjBundles,
      'dataFiles': dataFiles,
    }),
  );
  return (manifest: manifest, files: files);
}

/// py 载荷在 files 映射里的目录（与 [ApkPluginStations.pyDir] 同值，
/// 顶层纯函数里用字面量避免静态引用绕圈）。
const String pyDirOfFxp = 'assets/stations/py';

/// 按 .exe 规格组包（打包侧与测试夹具共用）：载荷原样拼接不压缩
/// 不转码，offset/length/sha256 逐段实算，文件尾写全文件哈希。
List<int> buildFxpPackageBytes({
  required String pluginId,
  required String name,
  required String version,
  List<Map<String, dynamic>> stations = const [],
  required List<({String type, String name, List<int> bytes})> payloads,
  String? createdAt,
  Map<String, dynamic>? module,
}) {
  // 头长与载荷 offset 互相依赖：先用占位头算一版长度，头 JSON 的
  // 长度只由字段值决定（offset/length 都是数字、位数可变），迭代
  // 到头长稳定为止（最多 4 轮必收敛）。
  var headerLength = 0;
  late Map<String, dynamic> header;
  late List<int> headerBytes;
  for (var round = 0; round < 4; round++) {
    var offset = 10 + headerLength;
    final payloadMeta = <Map<String, dynamic>>[];
    for (final payload in payloads) {
      payloadMeta.add({
        'type': payload.type,
        'name': payload.name,
        'offset': offset,
        'length': payload.bytes.length,
        'sha256': sha256.convert(payload.bytes).toString(),
      });
      offset += payload.bytes.length;
    }
    header = {
      'formatVersion': fxpFormatVersion,
      'pluginId': pluginId,
      'name': name,
      'version': version,
      'createdAt': createdAt ?? DateTime.now().toIso8601String(),
      'stations': stations,
      'payloads': payloadMeta,
      if (module != null) 'module': module,
      'signature': null,
    };
    headerBytes = utf8.encode(jsonEncode(header));
    if (headerBytes.length == headerLength) break;
    headerLength = headerBytes.length;
  }
  final out = <int>[
    ...fxpMagic,
    fxpFormatVersion & 0xFF,
    (fxpFormatVersion >> 8) & 0xFF,
    headerLength & 0xFF,
    (headerLength >> 8) & 0xFF,
    (headerLength >> 16) & 0xFF,
    (headerLength >> 24) & 0xFF,
    ...headerBytes,
    for (final payload in payloads) ...payload.bytes,
  ];
  out.addAll(sha256.convert(out).bytes);
  return out;
}

/// 清单行 → 登记行（纯函数）。extra 与 buildBuiltinSiteEntries
/// 逐键对齐：py 行 {path, ext, contentType, isAdult}、jar 行
/// {configId, className, jarUrl, md5, ext, contentType, isAdult}；
/// 管理标记换成 apkPluginManaged + pluginId，另记 zone（分区显隐
/// 判定读它，与 contentType 双口径同源）。jarUrl 指向内容寻址的
/// 共享落盘路径（clientFor 的 jarImport 分支对非 asset: 地址原样
/// 透传给 JarBridge，与用户导入 jar 同路）；configId 按包独立，
/// JarBridge 缓存与其它包/内置 jar 天然隔离。
List<SourceEntry> buildApkPluginEntries(
  ApkPluginManifest manifest, {
  required Map<String, String> filePaths,
}) {
  final entries = <SourceEntry>[];
  final configId = 'apkplugin_${manifest.pluginId}';
  for (final row in manifest.stations) {
    final contentType = row.contentType.isEmpty ? 'video' : row.contentType;
    switch (row.kind) {
      case 'pyImport':
        final path = filePaths[row.id] ?? '';
        if (path.isEmpty) continue;
        entries.add(
          SourceEntry(
            id: row.id,
            name: row.name,
            kind: SourceKind.pyImport,
            address: row.file ?? '',
            detail: 'APK 插件站 · ${manifest.name}',
            extra: {
              'path': path,
              'ext': row.ext,
              'contentType': contentType,
              'zone': row.zone,
              'apkPluginManaged': true,
              'pluginId': manifest.pluginId,
              'pluginVersion': manifest.version,
              'canon': row.canon,
              'sqlCanon': row.canon,
              'isAdult': row.adult,
              'homeUrl': row.homeUrl,
            },
          ),
        );
      case 'jarImport':
        final jarPath = filePaths[row.id] ?? '';
        final className = row.className ?? '';
        if (jarPath.isEmpty || className.isEmpty) continue;
        entries.add(
          SourceEntry(
            id: row.id,
            name: row.name,
            kind: SourceKind.jarImport,
            address: jarPath,
            detail: 'APK 插件 jar · $className',
            extra: {
              'configId': configId,
              'className': className,
              'jarUrl': jarPath,
              'md5': row.jarMd5,
              'ext': row.ext,
              'contentType': contentType,
              'zone': row.zone,
              'apkPluginManaged': true,
              'pluginId': manifest.pluginId,
              'pluginVersion': manifest.version,
              'canon': row.canon,
              'sqlCanon': row.canon,
              'isAdult': row.adult,
              'homeUrl': row.homeUrl,
            },
          ),
        );
    }
  }
  return entries;
}

/// 分区显隐判定（插件口径）：某 zone 是否有 enabled 的插件行
/// （apkPluginManaged）。首页分区显隐走登记表全集口径（见
/// home_page 的 homeZoneTabVisible），本函数只答插件驱动部分，
/// 保留给插件管理面与测试用。
bool apkPluginZoneVisible(List<SourceEntry> entries, String zone) {
  for (final entry in entries) {
    if (!entry.enabled) continue;
    if (entry.extra['apkPluginManaged'] != true) continue;
    final rowZone = entry.extra['zone'] as String? ??
        entry.extra['contentType'] as String? ??
        'video';
    if (rowZone == zone) return true;
  }
  return false;
}

/// idj 区段单个包的转交结果（与 py/jar 段分开记账）。
class ApkIdjTransferResult {
  const ApkIdjTransferResult({
    required this.file,
    required this.ok,
    this.pluginId,
    this.preExisting = false,
    this.error,
  });

  /// 包内 idj 文件名。
  final String file;
  final bool ok;

  /// 转交装入（或先前已装）的 idj pluginId；解析失败时为空。
  final String? pluginId;

  /// true = 转交前已装且版本相同，本包卸载时保留、不连带卸载。
  final bool preExisting;

  /// 失败时的中文原因。
  final String? error;
}

/// 安装阶段（向导状态机与进度回调共用）：阶段内不可量化的不编
/// 百分比，只报阶段步进 + 当前动作中文文案。
enum ApkInstallPhase { reading, verifying, unpacking, registering, done, failed, cancelled }

extension ApkInstallPhaseLabel on ApkInstallPhase {
  String get label => switch (this) {
    ApkInstallPhase.reading => '读取插件包',
    ApkInstallPhase.verifying => '校验包完整性',
    ApkInstallPhase.unpacking => '解包落盘',
    ApkInstallPhase.registering => '注册站点',
    ApkInstallPhase.done => '安装完成',
    ApkInstallPhase.failed => '安装失败',
    ApkInstallPhase.cancelled => '已取消安装',
  };
}

/// 一次进度事件：阶段 + 可选中文细节（失败时为中文原因）。
class ApkInstallProgress {
  const ApkInstallProgress(this.phase, {this.detail});

  final ApkInstallPhase phase;
  String get label => phase.label;
  final String? detail;
}

/// 安装取消令牌：向导「取消」按钮置位，装载器在每阶段之间的
/// 检查点读它（解包阶段的检查点在 staging 改名就位之前——取消
/// 时清 staging、旧版目录与登记行都不动）。
class ApkInstallCancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// 取消安装的终态异常（区别于校验/安装失败）。
class ApkInstallCancelled implements Exception {
  const ApkInstallCancelled();

  @override
  String toString() => '已取消安装';
}

/// 批量安装里一个包的结果。
class ApkBatchItemResult {
  const ApkBatchItemResult({
    required this.file,
    required this.ok,
    this.name,
    this.error,
    this.cancelled = false,
    this.skipped = false,
    this.sourceRemoved = false,
  });

  final File file;
  final bool ok;

  /// 装上的包名（成功时）。
  final String? name;

  /// 失败时的中文原因。
  final String? error;
  final bool cancelled;

  /// 因总取消没轮到装。
  final bool skipped;

  /// 装成功后源文件已被收走（仅投放夹一路，见
  /// [ApkPluginStations.installPackagesBatch] 的 removeSourceOnSuccess）。
  final bool sourceRemoved;
}

/// 一次安装运行的进度/取消上下文（内部）。
class _InstallRun {
  _InstallRun(this.onProgress, this.cancelToken);

  final void Function(ApkInstallProgress progress)? onProgress;
  final ApkInstallCancelToken? cancelToken;

  void emit(ApkInstallPhase phase, {String? detail}) {
    onProgress?.call(ApkInstallProgress(phase, detail: detail));
  }

  void checkCancelled() {
    if (cancelToken?.isCancelled == true) {
      throw const ApkInstallCancelled();
    }
  }
}

/// 一个直播包行组装出的直播源登记（installed.json 的 liveSources
/// 段）：直播包不建站点登记行，靠这份登记在重启后把直播源组装
/// 回 LiveSources.pluginSources（见 refreshPluginLiveSources）。
class ApkLiveSourceRecord {
  const ApkLiveSourceRecord({
    required this.id,
    required this.name,
    required this.adult,
    this.fileName = '',
    this.url = '',
  });

  /// 直播源 id（包内 stations 行 id，如 m3u_zhubo）。
  final String id;
  final String name;
  final bool adult;

  /// 包内 m3u 文件名（落盘在插件目录 live/ 下）；远程行为空。
  final String fileName;

  /// 远程清单直链（stations 行 homeUrl）；本地文件行为空。
  final String url;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'adult': adult,
    'file': fileName,
    'url': url,
  };

  static ApkLiveSourceRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}'.trim();
    if (id.isEmpty) return null;
    return ApkLiveSourceRecord(
      id: id,
      name: '${raw['name'] ?? id}',
      adult: raw['adult'] == true,
      fileName: '${raw['file'] ?? ''}'.trim(),
      url: '${raw['url'] ?? ''}'.trim(),
    );
  }
}

/// 一个已装插件包的安装结果/账目（installed.json 的内存形态）。
class ApkPluginInstall {
  const ApkPluginInstall({
    required this.manifest,
    required this.installDir,
    required this.entries,
    this.jarSha256s = const [],
    this.idjResults = const [],
    this.packageSha256 = '',
    this.liveRecords = const [],
  });

  final ApkPluginManifest manifest;
  final Directory installDir;
  final List<SourceEntry> entries;

  /// 源包文件全字节 sha256（安装账对账用）。
  final String packageSha256;

  /// 本包引用的 jar 内容哈希（内容寻址共享落盘的引用登记）。
  final List<String> jarSha256s;

  /// 本包带入的直播源登记（liveM3u 行组装，卸载/重启组装用）。
  final List<ApkLiveSourceRecord> liveRecords;

  /// idj 区段逐个转交结果（本次安装产生；从磁盘账恢复时为空）。
  final List<ApkIdjTransferResult> idjResults;

  /// 本包带入（卸载时连带卸载）的 idj pluginId 清单。
  List<String> get idjBroughtIn => [
    for (final r in idjResults)
      if (r.ok && !r.preExisting && r.pluginId != null) r.pluginId!,
  ];
}

/// 已装插件包账目（插件管理面列表用；从 installed.json 恢复）。
class ApkPluginAccount {
  const ApkPluginAccount({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.stationIds,
    this.jarSha256s = const [],
    this.idjBroughtIn = const [],
    this.idjPreExisting = const [],
    this.packageSha256 = '',
    this.dataFiles = const [],
    this.liveSources = const [],
  });

  final String pluginId;
  final String name;
  final String version;
  final List<String> stationIds;
  final List<String> jarSha256s;

  /// 数据包落盘的文件名清单（数据包账目；站点包为空）。
  final List<String> dataFiles;

  /// 直播包的直播源登记（直播包账目；其余包为空）。
  final List<ApkLiveSourceRecord> liveSources;

  /// 装入时那个包文件的 sha256（安装账对账用：投放夹扫描防重复
  /// 列出、文件关联防重复装，见 scanDropFolder / FxpIntake）。
  final String packageSha256;

  /// 随本包转交装入、卸载本包时连带卸载的 idj pluginId。
  final List<String> idjBroughtIn;

  /// 转交时先前已装（同 id 同版本）、卸载本包时保留的 idj pluginId。
  final List<String> idjPreExisting;

  int get stationCount => stationIds.length + idjBroughtIn.length;
}

class ApkPluginStations {
  ApkPluginStations._();

  static final ApkPluginStations instance = ApkPluginStations._();

  static const manifestPath = 'assets/stations/manifest.json';
  static const pyDir = 'assets/stations/py';
  static const jarDir = 'assets/stations/jars';
  static const idjDir = 'assets/stations/idj';
  static const iconDir = 'assets/stations/icons';
  static const liveDir = 'assets/stations/live';
  static const dataDir = 'assets/data';
  static const jarsRootName = '_jars';

  /// 测试接缝：非 null 时用注入的支持目录代替 path_provider。
  static Future<Directory> Function()? debugSupportDirectoryProvider;

  /// 测试接缝：非 null 时用注入的目录代替 MYTV/plugins 投放夹。
  static Future<Directory> Function()? debugDropDirectoryProvider;

  final Map<String, ApkPluginInstall> _installed = {};
  final Map<String, ApkPluginAccount> _accounts = {};
  bool _accountsLoaded = false;

  /// 本会话内装过的包（含登记行）。
  Map<String, ApkPluginInstall> get installed => Map.unmodifiable(_installed);

  /// 测试专用重置：清内存账（不动磁盘与登记表）。生产代码不调。
  void debugResetForTest() {
    _installed.clear();
    _accounts.clear();
    _accountsLoaded = false;
  }

  Future<Directory> _supportDir() {
    final provider = debugSupportDirectoryProvider;
    if (provider != null) return provider();
    return getApplicationSupportDirectory();
  }

  Future<Directory> _pluginsRoot() async {
    final support = await _supportDir();
    return Directory('${support.path}/apk_plugins');
  }

  Future<Directory> pluginDir(String pluginId) async {
    final root = await _pluginsRoot();
    final safe = pluginId.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return Directory('${root.path}/$safe');
  }

  /// jar 内容寻址落盘路径：<apk_plugins>/_jars/<sha256>.jar。
  Future<File> sharedJarFile(String jarSha256) async {
    final root = await _pluginsRoot();
    return File('${root.path}/$jarsRootName/$jarSha256.jar');
  }

  /// 投放夹：MYTV/plugins（与 MYTV/db 数据库导入同系的用户可达
  /// 目录，取路复用 PublicFolder.publicRoot 同口径：手机根目录
  /// /MYTV/plugins）。用户经 TG/数据线/文件传输把 .exe 放进来，
  /// 系统只当普通文件；扫描在 App 启动（registry load 尾链异步）
  /// 与进插件管理面两处跑。不存在则建。
  Future<Directory> dropPluginsDir() async {
    final provider = debugDropDirectoryProvider;
    if (provider != null) return provider();
    final root = await PublicFolder.publicRoot();
    final dir = Directory('$root/MYTV/plugins');
    if (!await dir.exists()) {
      try {
        await dir.create(recursive: true);
      } catch (_) {}
    }
    return dir;
  }

  // ---------- 安装账（跨重启恢复） ----------

  /// 扫落盘目录重建安装账：重启后 _installed 为空、登记行还在
  /// prefs 里，对账靠账目知道哪些包还装着、各自引用哪些 jar、
  /// 带入了哪些 idj 插件（连带卸载要用）。
  Future<void> _ensureAccountsLoaded() async {
    if (_accountsLoaded) return;
    _accountsLoaded = true;
    try {
      final root = await _pluginsRoot();
      if (!await root.exists()) return;
      await for (final entity in root.list()) {
        if (entity is! Directory) continue;
        if (entity.path.split('/').last == jarsRootName) continue;
        final account = await _readAccount(entity);
        if (account != null) _accounts[account.pluginId] = account;
      }
    } catch (_) {
      // 账目读失败不拦安装/对账：登记行本身仍是事实来源。
    }
  }

  Future<ApkPluginAccount?> _readAccount(Directory dir) async {
    try {
      final file = File('${dir.path}/installed.json');
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      final pluginId = '${decoded['pluginId'] ?? ''}'.trim();
      if (pluginId.isEmpty) return null;
      List<String> strings(String key) => [
        for (final v in (decoded[key] as List? ?? const [])) '$v',
      ];
      final liveSources = <ApkLiveSourceRecord>[];
      for (final v in (decoded['liveSources'] as List? ?? const [])) {
        final record = ApkLiveSourceRecord.fromJson(v);
        if (record != null) liveSources.add(record);
      }
      return ApkPluginAccount(
        pluginId: pluginId,
        name: '${decoded['name'] ?? pluginId}',
        version: '${decoded['version'] ?? ''}',
        stationIds: strings('stations'),
        jarSha256s: strings('jarSha256s'),
        idjBroughtIn: strings('idjBroughtIn'),
        idjPreExisting: strings('idjPreExisting'),
        packageSha256: '${decoded['packageSha256'] ?? ''}',
        dataFiles: strings('dataFiles'),
        liveSources: liveSources,
      );
    } catch (_) {
      return null;
    }
  }

  /// 已装插件包列表（内存账 + 磁盘账合并，磁盘账为准补内存缺项）。
  Future<List<ApkPluginAccount>> listInstalled() async {
    await _ensureAccountsLoaded();
    final out = <String, ApkPluginAccount>{..._accounts};
    for (final install in _installed.values) {
      out[install.manifest.pluginId] = ApkPluginAccount(
        pluginId: install.manifest.pluginId,
        name: install.manifest.name,
        version: install.manifest.version,
        stationIds: [for (final e in install.entries) e.id],
        jarSha256s: install.jarSha256s,
        packageSha256: install.packageSha256,
        dataFiles: [for (final ref in install.manifest.dataFiles) ref.file],
        liveSources: install.liveRecords,
        idjBroughtIn: install.idjBroughtIn,
        idjPreExisting: [
          for (final r in install.idjResults)
            if (r.ok && r.preExisting && r.pluginId != null) r.pluginId!,
        ],
      );
    }
    return out.values.toList()
      ..sort((a, b) => a.pluginId.compareTo(b.pluginId));
  }

  // ---------- 已卸载记录（仓库隐藏四态） ----------

  Future<Map<String, String>> readUninstalledVersions() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(apkPluginUninstalledPrefsKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      return {
        for (final item in decoded.entries)
          item.key: (item.value as Object?)?.toString() ?? '',
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> _recordUninstalled(String pluginId, String version) async {
    final records = await readUninstalledVersions();
    if (records[pluginId] == version) return;
    records[pluginId] = version;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(apkPluginUninstalledPrefsKey, jsonEncode(records));
  }

  Future<void> _clearUninstalledRecord(String pluginId) async {
    final records = await readUninstalledVersions();
    if (!records.containsKey(pluginId)) return;
    records.remove(pluginId);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(apkPluginUninstalledPrefsKey, jsonEncode(records));
  }

  // ---------- 安装 ----------

  /// 安装入口（按魔数嗅探分发）：读文件头 4 字节——`FXPK` 走自有
  /// .exe 格式解析（唯一分发格式）；`PK\x03\x04`（zip/APK）走
  /// 存量迁移通道（仅壳子内部识别 PoC 期旧包，**不是分发格式**：
  /// 仓库索引不列、界面不宣称）；其它魔数直接拒、中文提示。
  /// 载荷与桥接逻辑两条路完全共用（见 [_installParsed]）。
  /// 三入口（点文件打开/投放夹/仓库下载/本地选文件）汇合的唯一
  /// 安装函数。[onProgress] 按真实阶段吐事件（读取→校验→解包→
  /// 注册→完成/失败/取消）；[cancelToken] 在每阶段之间检查，解包
  /// 阶段的检查点在 staging 改名之前，取消不清旧版与登记行。
  /// 静默装（自动装新版）不传回调即可，不弹窗。
  Future<ApkPluginInstall> installFromFile(
    File file, {
    void Function(ApkInstallProgress progress)? onProgress,
    ApkInstallCancelToken? cancelToken,
  }) async {
    final run = _InstallRun(onProgress, cancelToken);
    try {
      run.emit(ApkInstallPhase.reading);
      final bytes = await file.readAsBytes();
      final packageSha256 = sha256.convert(bytes).toString();
      run.checkCancelled();
      run.emit(ApkInstallPhase.verifying);
      final ({ApkPluginManifest manifest, Map<String, List<int>> files})
      parsed;
      if (bytes.length >= 4 &&
          bytes[0] == 0x46 && // F
          bytes[1] == 0x58 && // X
          bytes[2] == 0x50 && // P
          bytes[3] == 0x4B) {
        // K
        parsed = parseFxpPackage(bytes);
      } else if (bytes.length >= 4 &&
          bytes[0] == 0x50 && // P
          bytes[1] == 0x4B && // K
          bytes[2] == 0x03 &&
          bytes[3] == 0x04) {
        parsed = _readZipPackage(bytes);
      } else {
        throw const FormatException('不是凡人站点包：无法识别此文件（不是站点插件包格式）');
      }
      run.checkCancelled();
      return await _installParsed(
        parsed.manifest,
        parsed.files,
        packageSha256: packageSha256,
        run: run,
      );
    } on ApkInstallCancelled {
      run.emit(ApkInstallPhase.cancelled);
      rethrow;
    } catch (error) {
      run.emit(
        ApkInstallPhase.failed,
        detail: error is FormatException ? error.message : '安装失败，请稍后重试',
      );
      rethrow;
    }
  }

  /// 兼容名：PoC 期入口名保留，内部同样走嗅探分发。
  Future<ApkPluginInstall> installFromApk(File apkFile) =>
      installFromFile(apkFile);

  /// 批量安装（向导逐包滚动用）：逐包走同一 [installFromFile]，
  /// 单包失败记原因、后续包照常；取消后当前包停、后续包记
  /// skipped 不再装（已装完的前序包保留，不回滚）。
  /// [removeSourceOnSuccess] 是投放夹专属口径（用户 2026-11-30
  /// 22:00 定版「装完消失」）：为 true 时逐包装成功即收走源文件
  /// （结果行 sourceRemoved 标记、删除记安装日志），失败/取消
  /// 不删；其余入口（仓库下载/本地选文件/文件关联）一律 false。
  Future<List<ApkBatchItemResult>> installPackagesBatch(
    List<File> files, {
    void Function(int index, int total, ApkInstallProgress progress)?
    onProgress,
    ApkInstallCancelToken? cancelToken,
    bool removeSourceOnSuccess = false,
  }) async {
    final results = <ApkBatchItemResult>[];
    var stopped = false;
    for (var i = 0; i < files.length; i++) {
      if (stopped || (cancelToken?.isCancelled ?? false)) {
        results.add(
          ApkBatchItemResult(file: files[i], ok: false, skipped: true),
        );
        continue;
      }
      try {
        // 内容嗅探分流（2026-12-02）：py/js/JSON/HTML 源文件与
        // m3u 列表不是插件包，各回各的导入路（站源登记/直播
        // 订阅），结果并进同一批结果行给向导汇总；插件包与
        // 二进制仍走下面的装载器原路。分流函数对包魔数回
        // null、对 IO 异常原样抛（落到本函数的 catch 记失败）。
        onProgress?.call(
          i,
          files.length,
          const ApkInstallProgress(ApkInstallPhase.reading),
        );
        final routed = await importRoutedFile(files[i]);
        if (routed != null) {
          final removed = routed.ok && removeSourceOnSuccess
              ? await _removeDropSourceFile(files[i])
              : false;
          results.add(
            ApkBatchItemResult(
              file: files[i],
              ok: routed.ok,
              name: routed.ok ? routed.name : null,
              error: routed.ok ? null : routed.error,
              sourceRemoved: removed,
            ),
          );
          continue;
        }
        final install = await installFromFile(
          files[i],
          onProgress: (progress) => onProgress?.call(i, files.length, progress),
          cancelToken: cancelToken,
        );
        final removed = removeSourceOnSuccess
            ? await _removeDropSourceFile(files[i])
            : false;
        results.add(
          ApkBatchItemResult(
            file: files[i],
            ok: true,
            name: install.manifest.name,
            sourceRemoved: removed,
          ),
        );
      } on ApkInstallCancelled {
        results.add(
          ApkBatchItemResult(file: files[i], ok: false, cancelled: true),
        );
        stopped = true;
      } catch (error) {
        results.add(
          ApkBatchItemResult(
            file: files[i],
            ok: false,
            error: error is FormatException
                ? error.message
                : '安装失败，请稍后重试',
          ),
        );
      }
    }
    return results;
  }

  /// zip/APK 兼容分支：解 zip 取清单与各文件字节（校验在
  /// [_installParsed] 与现行口径一致）。
  ({ApkPluginManifest manifest, Map<String, List<int>> files})
  _readZipPackage(List<int> bytes) {
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes, verify: true);
    } catch (error) {
      throw FormatException('插件包解包失败：$error');
    }
    ArchiveFile? manifestFile;
    final files = <String, List<int>>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      files[file.name] = file.content as List<int>;
      if (file.name == manifestPath) manifestFile = file;
    }
    if (manifestFile == null) {
      throw const FormatException('插件包缺少 assets/stations/manifest.json');
    }
    return (
      manifest: parseApkPluginManifest(
        utf8.decode(manifestFile.content as List<int>),
      ),
      files: files,
    );
  }

  /// 解析后安装（两条外壳分支共用）：逐文件 sha256 校验（py/jar
  /// 须在 filesSha256 登记、idj 须在 idjBundles 登记，未登记/不符
  /// 拒装整包）→ py 落盘 + jar 内容寻址落盘 → 建登记行 → 对账进
  /// 登记表（保旧行 enabled、升级覆盖按新清单重算）→ idj 区段逐个
  /// 转交 IdjPluginStore 安装链（分开记账：单个转交失败记中文
  /// 原因、不回滚 py/jar 段，反之 py/jar 段失败整包拒装、未及
  /// 转交）。任一完整性校验失败抛 FormatException，不留半成品。
  Future<ApkPluginInstall> _installParsed(
    ApkPluginManifest manifest,
    Map<String, List<int>> byPath, {
    String packageSha256 = '',
    _InstallRun? run,
  }) async {
    final r = run ?? _InstallRun(null, null);
    await _ensureAccountsLoaded();
    if (manifest.stations.isEmpty &&
        manifest.idjBundles.isEmpty &&
        manifest.dataFiles.isEmpty) {
      throw const FormatException('插件清单没有任何可装的站');
    }
    // 完整性校验一：清单行引用的每个 py/jar/直播清单文件必须在
    // 包内、且在 filesSha256 里登记并逐字节对得上（未登记视为
    // 打包方漏写、拒装）。直播远程行（无 file、只有 homeUrl
    // 直链）不落文件，不进本表。
    final wanted = <String, String>{}; // 站 id → 包内路径
    for (final row in manifest.stations) {
      final rel = switch (row.kind) {
        'pyImport' => row.file == null ? null : '$pyDir/${row.file}',
        'jarImport' => row.jarFile == null ? null : '$jarDir/${row.jarFile}',
        'liveM3u' => row.file == null ? '' : '$liveDir/${row.file}',
        _ => null,
      };
      if (rel == null || (rel.isEmpty && row.homeUrl.isEmpty)) {
        throw FormatException('站 ${row.id} 缺少文件字段');
      }
      if (rel.isNotEmpty) wanted[row.id] = rel;
    }
    for (final rel in {...wanted.values}) {
      final file = byPath[rel];
      if (file == null) {
        throw FormatException('插件包缺少文件：$rel');
      }
      final expected = manifest.filesSha256[rel];
      if (expected == null || expected.isEmpty) {
        throw FormatException('插件清单未登记文件哈希：$rel');
      }
      final actual = sha256.convert(file).toString();
      if (actual != expected) {
        throw FormatException('插件文件哈希不符：$rel');
      }
    }
    // 完整性校验二：idj 区段——包内每个 .idjplugin 必须在清单
    // idjBundles 里登记且 sha256 对得上；登记了的也必须在包内。
    final idjInPackage = <String, List<int>>{
      for (final e in byPath.entries)
        if (e.key.startsWith('$idjDir/') && e.key.endsWith('.idjplugin'))
          e.key.substring(idjDir.length + 1): e.value,
    };
    final idjRefs = <String, ApkIdjBundleRef>{
      for (final ref in manifest.idjBundles) ref.file: ref,
    };
    for (final name in idjInPackage.keys) {
      final ref = idjRefs[name];
      if (ref == null || ref.sha256.isEmpty) {
        throw FormatException('插件清单未登记 JS 插件哈希：$name');
      }
      final actual = sha256.convert(idjInPackage[name]!).toString();
      if (actual != ref.sha256) {
        throw FormatException('JS 插件文件哈希不符：$name');
      }
    }
    for (final ref in manifest.idjBundles) {
      if (!idjInPackage.containsKey(ref.file)) {
        throw FormatException('插件包缺少 JS 插件文件：${ref.file}');
      }
    }
    // 完整性校验三：数据区段——白名单先行（带 data 文件/登记的
    // 包 pluginId 不在已知数据包名单内一律拒装，防冒充数据包
    // 往数据目录塞文件），再按 idj 同纪律逐文件对登记与哈希。
    final dataInPackage = <String, List<int>>{
      for (final e in byPath.entries)
        if (e.key.startsWith('$dataDir/'))
          e.key.substring(dataDir.length + 1): e.value,
    };
    if (manifest.dataFiles.isNotEmpty || dataInPackage.isNotEmpty) {
      if (!kKnownDataPackageIds.contains(manifest.pluginId)) {
        throw const FormatException('这是数据包，但不在已知数据包名单内，不能安装');
      }
    }
    final dataRefs = <String, ApkDataFileRef>{
      for (final ref in manifest.dataFiles) ref.file: ref,
    };
    for (final name in dataInPackage.keys) {
      final ref = dataRefs[name];
      if (ref == null || ref.sha256.isEmpty) {
        throw FormatException('插件清单未登记数据文件哈希：$name');
      }
      final actual = sha256.convert(dataInPackage[name]!).toString();
      if (actual != ref.sha256) {
        throw FormatException('数据文件哈希不符：$name');
      }
    }
    for (final ref in manifest.dataFiles) {
      if (!dataInPackage.containsKey(ref.file)) {
        throw FormatException('插件包缺少数据文件：${ref.file}');
      }
    }

    r.checkCancelled();
    r.emit(ApkInstallPhase.unpacking);
    final oldAccount = _accounts[manifest.pluginId];
    final dir = await pluginDir(manifest.pluginId);
    final staging = Directory('${dir.path}.staging');
    if (await staging.exists()) await staging.delete(recursive: true);
    await staging.create(recursive: true);
    final filePaths = <String, String>{};
    final jarShaByStation = <String, String>{};
    final newJarFiles = <File>[];
    try {
      // jar 先落内容寻址共享区（已存在同哈希直接共引，不重写）。
      for (final entry in wanted.entries) {
        final rel = entry.value;
        if (!rel.startsWith('$jarDir/')) continue;
        final content = byPath[rel]!;
        final hash = sha256.convert(content).toString();
        jarShaByStation[entry.key] = hash;
        final target = await sharedJarFile(hash);
        if (!await target.exists()) {
          await target.parent.create(recursive: true);
          final tmp = File('${target.path}.tmp');
          await tmp.writeAsBytes(content, flush: true);
          await tmp.rename(target.path);
          newJarFiles.add(target);
        }
        filePaths[entry.key] = target.path;
      }
      for (final entry in wanted.entries) {
        final rel = entry.value;
        if (rel.startsWith('$jarDir/')) continue;
        final file = byPath[rel]!;
        final name = rel.split('/').last;
        // py 落 py/、直播清单落 live/（组装直播源端点用）。
        final sub = rel.startsWith('$liveDir/') ? 'live' : 'py';
        final target = File('${staging.path}/$sub/$name');
        await target.parent.create(recursive: true);
        await target.writeAsBytes(file, flush: true);
        filePaths[entry.key] = '${dir.path}/$sub/$name';
      }
      // 数据区段落盘：文件进 data/ 子目录，随附数据清单（逐文件
      // sha 登记）——加载器双路的数据路靠它验文件（见
      // ActressIndexDataStore）。与包目录同 staging、改名时一起
      // 就位，取消/失败不留半套。
      for (final entry in dataInPackage.entries) {
        final target = File('${staging.path}/data/${entry.key}');
        await target.parent.create(recursive: true);
        await target.writeAsBytes(entry.value, flush: true);
      }
      if (manifest.dataFiles.isNotEmpty) {
        final dataManifest = File(
          '${staging.path}/data/${ActressIndexDataStore.manifestFileName}',
        );
        await dataManifest.parent.create(recursive: true);
        await dataManifest.writeAsString(
          ActressIndexDataStore.buildManifestJson(
            pluginId: manifest.pluginId,
            version: manifest.version,
            fileSha256: {
              for (final ref in manifest.dataFiles) ref.file: ref.sha256,
            },
          ),
          flush: true,
        );
      }
      // 图标可选：有就落盘，没有不拦。
      for (final row in manifest.stations) {
        final icon = row.icon;
        if (icon == null) continue;
        final file = byPath['$iconDir/$icon'];
        if (file == null) continue;
        final target = File('${staging.path}/icons/$icon');
        await target.parent.create(recursive: true);
        await target.writeAsBytes(file, flush: true);
      }
      // 取消检查点（解包阶段内、改名就位之前）：取消时 staging
      // 被清、旧版目录与登记行都不动。
      r.checkCancelled();
      if (await dir.exists()) await dir.delete(recursive: true);
      await staging.rename(dir.path);
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      // 本次新落的共享 jar 若无人引用，一并清掉不留孤儿。
      for (final jar in newJarFiles) {
        if (!await _jarReferencedByOthers(jar, excluding: manifest.pluginId)) {
          await jar.delete().catchError((_) => jar);
        }
      }
      rethrow;
    }

    // 直播行组装成直播源登记（不建站点登记行）：本地文件行记
    // 文件名（端点在组装时按落盘目录拼），远程行记直链。
    final liveRecords = <ApkLiveSourceRecord>[
      for (final row in manifest.stations)
        if (row.kind == 'liveM3u')
          ApkLiveSourceRecord(
            id: row.id,
            name: row.name,
            adult: row.adult,
            fileName: row.file ?? '',
            url: row.file == null ? row.homeUrl : '',
          ),
    ];
    final entries = buildApkPluginEntries(manifest, filePaths: filePaths);
    // 站点出列图标：清单行声明了 icon 且包里真有该图标文件（已随
    // 落盘进本包目录 icons/），把落盘路径写进登记行 extra 备消费
    // （站格现行渲染未消费自定义图标时先存着，见 HOST_LANDING）。
    for (final row in manifest.stations) {
      final icon = row.icon;
      if (icon == null) continue;
      if (!byPath.containsKey('$iconDir/$icon')) continue;
      for (final entry in entries) {
        if (entry.id == row.id) {
          entry.extra['iconPath'] = '${dir.path}/icons/$icon';
        }
      }
    }
    // 先落内存账再转交 idj：转交里 IdjPluginStore 的 onInstalledChanged
    // 回调会触发登记对账，账先行保证对账读到的是新账。
    final jarSha256s = jarShaByStation.values.toSet().toList();
    var install = ApkPluginInstall(
      manifest: manifest,
      installDir: dir,
      entries: entries,
      jarSha256s: jarSha256s,
      packageSha256: packageSha256,
      liveRecords: liveRecords,
    );
    _installed[manifest.pluginId] = install;
    _accounts[manifest.pluginId] = ApkPluginAccount(
      pluginId: manifest.pluginId,
      name: manifest.name,
      version: manifest.version,
      stationIds: [for (final e in entries) e.id],
      jarSha256s: jarSha256s,
      packageSha256: packageSha256,
      dataFiles: [for (final ref in manifest.dataFiles) ref.file],
      liveSources: liveRecords,
    );
    r.emit(ApkInstallPhase.registering);
    await syncIntoRegistry();

    // idj 区段转交：逐个走 IdjPluginStore 现行安装链，分开记账。
    final idjResults = <ApkIdjTransferResult>[];
    for (final ref in manifest.idjBundles) {
      idjResults.add(
        await _transferIdjBundle(ref.file, idjInPackage[ref.file]!),
      );
    }
    install = ApkPluginInstall(
      manifest: manifest,
      installDir: dir,
      entries: entries,
      jarSha256s: jarSha256s,
      idjResults: idjResults,
      packageSha256: packageSha256,
      liveRecords: liveRecords,
    );
    _installed[manifest.pluginId] = install;
    _accounts[manifest.pluginId] = ApkPluginAccount(
      pluginId: manifest.pluginId,
      name: manifest.name,
      version: manifest.version,
      stationIds: [for (final e in entries) e.id],
      jarSha256s: jarSha256s,
      packageSha256: packageSha256,
      dataFiles: [for (final ref in manifest.dataFiles) ref.file],
      liveSources: liveRecords,
      idjBroughtIn: install.idjBroughtIn,
      idjPreExisting: [
        for (final r in idjResults)
          if (r.ok && r.preExisting && r.pluginId != null) r.pluginId!,
      ],
    );
    await _writeInstalledJson(dir, manifest, install);
    // 升级换 jar：旧账引用的 jar 若新账不再引用且无其它包引用，删。
    if (oldAccount != null) {
      for (final hash in oldAccount.jarSha256s) {
        if (!jarSha256s.contains(hash)) {
          await _releaseJarIfUnreferenced(hash);
        }
      }
    }
    await _clearUninstalledRecord(manifest.pluginId);
    if (manifest.dataFiles.isNotEmpty) {
      // 数据包刚落盘：让索引单例失效，本会话下次取索引即走
      // 数据路，不必等重启。
      WhosJsonIndex.invalidateCache();
      JavCodeMeta.invalidateCache();
    }
    r.emit(ApkInstallPhase.done);
    return install;
  }

  Future<void> _writeInstalledJson(
    Directory dir,
    ApkPluginManifest manifest,
    ApkPluginInstall install,
  ) async {
    await File('${dir.path}/installed.json').writeAsString(
      jsonEncode({
        'pluginId': manifest.pluginId,
        'name': manifest.name,
        'version': manifest.version,
        'installedAt': DateTime.now().toIso8601String(),
        'stations': [for (final row in manifest.stations) row.id],
        'jarSha256s': install.jarSha256s,
        'packageSha256': install.packageSha256,
        'dataFiles': [for (final ref in manifest.dataFiles) ref.file],
        'liveSources': [for (final r in install.liveRecords) r.toJson()],
        'idjBroughtIn': install.idjBroughtIn,
        'idjPreExisting': [
          for (final r in install.idjResults)
            if (r.ok && r.preExisting && r.pluginId != null) r.pluginId!,
        ],
      }),
    );
  }

  /// 单个 .idjplugin 转交：先 parse 出 id/version 与已装索引比对——
  /// 已装且版本相同记「先前已装」跳过安装（卸载总包时保留）；
  /// 未装或版本不同走 installBundleText 原链（覆盖即 idj 原升级路），
  /// 记「本包带入」。失败收成中文原因，不抛、不回滚其它区段。
  Future<ApkIdjTransferResult> _transferIdjBundle(
    String fileName,
    List<int> fileBytes,
  ) async {
    final store = SourceRegistry.instance.idjStore;
    try {
      final text = utf8.decode(fileBytes);
      final bundle = IdjPluginStore.parseBundleText(text);
      final pluginId = bundle.manifest.id;
      final index = await store.readIndex();
      final existing = index[pluginId];
      if (existing != null &&
          IdjPluginManifest.compareVersions(
                existing.version,
                bundle.manifest.version,
              ) ==
              0) {
        return ApkIdjTransferResult(
          file: fileName,
          ok: true,
          pluginId: pluginId,
          preExisting: true,
        );
      }
      await store.installBundleText(text);
      return ApkIdjTransferResult(file: fileName, ok: true, pluginId: pluginId);
    } catch (error) {
      return ApkIdjTransferResult(
        file: fileName,
        ok: false,
        error: idjPluginUserErrorText(error, 'JS 插件安装失败，请稍后重试'),
      );
    }
  }

  // ---------- 对账 ----------

  /// 对账进登记表：只动 apkPluginManaged 行；同 id 旧行 enabled
  /// 保留（升级覆盖不重置用户开关）；其余行（builtinManaged /
  /// 用户导入 / idj）原样。落位口复用 applyBuiltinSync 的整表落盘。
  /// 本会话没装过、只剩磁盘账的包：其登记行已在 prefs 里，按账上
  /// 站 id 原样保留，不重建（行字段以 prefs 为准）。
  Future<void> syncIntoRegistry() async {
    await _ensureAccountsLoaded();
    final registry = SourceRegistry.instance;
    await registry.load();
    final oldById = {for (final entry in registry.custom) entry.id: entry};
    final wanted = <SourceEntry>[];
    for (final install in _installed.values) {
      for (final entry in install.entries) {
        final old = oldById[entry.id];
        wanted.add(
          old != null && !old.enabled
              ? entry.copyWith(enabled: false)
              : entry,
        );
      }
    }
    for (final account in _accounts.values) {
      if (_installed.containsKey(account.pluginId)) continue;
      for (final stationId in account.stationIds) {
        final old = oldById[stationId];
        if (old != null && old.extra['apkPluginManaged'] == true) {
          wanted.add(old);
        }
      }
    }
    // 整表落位：非插件行原样；插件行只留对账算出的 wanted（升级被
    // 删的站就此摘行无残留，改名/改字段以 wanted 为准）；归属不明
    // （账目里没有）的插件行不动，防账目读取异常时误摘。
    final knownPluginIds = {..._installed.keys, ..._accounts.keys};
    final wantedById = {for (final entry in wanted) entry.id: entry};
    await registry.applyBuiltinSync([
      for (final entry in registry.custom)
        if (entry.extra['apkPluginManaged'] != true ||
            !knownPluginIds.contains(entry.extra['pluginId']))
          entry,
      ...wantedById.values,
    ]);
    // 直播包不走登记表，顺带把直播源组装刷新（启动对账、装包
    // 都会走到这里；卸载走 uninstall 里的显式刷新）。
    await refreshPluginLiveSources();
  }

  /// 组装已装直播包的直播源进 [LiveSources.pluginSources]：
  /// 本会话装过的包用内存账、只剩磁盘账的包按安装目录拼端点。
  /// 直播页选源弹窗读 LiveSources.builtin（原生＋manifest＋
  /// 插件＋哔哩哔哩），组装完即出列，不新增界面。
  Future<void> refreshPluginLiveSources() async {
    await _ensureAccountsLoaded();
    final packages =
        <({String name, String dirPath, List<ApkLiveSourceRecord> records})>[];
    final seen = <String>{};
    for (final install in _installed.values) {
      if (install.liveRecords.isEmpty) continue;
      seen.add(install.manifest.pluginId);
      packages.add((
        name: install.manifest.name,
        dirPath: install.installDir.path,
        records: install.liveRecords,
      ));
    }
    for (final account in _accounts.values) {
      if (account.liveSources.isEmpty || seen.contains(account.pluginId)) {
        continue;
      }
      final dir = await pluginDir(account.pluginId);
      packages.add((
        name: account.name,
        dirPath: dir.path,
        records: account.liveSources,
      ));
    }
    LiveSources.pluginSources = buildPluginLiveSources(packages);
  }

  /// 纯函数：直播包登记 → 直播源。本地文件行端点＝落盘路径、
  /// 远程行端点＝直链，两种都由 LiveSources.loadBuiltinListChannels
  /// 现行取数路消费；端点拼不出的行跳过。
  static List<LiveSource> buildPluginLiveSources(
    List<({String name, String dirPath, List<ApkLiveSourceRecord> records})>
    packages,
  ) {
    final sources = <LiveSource>[];
    for (final pkg in packages) {
      for (final record in pkg.records) {
        final endpoint = record.fileName.isNotEmpty
            ? '${pkg.dirPath}/live/${record.fileName}'
            : record.url;
        if (endpoint.isEmpty) continue;
        sources.add(
          LiveSource(
            id: record.id,
            name: record.name,
            description: '直播插件包 · ${pkg.name}',
            protocol: LiveProtocol.list,
            endpoints: [endpoint],
            group: record.name,
            adult: record.adult,
          ),
        );
      }
    }
    return sources;
  }

  // ---------- 卸载 ----------

  /// 卸载：摘该包全部登记行 + 删落盘目录 + 连带卸载本包带入的
  /// idj 插件（先前已装的保留）+ 释放不再被引用的共享 jar +
  /// 记「已卸载」版本（仓库隐藏用）。无残留。
  Future<void> uninstall(String pluginId) async {
    await _ensureAccountsLoaded();
    final install = _installed.remove(pluginId);
    final account = _accounts.remove(pluginId);
    final version =
        install?.manifest.version ?? account?.version ?? '';
    final jarSha256s = install?.jarSha256s ?? account?.jarSha256s ?? const [];
    final idjBroughtIn =
        install?.idjBroughtIn ?? account?.idjBroughtIn ?? const [];

    final registry = SourceRegistry.instance;
    await registry.load();
    await registry.applyBuiltinSync([
      for (final entry in registry.custom)
        if (entry.extra['pluginId'] != pluginId ||
            entry.extra['apkPluginManaged'] != true)
          entry,
    ]);
    final dir = await pluginDir(pluginId);
    if (await dir.exists()) await dir.delete(recursive: true);
    // 直播包/数据包的文件都在安装目录内，删目录即清干净；直播
    // 源组装随账刷新（本包的源就此消失）。
    await refreshPluginLiveSources();
    final hadDataFiles = (account?.dataFiles.isNotEmpty ?? false) ||
        (install?.manifest.dataFiles.isNotEmpty ?? false);
    if (hadDataFiles) {
      // 数据包已卸：索引单例失效，下次取索引回落资产路/空索引。
      WhosJsonIndex.invalidateCache();
      JavCodeMeta.invalidateCache();
    }

    // 连带卸载随包带入的 idj 插件：逐个走 IdjPluginStore.uninstall，
    // 其 onInstalledChanged 会触发 idj 登记对账；这里再显式对账一次
    // 兜底（未接线环境下也摘干净）。单个失败不拦其余与本体卸载。
    if (idjBroughtIn.isNotEmpty) {
      final store = registry.idjStore;
      for (final idjPluginId in idjBroughtIn) {
        try {
          await store.uninstall(idjPluginId);
        } catch (_) {}
      }
      try {
        await registry.syncIdjPluginSites();
      } catch (_) {}
    }
    for (final hash in jarSha256s) {
      await _releaseJarIfUnreferenced(hash);
    }
    if (version.isNotEmpty) {
      await _recordUninstalled(pluginId, version);
    }
  }

  /// 共享 jar 是否还被某个已装包（除 [excluding] 外）引用。
  Future<bool> _jarReferencedByOthers(
    File jarFile, {
    required String excluding,
  }) async {
    final name = jarFile.path.split('/').last;
    final hash = name.endsWith('.jar')
        ? name.substring(0, name.length - '.jar'.length)
        : name;
    return _jarReferenced(hash, excluding: excluding);
  }

  bool _jarReferenced(String hash, {required String excluding}) {
    for (final account in _accounts.values) {
      if (account.pluginId == excluding) continue;
      if (account.jarSha256s.contains(hash)) return true;
    }
    for (final install in _installed.values) {
      if (install.manifest.pluginId == excluding) continue;
      if (install.jarSha256s.contains(hash)) return true;
    }
    return false;
  }

  Future<void> _releaseJarIfUnreferenced(String hash) async {
    if (_jarReferenced(hash, excluding: '')) return;
    final file = await sharedJarFile(hash);
    if (await file.exists()) await file.delete();
  }

  // ---------- 只读头（投放扫描/关联防重用） ----------

  /// 只读包头解出的身份（不解全包、不落盘）：pluginId/包名/版本/
  /// 站数（stations 行 + idj 载荷段）。坏包抛 FormatException
  /// 带中文原因（魔数不对/头解析不过）。
  Future<ApkPackagePeek> peekPackageHeader(File file) async {
    final raf = await file.open();
    try {
      final head = await raf.read(10);
      if (head.length >= 4 &&
          head[0] == 0x46 &&
          head[1] == 0x58 &&
          head[2] == 0x50 &&
          head[3] == 0x4B) {
        if (head.length < 10) {
          throw const FormatException('无法识别：包头不完整');
        }
        final version = head[4] | (head[5] << 8);
        if (version != fxpFormatVersion) {
          throw FormatException('无法识别：包格式版本不支持（v$version）');
        }
        final headerLength =
            head[6] | (head[7] << 8) | (head[8] << 16) | (head[9] << 24);
        if (headerLength <= 0 || headerLength > 16 * 1024 * 1024) {
          throw const FormatException('无法识别：包头长度不对');
        }
        final headerBytes = await raf.read(headerLength);
        final Object? decoded;
        try {
          decoded = jsonDecode(utf8.decode(headerBytes));
        } catch (_) {
          throw const FormatException('无法识别：包头不是合法 JSON');
        }
        if (decoded is! Map) {
          throw const FormatException('无法识别：包头不是 JSON 对象');
        }
        final pluginId = '${decoded['pluginId'] ?? ''}'.trim();
        final pkgVersion = '${decoded['version'] ?? ''}'.trim();
        if (pluginId.isEmpty || pkgVersion.isEmpty) {
          throw const FormatException('无法识别：包头缺少 pluginId 或 version');
        }
        var stationCount = 0;
        final stationsRaw = decoded['stations'];
        if (stationsRaw is List) stationCount += stationsRaw.length;
        final payloadsRaw = decoded['payloads'];
        if (payloadsRaw is List) {
          for (final p in payloadsRaw) {
            if (p is Map && p['type'] == 'idj') stationCount++;
          }
        }
        return ApkPackagePeek(
          pluginId: pluginId,
          name: '${decoded['name'] ?? pluginId}',
          version: pkgVersion,
          stationCount: stationCount,
        );
      }
      if (head.length >= 4 &&
          head[0] == 0x50 &&
          head[1] == 0x4B &&
          head[2] == 0x03 &&
          head[3] == 0x04) {
        // 存量 zip 包：读清单条目解身份（迁移通道，口径同安装链）。
        final parsed = _readZipPackage(await file.readAsBytes());
        return ApkPackagePeek(
          pluginId: parsed.manifest.pluginId,
          name: parsed.manifest.name,
          version: parsed.manifest.version,
          stationCount:
              parsed.manifest.stations.length + parsed.manifest.idjBundles.length,
        );
      }
      throw const FormatException('无法识别：不是凡人站点包');
    } finally {
      await raf.close();
    }
  }

  /// 装成功后收走投放源文件（用户 2026-11-30 22:00 定版：包内
  /// 容已落进凡人内部插件存放区，投放夹里的源文件随即删除、不
  /// 留残件）。删除动作记安装日志（AppLog）；删失败只记日志、
  /// 不拦安装结果。只供投放夹路径调用——文件关联（源多为系统
  /// 内容流、不可及）与本地选文件、仓库下载都不走这里。
  Future<bool> _removeDropSourceFile(File file) async {
    try {
      if (!await file.exists()) return false;
      await file.delete();
      AppLog.i('apk-plugin', '投放源文件已收走：${file.path.split('/').last}');
      return true;
    } catch (error) {
      AppLog.w(
        'apk-plugin',
        '投放源文件收走失败（不影响安装）：${file.path}',
        error: error,
      );
      return false;
    }
  }

  // ---------- 投放夹扫描 ----------

  /// 扫投放夹（MYTV/plugins）：逐个只读头与安装账对账，三类处置
  /// （用户 2026-11-30 20:26 定版）：
  /// - 未装过 → [ApkDropStatus.pending]，进插件管理「投放夹待装」
  ///   列表，用户点装才走完整校验安装链；
  /// - 已装且投放版更高 → 静默自动装入（覆盖保 enabled），记
  ///   [ApkDropStatus.autoUpdated]，待装列表不留条目；
  /// - 已装同版/更高版 → [ApkDropStatus.skipped]，不列待装。
  /// 坏包记 [ApkDropStatus.unrecognized] 带中文原因，灰置不挡邻包。
  /// **装成功即收走源文件**（用户 2026-11-30 22:00 定版「装完
  /// 消失」，只限投放夹这一路——凡人自有目录、收得动）：本函数
  /// 的自动装新版装完即删（见 [_removeDropSourceFile]），待装点装
  /// 由向导带 removeSourceOnSuccess 装完删；失败/取消/无法识别
  /// 一律不删、原样留着。防重复仍靠安装账 pluginId+version 对
  /// 账；源文件收走后扫描自然不再列它，卸载后想再装须重新投放
  /// 或走仓库（旧口径「原文件不删、卸载重列」同日作废）。
  Future<List<ApkDropScanEntry>> scanDropFolder() async {
    final results = <ApkDropScanEntry>[];
    try {
      final dir = await dropPluginsDir();
      if (!await dir.exists()) return results;
      final files = <File>[];
      await for (final entity in dir.list()) {
        if (entity is File &&
            (entity.path.toLowerCase().endsWith('.exe') ||
                entity.path.toLowerCase().endsWith('.apk') ||
                // py 蜘蛛源文件（2026-12-02 分流扩围）：不再
                // 静默无视，列待装、点装走分流进站源登记。
                entity.path.toLowerCase().endsWith('.py'))) {
          files.add(entity);
        }
      }
      files.sort((a, b) => a.path.compareTo(b.path));
      final accounts = {
        for (final a in await listInstalled()) a.pluginId: a,
      };
      for (final file in files) {
        final fileName = file.path.split('/').last;
        final ApkPackagePeek peek;
        try {
          peek = await peekPackageHeader(file);
        } catch (error) {
          // .py 不是插件包、读包头必然失败：按扩展名列待装，
          // 身份用合成 peek（pluginId 只作扫描内占位、不进安装
          // 账对账），内容校验留到点装时（分流里的 class
          // Spider 门 + PyBridge.validate）。
          if (hasPyExtension(fileName)) {
            final base = fileName.substring(0, fileName.length - 3);
            results.add(
              ApkDropScanEntry(
                file: file,
                fileName: fileName,
                peek: ApkPackagePeek(
                  pluginId: 'localfile:$fileName',
                  name: base.isEmpty ? fileName : base,
                  version: 'py',
                  stationCount: 0,
                ),
                status: ApkDropStatus.pending,
              ),
            );
            continue;
          }
          results.add(
            ApkDropScanEntry(
              file: file,
              fileName: fileName,
              status: ApkDropStatus.unrecognized,
              error: error is FormatException
                  ? error.message
                  : '无法识别：包头解析失败',
            ),
          );
          continue;
        }
        final installed = accounts[peek.pluginId];
        if (installed == null) {
          results.add(
            ApkDropScanEntry(
              file: file,
              fileName: fileName,
              peek: peek,
              status: ApkDropStatus.pending,
            ),
          );
          continue;
        }
        if (IdjPluginManifest.compareVersions(peek.version, installed.version) >
            0) {
          try {
            final install = await installFromFile(file);
            await _removeDropSourceFile(file);
            accounts[peek.pluginId] = ApkPluginAccount(
              pluginId: peek.pluginId,
              name: install.manifest.name,
              version: install.manifest.version,
              stationIds: [for (final e in install.entries) e.id],
            );
            results.add(
              ApkDropScanEntry(
                file: file,
                fileName: fileName,
                peek: peek,
                status: ApkDropStatus.autoUpdated,
              ),
            );
          } catch (error) {
            results.add(
              ApkDropScanEntry(
                file: file,
                fileName: fileName,
                peek: peek,
                status: ApkDropStatus.pending,
                error: error is FormatException
                    ? error.message
                    : '自动装入失败，点装入可重试',
              ),
            );
          }
        } else {
          results.add(
            ApkDropScanEntry(
              file: file,
              fileName: fileName,
              peek: peek,
              status: ApkDropStatus.skipped,
            ),
          );
        }
      }
    } catch (_) {
      // 扫描整体失败不拦启动与插件管理面打开。
    }
    return results;
  }
}

/// 只读头解出的包身份（投放扫描与文件关联防重共用）。
class ApkPackagePeek {
  const ApkPackagePeek({
    required this.pluginId,
    required this.name,
    required this.version,
    required this.stationCount,
  });

  final String pluginId;
  final String name;
  final String version;
  final int stationCount;
}

/// 投放夹扫描的四类处置。
enum ApkDropStatus { pending, autoUpdated, skipped, unrecognized }

/// 投放夹里一个文件的扫描结果。
class ApkDropScanEntry {
  const ApkDropScanEntry({
    required this.file,
    required this.fileName,
    required this.status,
    this.peek,
    this.error,
  });

  final File file;
  final String fileName;
  final ApkDropStatus status;

  /// 识别成功时的包身份；无法识别时为空。
  final ApkPackagePeek? peek;

  /// 无法识别的中文原因，或自动装入失败的原因。
  final String? error;
}
