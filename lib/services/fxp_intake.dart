import 'dart:io';

import 'package:flutter/services.dart';

import 'apk_plugin_stations.dart';
import 'idj_plugin_store.dart';
import 'routed_file_import.dart';

/// .exe 文件关联的 Dart 侧接收（AndroidManifest 里 MainActivity 的
/// VIEW intent-filter 双路——MIME 路 application/x-fanren-exe 与
/// 扩展名路 .exe pathPattern——把「用凡人打开」拉起本 App，原生侧
/// MainActivity 把数据 Uri 存下，见 fqapp/fxp_intake 通道）。
///
/// 接住链：取 Uri → 原生先把文件流拷进自有缓存目录（content://
/// 的流是一次性的，这一步是硬要求）→ 通道只回本地路径 → 走
/// [ApkPluginStations.installFromFile] 同一条安装链（与投放夹
/// 扫描、仓库下载、本地选文件汇合到同一入口）。
/// 防重复：装前只读头与安装账按 pluginId+version 对账，已装同版
/// 直接回「已装入」结果、不重复建行。桌面/通道不存在时回 null，
/// 不拦启动。
class FxpIntake {
  FxpIntake._();

  static const MethodChannel _channel = MethodChannel('fqapp/fxp_intake');

  /// 测试接缝：非 null 时用它代替原生通道取待装文件路径。
  static Future<String?> Function()? debugPendingFileProvider;

  /// 最近一次装入结果的人话（供插件管理区段补显示：冷启时主装配
  /// 先装了，进区段时把结果提示补出来，只显示一次）。
  static String? _lastOutcome;

  static String? takeLastOutcome() {
    final outcome = _lastOutcome;
    _lastOutcome = null;
    return outcome;
  }

  /// 取走待装文件路径（取走即清）；没有待装文件回 null。
  static Future<String?> takePendingFilePath() async {
    final provider = debugPendingFileProvider;
    if (provider != null) return provider();
    try {
      return await _channel.invokeMethod<String>('takePendingFile');
    } catch (_) {
      return null;
    }
  }

  /// 只读头 + 安装账对账：该文件已装同版时回包名，否则回 null
  /// （向导路先查它，已装同版只提示不重装）。
  static Future<String?> alreadyInstalledName(File file) async {
    try {
      final stations = ApkPluginStations.instance;
      final peek = await stations.peekPackageHeader(file);
      final accounts = await stations.listInstalled();
      for (final account in accounts) {
        if (account.pluginId == peek.pluginId &&
            IdjPluginManifest.compareVersions(account.version, peek.version) ==
                0) {
          return peek.name;
        }
      }
    } catch (_) {}
    return null;
  }

  /// 有待装文件就装：成功回 (alreadyInstalled=false, install)；
  /// 已装同版回 (alreadyInstalled=true, name)；没有待装文件回
  /// null；失败抛中文原因（FormatException 原样，其余收成兜底）。
  static Future<
    ({bool alreadyInstalled, String name, ApkPluginInstall? install})?
  >
  installPendingFile() async {
    final path = await takePendingFilePath();
    if (path == null || path.isEmpty) return null;
    final file = File(path);
    // 内容嗅探分流（2026-12-02）：外部打开进来的不一定是插件
    // 包——py/js/JSON 源文件与 m3u 列表各回各的导入路，与向导
    // 批量路（installPackagesBatch）同一套分流函数；包与二进
    // 制回 null 才继续走下面的装载器链。分流自身 IO 异常时
    // 不拦：落回装载器链给原因。
    try {
      final routed = await importRoutedFile(file);
      if (routed != null) {
        if (!routed.ok) {
          throw FormatException(routed.error ?? '文件导入失败');
        }
        _lastOutcome = '已导入：${routed.name}';
        return (alreadyInstalled: false, name: routed.name, install: null);
      }
    } on FormatException {
      rethrow;
    } catch (_) {}
    final stations = ApkPluginStations.instance;
    // 防重复对账：只读头拿身份，已装同版不重复走安装链。
    try {
      final peek = await stations.peekPackageHeader(file);
      final accounts = await stations.listInstalled();
      for (final account in accounts) {
        if (account.pluginId == peek.pluginId &&
            IdjPluginManifest.compareVersions(account.version, peek.version) ==
                0) {
          _lastOutcome = '「${peek.name}」已装入';
          return (alreadyInstalled: true, name: peek.name, install: null);
        }
      }
    } catch (_) {
      // 读头失败不拦：让安装链自己给中文原因。
    }
    try {
      final install = await stations.installFromFile(file);
      _lastOutcome = '已装入站点：${install.manifest.name}';
      return (
        alreadyInstalled: false,
        name: install.manifest.name,
        install: install,
      );
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('站点插件包安装失败，请稍后重试');
    }
  }
}
