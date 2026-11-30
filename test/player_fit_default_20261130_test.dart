import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/player_display_preferences.dart';
import 'package:fqapp/services/player_panel_preferences.dart';
import 'package:fqapp/widgets/player/player_video_layout.dart';

/// 2026-11-30 18:52 用户更正定版：播放画面默认完整显示（整幅入
/// 框、不裁边），铺满降为手动切换档、切了落盘记住。08:57 的默
/// 认铺满（loadFillScreen 缺省 true＋竖屏浏览态恒铺满）就此作废
/// ——真机实报红果竖屏短剧在详情面板展开的扁视口里被铺满裁掉
/// 一大截、人物脸被切（截图 15841_8_fvui）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('默认完整显示', () {
    test('未存过值 → loadFillScreen 恒 false（竖屏/横屏同口径）', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await PlayerPanelPreferences.loadFillScreen(), isFalse);
      expect(
        await PlayerPanelPreferences.loadFillScreen(portrait: false),
        isFalse,
      );
    });

    test('画面档位未存过 → loadMode 为 null（调用方按撑满开关推导）', () async {
      SharedPreferences.setMockInitialValues({});
      expect(await PlayerDisplayPreferences.loadMode(), isNull);
    });
  });

  group('铺满可切回＋选择落盘', () {
    test('saveFillScreen(true) 落盘后 loadFillScreen 为 true（铺满）', () async {
      SharedPreferences.setMockInitialValues({});
      await PlayerPanelPreferences.saveFillScreen(true);
      expect(await PlayerPanelPreferences.loadFillScreen(), isTrue);
      // 再切回完整显示同样落盘优先，不被缺省覆盖。
      await PlayerPanelPreferences.saveFillScreen(false);
      expect(await PlayerPanelPreferences.loadFillScreen(), isFalse);
    });

    test('画面档位落盘往返：zoom 存入后读回 zoom', () async {
      SharedPreferences.setMockInitialValues({});
      await PlayerDisplayPreferences.saveMode(PlayerDisplayMode.zoom);
      expect(
        await PlayerDisplayPreferences.loadMode(),
        PlayerDisplayMode.zoom,
      );
      await PlayerDisplayPreferences.saveMode(PlayerDisplayMode.fit);
      expect(await PlayerDisplayPreferences.loadMode(), PlayerDisplayMode.fit);
    });

    test('fitFor：撑满关 → contain（全屏也不例外），撑满开 → fillFrame', () {
      expect(
        PlayerVideoLayout.fitFor(fillScreen: false, fullScreen: false),
        VideoFit.contain,
      );
      expect(
        PlayerVideoLayout.fitFor(fillScreen: false, fullScreen: true),
        VideoFit.contain,
      );
      expect(
        PlayerVideoLayout.fitFor(fillScreen: true, fullScreen: true),
        VideoFit.fillFrame,
      );
    });
  });

  group('截图同款几何（竖屏机＋详情面板展开＋9:16 竖屏剧）', () {
    // 复刻真机截图的版式量：竖屏窗、面板展开（fraction 与静止位
    // 同为竖屏片源的 .55），视口被压扁。旧口径（撑满开＋
    // forceFill）下视频矩形远超视口高、只剩约三成画面；新默认
    // （撑满关）下整幅画面入框、矩形不溢出视口。
    PlayerVideoLayout layoutFor(bool fillScreen) =>
        PlayerVideoLayout.calculate(
          window: const Size(390, 844),
          insets: const EdgeInsets.only(top: 24),
          videoSize: const Size(9, 16),
          fit: PlayerVideoLayout.fitFor(
            fillScreen: fillScreen,
            fullScreen: false,
          ),
          panelFraction: .55,
          restingPanelFraction: .55,
          forceFill: fillScreen,
        );

    test('默认（撑满关）：视频矩形完整落在视口内、不裁边', () {
      final layout = layoutFor(false);
      expect(layout.video.width, lessThanOrEqualTo(layout.viewport.width + .1));
      expect(
        layout.video.height,
        lessThanOrEqualTo(layout.viewport.height + .1),
      );
      // 完整显示时画面贴满视口高（9:16 在扁视口里以高为限）。
      expect(layout.video.height, closeTo(layout.viewport.height, .1));
    });

    test('手动切铺满（撑满开）：视频矩形溢出视口（裁边）——旧病复现路径仍在档位里', () {
      final layout = layoutFor(true);
      expect(layout.video.height, greaterThan(layout.viewport.height));
    });
  });
}
