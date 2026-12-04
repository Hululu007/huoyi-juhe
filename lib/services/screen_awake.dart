import 'package:flutter/services.dart';

import 'platform_channel.dart';

/// 看剧/阅读期间把屏幕顶住：还有人在播就不许系统按超时锁屏。
///
/// 为什么要有它：系统「自动锁屏」到点会直接息屏，长剧、竖滑短剧正看得起劲
/// 也会被锁。原生侧是一条 `FLAG_KEEP_SCREEN_ON` 窗口标志（
/// `fqapp/reader` 通道的 `keepScreenOn`），同一个标志谁都能开谁都能关——
/// 所以这里按持有者记账，只在「从没人要」到「有人要」/「一个不剩」时才真正
/// 动旗标，阅读页和播放页撞在一起也不会互相把对方的常亮关掉。
class ScreenAwake {
  ScreenAwake._();

  static const AppMethodChannel _channel = AppMethodChannel('fqapp/reader');

  /// 正在要求常亮的页面（阅读页 'reader'、短剧 feed 'drama'、播放页……）。
  static final Set<String> _owners = <String>{};

  static bool get active => _owners.isNotEmpty;

  static int _seq = 0;

  /// 给每个页面发一个唯一持有者名：同一个页面类开两份时，谁退都不会把
  /// 另一份的常亮顺手关掉。
  static String owner(String prefix) => '$prefix#${_seq++}';

  /// 已经下发给原生侧的旗标状态（true=正在顶住屏幕）。
  static bool _applied = false;

  /// 让 [owner] 这个页面要求/放弃常亮。重复调用无副作用。
  static Future<void> set(String owner, bool on) async {
    final bool changed = on ? _owners.add(owner) : _owners.remove(owner);
    if (!changed) return;
    final bool keep = _owners.isNotEmpty;
    if (keep == _applied) return;
    _applied = keep;
    try {
      await _channel.invokeMethod<void>('keepScreenOn', {'on': keep});
    } on MissingPluginException {
      // 桌面端没有这条原生桥，忽略。
      _applied = !keep;
    } on PlatformException {
      // 界面还没挂上窗口时忽略；activity 重建会自己把旗标清掉。
      _applied = !keep;
    }
  }
}
