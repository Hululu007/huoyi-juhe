import 'package:flutter/material.dart';

/// 播放界面统一规格（镜像批件②）：EXO 全屏铬层是全套规格方，
/// MPV 全屏面（MpvPlayerPage）按本文件取值对齐，两面共用同一套
/// 控件配色／渐变／隐藏延时，禁止再各自写字面量漂移。
///
/// 取值出处（EXO 铬层现值，逐值抄录）：
/// - 顶渐变：lib/widgets/video_player_chrome.dart 全屏/横屏顶栏
///   （colors [0xB3000000, 0x80000000, 0x00000000]、stops [0, .55, 1]）。
/// - 底渐变：同文件横屏底栏 _landscapeBar
///   （colors [0x00000000, 0x66000000, 0xB3000000]、stops [0, .5, 1]）。
/// - seek 已播/轨色：同文件 StorySeekBar 接线处两态——
///   shortSeries 时已播 0xFFFA6725／轨 0x4DFFFFFF，
///   通用形态已播 Colors.white／轨 Colors.white24。
/// - 自动隐藏延时：同文件 _scheduleHide 的 3 秒。
/// - 时间文字：同文件横屏底栏——当前 Colors.white、
///   总长 0xB3FFFFFF。
/// - seek 轨道高 3／圆钮半径 6：本批定版的 Slider 形态规格
///   （MPV 面用 Material Slider 落地，轨高与圆钮按此值）。
///
/// 改规格只改这一处：EXO 铬层若改值，先改本文件再同步铬层接线，
/// 两面不许出现第二份字面量。
abstract final class UnifiedChromeSpec {
  /// 控件自动隐藏延时（EXO 铬层 _scheduleHide 同值）。
  static const Duration controlsHideDelay = Duration(seconds: 3);

  /// 顶栏渐变（自上而下压暗到透明）。
  static const List<Color> topGradientColors = [
    Color(0xB3000000),
    Color(0x80000000),
    Color(0x00000000),
  ];
  static const List<double> topGradientStops = [0, .55, 1];

  /// 底栏渐变（自上而下透明到压暗）。
  static const List<Color> bottomGradientColors = [
    Color(0x00000000),
    Color(0x66000000),
    Color(0xB3000000),
  ];
  static const List<double> bottomGradientStops = [0, .5, 1];

  /// seek 已播色：shortSeries 橙／通用白。
  static Color seekProgressColor({required bool shortSeries}) =>
      shortSeries ? const Color(0xFFFA6725) : Colors.white;

  /// seek 轨道色：shortSeries 半透白／通用 white24。
  static Color seekTrackColor({required bool shortSeries}) =>
      shortSeries ? const Color(0x4DFFFFFF) : Colors.white24;

  /// seek 圆钮色：与已播色同值（本批定版：MPV 面 Slider 的
  /// activeTrackColor 与 thumbColor 都取已播色，不许回落主题色——
  /// 真机截图里圆钮吃主题色正是要堵的漏网形态）。
  static Color seekThumbColor({required bool shortSeries}) =>
      seekProgressColor(shortSeries: shortSeries);

  /// Slider 轨道高。
  static const double seekTrackHeight = 3;

  /// Slider 圆钮半径。
  static const double seekThumbRadius = 6;

  /// 时间文字：当前时间色／总长色。
  static const Color timeCurrentColor = Colors.white;
  static const Color timeTotalColor = Color(0xB3FFFFFF);

  /// 画面填充底色：黑（防留带/未出画时露主题底）。
  static const Color stageFillColor = Colors.black;
}
