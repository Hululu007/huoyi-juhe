import 'package:flutter/services.dart';

/// 全屏方向请求的两组取值：横屏允许左右两个方向（跟随握持），竖屏只
/// 钉 portraitUp（竖版片源铺满竖屏的既有口径）。
const fullscreenLandscapeOrientations = [
  DeviceOrientation.landscapeLeft,
  DeviceOrientation.landscapeRight,
];
const fullscreenPortraitOrientations = [DeviceOrientation.portraitUp];

/// 进全屏时该请求哪个方向——纯决策，供播放页 chrome 与测试共用。
///
/// - [entryLandscape]（feed「横屏钮」入场）一律横屏，与片源无关；
/// - 尺寸未知（任一维 ≤ 0）回 null：不发新请求、保持当前方向。连播切
///   集的新播放器还没解码时最常见，按任一侧兜底都会让正在看的方向突
///   然翻一下（issue #59）；
/// - 其余按**显示**宽高比判：原生上报的 videoWidth/videoHeight
///   是编码尺寸，旋转元数据（90/270）未计入时显示宽高与编码宽高正
///   好互换。判据必须与 NativePlayer.displayAspectRatio 同口径先
///   互换再比，否则编码竖版、显示横版的片源（手机拍摄/带旋转标记的
///   转码源）会被误判成竖版，进全屏反把竖屏钉死——画面明明横着放、
///   全屏却转不过来。
List<DeviceOrientation>? fullscreenOrientationsFor({
  required bool entryLandscape,
  required int videoWidth,
  required int videoHeight,
  required int rotationCorrection,
}) {
  if (entryLandscape) return fullscreenLandscapeOrientations;
  if (videoWidth <= 0 || videoHeight <= 0) return null;
  final swapped = (rotationCorrection ~/ 90) % 2 == 1;
  final displayWidth = swapped ? videoHeight : videoWidth;
  final displayHeight = swapped ? videoWidth : videoHeight;
  return displayHeight > displayWidth
      ? fullscreenPortraitOrientations
      : fullscreenLandscapeOrientations;
}
