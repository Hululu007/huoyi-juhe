import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'apk_plugin_repo.dart';
import 'app_update.dart';
import 'engine_plugin_host.dart';
import 'engine_plugin_index.dart';
import 'engine_plugin_trust.dart';

typedef EngineIndexFetcher = Future<String> Function(Uri uri);
typedef EnginePackageFetcher = Future<List<int>> Function(Uri uri);
typedef EngineApkInstaller = Future<({String code, String message})?>
Function(String path);
typedef EngineSupportDir = Future<Directory> Function();

/// 引擎包仓库客户端（引擎外置第 0 步）：与站点包仓库共用同一份
/// index.json（地址同 apkPluginRepoIndexUrl），只消费其中的
/// DS 格式 env 条目。安装链一道闸接一道闸，任何一道不过都不把
/// 文件交给系统安装器：
/// 身份（凡人官方条目）→ 下载 → 完整性（sha256 优先、md5 兜底，
/// 与索引登记比对）→ 落盘解析（包名/版本与登记一致）→ 信任
/// （包名在登记表内＋签名与宿主同钥）→ 系统安装器（复用自更新
/// 的 AppUpdateBridge.installApk 通道，已在产验证）。
/// 返回 null = 已调起系统安装器；返回字符串 = 给用户的中文原因。
class EnginePluginRepo {
  EnginePluginRepo({
    EngineIndexFetcher? indexFetcher,
    EnginePackageFetcher? packageFetcher,
    EnginePluginHost? host,
    EngineApkInstaller? installer,
    EngineSupportDir? supportDir,
    this.indexUrl = apkPluginRepoIndexUrl,
  }) : _indexFetcher = indexFetcher ?? _defaultFetchIndex,
       _packageFetcher = packageFetcher ?? _defaultFetchPackage,
       _host = host ?? EnginePluginHost(),
       _installer = installer ?? AppUpdateBridge.instance.installApk,
       _supportDir = supportDir ?? getApplicationSupportDirectory;

  final String indexUrl;
  final EngineIndexFetcher _indexFetcher;
  final EnginePackageFetcher _packageFetcher;
  final EnginePluginHost _host;
  final EngineApkInstaller _installer;
  final EngineSupportDir _supportDir;

  static Future<String> _defaultFetchIndex(Uri uri) async {
    final response = await http.get(uri).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw FormatException('仓库索引拉取失败（HTTP ${response.statusCode}）');
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }

  static Future<List<int>> _defaultFetchPackage(Uri uri) async {
    final response = await http
        .get(uri)
        .timeout(const Duration(seconds: 120));
    if (response.statusCode != 200) {
      throw FormatException('引擎包下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  /// 拉索引并解析 DS 格式条目（fxp1 条目由 ApkPluginRepo 各取）。
  Future<EnginePluginIndex> fetchIndex() async {
    final text = await _indexFetcher(Uri.parse(indexUrl));
    return parseEnginePluginIndex(text, indexUrl: indexUrl);
  }

  /// 引擎包落盘文件（每引擎一份、装新版覆盖）：不放临时目录——
  /// 系统安装器是异步读文件的，临时文件抢删会让安装读空。
  Future<File> packageFile(String packageName) async {
    final root = await _supportDir();
    final dir = Directory('${root.path}/engine_packages');
    if (!await dir.exists()) await dir.create(recursive: true);
    return File('${dir.path}/$packageName.apk');
  }

  /// 走完整安装链。成功（已调起安装器）回 null，失败回中文原因。
  Future<String?> install(EnginePluginEntry entry) async {
    if (!isFanrenOfficialEngine(entry)) {
      return EngineTrust.verdictMessage(
        EngineTrustVerdict.packageNotAllowed,
      );
    }
    final List<int> bytes;
    try {
      bytes = await _packageFetcher(entry.url);
    } catch (error) {
      return '引擎包下载失败，请检查网络后重试（$error）';
    }
    // 完整性：登记了 sha256 用 sha256，只登记 md5 用 md5（DS
    // 索引口径），两样都没有的条目不装（没法验的包不进安装链）。
    if (entry.sha256.isNotEmpty) {
      if (sha256.convert(bytes).toString() != entry.sha256) {
        return '引擎包校验失败：下载内容与仓库登记不一致，已取消安装';
      }
    } else if (entry.md5.isNotEmpty) {
      if (md5.convert(bytes).toString() != entry.md5) {
        return '引擎包校验失败：下载内容与仓库登记不一致，已取消安装';
      }
    } else {
      return '仓库条目没有登记校验值，没法确认包没被动过，已取消安装';
    }
    final file = await packageFile(entry.pkg!);
    await file.writeAsBytes(bytes, flush: true);
    // 落盘解析：包名/版本必须与登记一致（防索引与包错位）。
    final info = await _host.archiveInfo(file.path);
    if (info == null || info.packageName.isEmpty) {
      await _deleteQuietly(file);
      return EngineTrust.verdictMessage(EngineTrustVerdict.archiveUnreadable);
    }
    if (info.packageName != entry.pkg ||
        (info.versionName.isNotEmpty &&
            compareEngineVersions(info.versionName, entry.version) != 0)) {
      await _deleteQuietly(file);
      return '引擎包与仓库登记对不上（包名或版本不一致），已取消安装';
    }
    // 信任：包名登记表＋与宿主同钥（血统感知：宿主血统内的凡
    // 人钥同样放行），任一不过不给安装器。
    final ownCert = await _host.ownCertSha256();
    final ownLineage = await _host.ownCertLineageSha256();
    final verdict = EngineTrust.evaluate(
      info: info,
      ownCertSha256: ownCert,
      ownCertLineageSha256: ownLineage,
    );
    if (verdict != EngineTrustVerdict.trusted) {
      await _deleteQuietly(file);
      return EngineTrust.verdictMessage(verdict);
    }
    final error = await _installer(file.path);
    if (error != null) return error.message;
    return null;
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {}
  }
}
