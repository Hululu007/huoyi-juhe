import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'apk_plugin_repo.dart';
import 'app_update.dart';

/// DS 独立应用的点装链（2026-12-03 DS 应用插件适配）：这些应用
/// 与凡人零耦合，DS 市场对它们也只是「下载后跳系统安装器」，
/// 凡人同法——下载 → 按索引 md5 校验 → 落应用支持目录 →
/// 经自更新现成桥（AppUpdateBridge.installApk，宿主
/// AppUpdatePlugin 的 FileProvider 通道）调起系统安装器，
/// 装不装、装成什么样由系统安装器与用户决定，凡人不建账、
/// 不冒充已装状态。
///
/// 落盘位置定在应用支持目录 ds_apps/：file_paths.xml 的
/// files-path 覆盖整个 filesDir，FileProvider 能读；不用临时
/// 目录（安装器是异步读文件，临时文件被清会装到一半失败）。
/// 同一条目重复点装直接覆盖同一文件重走安装器（系统侧对
/// 已装应用就是覆盖装/打开语义，与 DS 一致）。

typedef DsApkBytesFetcher = Future<List<int>> Function(Uri uri);
typedef DsApkInstallLauncher = Future<({String code, String message})?>
    Function(String path);

class DsAppInstaller {
  DsAppInstaller({
    DsApkBytesFetcher? bytesFetcher,
    DsApkInstallLauncher? installLauncher,
    Future<Directory> Function()? supportDirProvider,
  }) : _bytesFetcher = bytesFetcher ?? _defaultFetchBytes,
       _installLauncher = installLauncher ?? _defaultLaunchInstall,
       _supportDirProvider = supportDirProvider;

  static final DsAppInstaller instance = DsAppInstaller();

  final DsApkBytesFetcher _bytesFetcher;
  final DsApkInstallLauncher _installLauncher;
  final Future<Directory> Function()? _supportDirProvider;

  static Future<List<int>> _defaultFetchBytes(Uri uri) async {
    final response = await http.get(uri).timeout(const Duration(minutes: 5));
    if (response.statusCode != 200) {
      throw FormatException('应用下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  static Future<({String code, String message})?> _defaultLaunchInstall(
    String path,
  ) => AppUpdateBridge.instance.installApk(path);

  Future<Directory> _appsDir() async {
    final support = await (_supportDirProvider?.call() ??
        getApplicationSupportDirectory());
    final dir = Directory('${support.path}/ds_apps');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 下载并校验、落盘，回落盘文件。md5 不符抛中文
  /// FormatException 且不留文件（DS 索引只有 md5，口径如实：
  /// 只防下错/下坏，不防索引本身被替换）。
  Future<File> downloadVerified(DsMarketEntry entry) async {
    final bytes = await _bytesFetcher(entry.url);
    final actual = md5.convert(bytes).toString();
    if (actual != entry.md5) {
      throw const FormatException('应用校验失败：下载内容与仓库登记不一致，已取消安装');
    }
    final dir = await _appsDir();
    final safeId = entry.id.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    final file = File('${dir.path}/$safeId.apk');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  /// 下载校验落盘后调起系统安装器。回 null = 安装器已打开
  /// （装不装由用户在系统界面决定）；回 (代码, 文案) = 桥侧
  /// 失败（install_permission 表示已跳系统设置页请用户授权，
  /// 文案即桥侧原文，调用方原样提示即可）。
  Future<({String code, String message})?> downloadAndLaunchInstall(
    DsMarketEntry entry,
  ) async {
    final file = await downloadVerified(entry);
    return _installLauncher(file.path);
  }
}
