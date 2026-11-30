import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// 测试覆写平台判定（生产恒为 null，勿在业务代码里赋值）。
@visibleForTesting
bool? debugPlatformIsAndroidOverride;

/// 播放器内核（多内核批）：EXO 是自研原生通道的 ExoPlayer（现行默认，
/// 全部既有播放面都走它）；MPV 是 media_kit 的 libmpv（安卓包自
/// 本批起带 media_kit_libs_android_video，与火蚁同版本同路线）。
///
/// 选择只影响全屏播放页的起播路由（见 KernelPlayerPage）：内嵌
/// 预览、直播、听书仍走 EXO 通道，能力差见本批报告。本文件只放
/// 纯逻辑（枚举、解析、生效判定），存取在 [PlayerPreferences] 里
/// 按 pipAutoEnter 的同款内存同步读口径落盘。
enum PlaybackKernel {
  exo('exo', 'EXO', '系统原生内核，功能最全，默认使用'),
  mpv('mpv', 'MPV', '字幕格式支持更全（.sub／VobSub 可直接显示）');

  const PlaybackKernel(this.id, this.label, this.description);

  final String id;
  final String label;
  final String description;

  static PlaybackKernel parse(String? value) => PlaybackKernel.values
      .firstWhere((k) => k.id == value, orElse: () => PlaybackKernel.exo);
}

/// 实际生效的内核：只有安卓端且用户选了 MPV 才走 MPV；桌面端
/// 播放链形态不同（既有 media_kit 路径不在本批路由内）、其余
/// 平台一律维持 EXO 路径，不被这个偏好惊扰。
PlaybackKernel effectivePlaybackKernel(
  PlaybackKernel selected, {
  bool? isAndroid,
}) {
  final android =
      isAndroid ?? debugPlatformIsAndroidOverride ?? Platform.isAndroid;
  if (!android) return PlaybackKernel.exo;
  return selected;
}
