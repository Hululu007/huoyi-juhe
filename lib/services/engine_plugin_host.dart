import 'dart:io';

import 'package:flutter/services.dart';

/// 系统包登记值（原生侧 PackageManager 如实回读，见
/// AppUpdatePlugin 的 packageInfo/archiveInfo）。信任判定不在
/// 这里做，只搬运事实。
class EnginePackageInfo {
  const EnginePackageInfo({
    required this.packageName,
    this.installed = false,
    this.versionName = '',
    this.versionCode = 0,
    this.certSha256,
    this.nativeLibraryDir = '',
    this.sourceDir = '',
    this.enabled = true,
  });

  final String packageName;

  /// packageInfo 口径：系统里装没装。archiveInfo 口径恒为 false
  /// （那是文件不是已装包），调用方别混用。
  final bool installed;
  final String versionName;
  final int versionCode;

  /// 当前签名者证书 SHA-256（hex 小写）；读不到为 null。
  final String? certSha256;

  /// 系统解压的原生库目录（后续步跨包 dlopen 的取址面）。
  final String nativeLibraryDir;
  final String sourceDir;

  /// 系统侧启用状态（被停用的包 installed 仍为 true、此值为 false）。
  final bool enabled;

  factory EnginePackageInfo.fromMap(Map<dynamic, dynamic> map) =>
      EnginePackageInfo(
        packageName: '${map['package'] ?? ''}',
        installed: map['installed'] == true,
        versionName: '${map['versionName'] ?? ''}',
        versionCode: (map['versionCode'] as num?)?.toInt() ?? 0,
        certSha256: (map['certSha256'] as String?)?.trim().toLowerCase(),
        nativeLibraryDir: '${map['nativeLibraryDir'] ?? ''}',
        sourceDir: '${map['sourceDir'] ?? ''}',
        enabled: map['enabled'] != false,
      );
}

/// 引擎插件的原生包通道（复用 fqapp/appupdate 通道，与自更新
/// 的 appInfo/installApk 同桥）。非安卓或通道缺失时全部降级为
/// 「未装/读不到」，不抛——引擎缺失是功能级降级，永不拖垮主体。
class EnginePluginHost {
  EnginePluginHost([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel('fqapp/appupdate');

  final MethodChannel _channel;

  /// 本包（宿主自己）的当前签名者证书 SHA-256。信任校验以它为
  /// 锚：引擎包与宿主同值即同钥同签，不写死指纹常量（换钥/轮换
  /// 后两边同滚，不用改代码）。
  Future<String?> ownCertSha256() async {
    if (!Platform.isAndroid) return null;
    try {
      final value = await _channel.invokeMethod<String>('ownCertSha256');
      final text = value?.trim().toLowerCase() ?? '';
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 本包签名血统的全部证书 SHA-256（现行签名者＋历史签名者，
  /// 归一化去重保序）。信任校验的血统感知口径用：引擎包由血统
  /// 内任一把凡人钥签出（例如轮换前出厂的旧钥单签引擎包），与
  /// 现行签名者同属一个签名身份。读不到回空列表，调用方按无历
  /// 史处理、退回现行单值口径，绝不因此放宽。
  Future<List<String>> ownCertLineageSha256() async {
    if (!Platform.isAndroid) return const [];
    try {
      final value = await _channel.invokeMethod<String>(
        'ownCertLineageSha256',
      );
      if (value == null) return const [];
      final seen = <String>{};
      final out = <String>[];
      for (final part in value.split('\n')) {
        final text = part.trim().toLowerCase();
        if (text.isNotEmpty && seen.add(text)) out.add(text);
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  /// 查一个包在系统里的登记状态（未装回 installed=false）。
  Future<EnginePackageInfo> packageInfo(String packageName) async {
    if (!Platform.isAndroid) return EnginePackageInfo(packageName: packageName);
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'packageInfo',
        {'package': packageName},
      );
      if (raw == null) return EnginePackageInfo(packageName: packageName);
      return EnginePackageInfo.fromMap(raw);
    } catch (_) {
      return EnginePackageInfo(packageName: packageName);
    }
  }

  /// 解析一个 APK 文件的登记值（包名/版本/签名者证书）：安装前
  /// 的信任校验靠它，不真装就能验。读不出回 null。
  Future<EnginePackageInfo?> archiveInfo(String path) async {
    if (!Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        'archiveInfo',
        {'path': path},
      );
      if (raw == null) return null;
      final info = EnginePackageInfo.fromMap(raw);
      return info.packageName.isEmpty ? null : info;
    } catch (_) {
      return null;
    }
  }

  /// 调起系统卸载确认（卸不卸由用户在系统弹窗里定）。宿主自己
  /// 不可卸（原生侧已拦），回 false。
  Future<bool> requestUninstall(String packageName) async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('requestUninstall', {
            'package': packageName,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
