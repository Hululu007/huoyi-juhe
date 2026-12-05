// 系统画中画（PiP）批新功能套件：
// - 宽高比计算：真实尺寸/竖屏/极端比例夹取/未知尺寸兜底 16:9；
// - 通道结果映射：entered/denied/unsupported/failed/通道缺失，且
//   进窗参数（比例/自动进窗开关/播放态）透传无误；
// - 原生模式事件回 Dart 驱动 inPipMode（进出窗只翻模式位，不重建
//   播放器——进出窗不丢进度的 Dart 侧契约）；
// - 「按 Home 自动进画中画」偏好：默认关、落盘往返；
// - 小窗按钮显隐纯判定；
// - 播放器「更多」菜单的自动进窗开关行：有回调才摆、点开关回写。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/native_player.dart' show PlayerPlaybackInfo;
import 'package:fqapp/services/pip_window.dart';
import 'package:fqapp/services/platform_channel.dart';
import 'package:fqapp/services/playback_fallback.dart';
import 'package:fqapp/services/player_layout_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_sleep_timer.dart';
import 'package:fqapp/widgets/player/playlet_danmaku_settings.dart';
import 'package:fqapp/widgets/player/player_embed_menu.dart';

import 'support/fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('pipAspectFor 宽高比计算', () {
    test('横屏 1080p 按真实比例', () {
      expect(pipAspectFor(1920, 1080), const PipAspect(1777, 1000));
    });

    test('竖屏视频按真实比例', () {
      expect(pipAspectFor(720, 1280), const PipAspect(562, 1000));
    });

    test('方形视频 1:1', () {
      expect(pipAspectFor(1000, 1000), const PipAspect(1000, 1000));
    });

    test('超长竖视频夹到下限 0.42', () {
      expect(pipAspectFor(100, 10000), const PipAspect(420, 1000));
    });

    test('超宽横视频夹到上限 2.38', () {
      expect(pipAspectFor(10000, 100), const PipAspect(2380, 1000));
    });

    test('尺寸未知/非法退 16:9 兜底', () {
      expect(pipAspectFor(0, 1080), pipFallbackAspect);
      expect(pipAspectFor(1920, 0), pipFallbackAspect);
      expect(pipAspectFor(-1, -1), pipFallbackAspect);
      expect(pipFallbackAspect, const PipAspect(1777, 1000));
    });
  });

  group('PipWindowService 通道映射', () {
    const channel = MethodChannel('fqapp/pip');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    var supportedResult = true;
    Object? enterResult = 'entered';
    var enterThrows = false;

    setUp(() {
      calls.clear();
      supportedResult = true;
      enterResult = 'entered';
      enterThrows = false;
      SharedPreferences.setMockInitialValues({});
      PipWindowService.instance.resetForTest();
      PlayerPreferences.resetPipAutoEnterForTest();
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'isSupported':
            return supportedResult;
          case 'enterPip':
            if (enterThrows) {
              throw PlatformException(code: 'boom');
            }
            return enterResult;
          case 'permissionState':
            return 'allowed';
          case 'openPermissionSettings':
            return true;
          default:
            return null;
        }
      });
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('entered：参数透传（比例/开关/播放态）', () async {
      final outcome = await PipWindowService.instance.enterPip(
        videoWidth: 1920,
        videoHeight: 1080,
      );
      expect(outcome, PipEnterOutcome.entered);
      final enterCall = calls.singleWhere((c) => c.method == 'enterPip');
      final args = enterCall.arguments as Map;
      expect(args['aspectNum'], 1777);
      expect(args['aspectDen'], 1000);
      expect(args['autoEnter'], isFalse);
      expect(args['playbackActive'], isTrue);
    });

    test('自动进窗开关开时参数带 autoEnter=true', () async {
      await PlayerPreferences.setPipAutoEnter(true);
      await PipWindowService.instance.enterPip(
        videoWidth: 720,
        videoHeight: 1280,
      );
      final enterCall = calls.singleWhere((c) => c.method == 'enterPip');
      final args = enterCall.arguments as Map;
      expect(args['aspectNum'], 562);
      expect(args['autoEnter'], isTrue);
    });

    test('denied 映射为权限被拒', () async {
      enterResult = 'denied';
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.permissionDenied,
      );
    });

    test('unsupported 结果串映射为不支持', () async {
      enterResult = 'unsupported';
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.unsupported,
      );
    });

    test('未知结果串/异常映射为失败', () async {
      enterResult = 'weird';
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.failed,
      );
      PipWindowService.instance.resetForTest();
      enterThrows = true;
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.failed,
      );
    });

    test('设备不支持时不调 enterPip', () async {
      supportedResult = false;
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.unsupported,
      );
      expect(calls.where((c) => c.method == 'enterPip'), isEmpty);
    });

    test('通道缺失（无原生实现）按不支持处理', () async {
      // 先用在场通道把 isSupported 缓存成 true，再撤掉通道模拟缺失。
      expect(await PipWindowService.instance.isSupported(), isTrue);
      messenger.setMockMethodCallHandler(channel, null);
      expect(
        await PipWindowService.instance.enterPip(
          videoWidth: 1920,
          videoHeight: 1080,
        ),
        PipEnterOutcome.unsupported,
      );
    });

    test('原生模式事件驱动 inPipMode 进出', () async {
      final service = PipWindowService.instance;
      expect(service.inPipMode.value, isFalse);
      await PlatformChannels.notify('fqapp/pip', 'onPipModeChanged', true);
      expect(service.inPipMode.value, isTrue);
      await PlatformChannels.notify('fqapp/pip', 'onPipModeChanged', false);
      expect(service.inPipMode.value, isFalse);
    });
  });

  group('pipAutoEnter 偏好', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      PlayerPreferences.resetPipAutoEnterForTest();
    });

    test('默认关', () async {
      await PlayerPreferences.loadPipAutoEnter();
      expect(PlayerPreferences.pipAutoEnter.value, isFalse);
    });

    test('落盘往返：开后重载仍开', () async {
      await PlayerPreferences.setPipAutoEnter(true);
      expect(PlayerPreferences.pipAutoEnter.value, isTrue);
      PlayerPreferences.resetPipAutoEnterForTest();
      expect(PlayerPreferences.pipAutoEnter.value, isFalse);
      await PlayerPreferences.loadPipAutoEnter();
      expect(PlayerPreferences.pipAutoEnter.value, isTrue);
    });
  });

  group('buttonVisible 小窗按钮显隐', () {
    test('全条件满足才摆', () {
      expect(
        PipWindowService.buttonVisible(
          supported: true,
          hasPlayer: true,
          playing: true,
          hasError: false,
          inPip: false,
        ),
        isTrue,
      );
    });

    test('任一条件不满足不摆', () {
      bool v({
        bool supported = true,
        bool hasPlayer = true,
        bool playing = true,
        bool hasError = false,
        bool inPip = false,
      }) => PipWindowService.buttonVisible(
        supported: supported,
        hasPlayer: hasPlayer,
        playing: playing,
        hasError: hasError,
        inPip: inPip,
      );
      expect(v(supported: false), isFalse);
      expect(v(hasPlayer: false), isFalse);
      expect(v(playing: false), isFalse);
      expect(v(hasError: true), isFalse);
      expect(v(inPip: true), isFalse);
    });
  });

  group('更多菜单自动进画中画开关行', () {
    PlayerEmbedPageActions actions({
      bool pipAutoEnter = false,
      ValueChanged<bool>? onPipAutoEnterChanged,
    }) {
      return PlayerEmbedPageActions(
        seriesTitle: '测试剧',
        episodeLabel: '第3集',
        sourceLabel: '站点A',
        source: const EpisodeSource(
          'https://cdn.test/play.m3u8',
          '',
          [],
          null,
          [],
          {},
          'https://site.test/watch/123',
        ),
        sleepTimer: PlayerSleepTimer(),
        introSkipSeconds: 0,
        outroSkipSeconds: 0,
        onSkipSettingsChanged: (_, _) {},
        onReload: () {},
        decoder: VideoDecoderPreference.hardware,
        onDecoderChanged: (d) async {},
        backgroundPlay: false,
        onBackgroundPlayChanged: (_) {},
        pipAutoEnter: pipAutoEnter,
        onPipAutoEnterChanged: onPipAutoEnterChanged,
        mutedDefault: false,
        onMutedDefaultChanged: (_) {},
        adBlockEnabled: true,
        onAdBlockChanged: (_) {},
        fallbackMode: PlaybackFallbackMode.all,
        onFallbackModeChanged: (_) {},
        layoutMode: PlayerLayoutMode.immersive,
        onLayoutModeChanged: (_) {},
        episodeIndex: 2,
        episodeCount: 12,
      );
    }

    Future<void> openMenu(
      WidgetTester tester,
      PlayerEmbedPageActions pageActions,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showPlayerEmbedMenu(
                    context: context,
                    landscape: false,
                    player: FakeNativePlayer(),
                    rate: 1,
                    onOpenRatePanel: () {},
                    pageActions: pageActions,
                    loadInfo: () async => const PlayerInfoData(
                      seriesTitle: '测试剧',
                      episodeLabel: '第3集',
                      sourceLabel: '站点A',
                      sourceUrl: 'https://cdn.test/play.m3u8',
                      decoderPrefLabel: '硬解',
                      position: Duration(seconds: 65),
                      duration: Duration(minutes: 24),
                      rate: 1,
                      episodeIndex: 2,
                      episodeCount: 12,
                      native: PlayerPlaybackInfo(
                        videoWidth: 1920,
                        videoHeight: 1080,
                        videoMimeType: 'video/avc',
                        videoBitrate: 2500000,
                        bandwidthEstimate: 8000000,
                        decoderName: 'c2.android.avc.decoder',
                      ),
                    ),
                    danmakuEnabled: true,
                    onDanmakuEnabledChanged: (_) {},
                    danmakuSettings: const DanmakuSettings(),
                    onDanmakuSettingsChanged: (_) {},
                  ),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    Finder row() => find.byKey(const ValueKey('embed-menu-pip-auto-enter'));

    Future<void> scrollToRow(WidgetTester tester) async {
      final list = find.descendant(
        of: find.byKey(const ValueKey('player-embed-menu')),
        matching: find.byType(Scrollable),
      );
      for (var i = 0; i < 30 && row().evaluate().isEmpty; i++) {
        await tester.drag(list, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
    }

    testWidgets('有回调时摆行，点开关回写新值', (tester) async {
      bool? changed;
      await openMenu(
        tester,
        actions(onPipAutoEnterChanged: (value) => changed = value),
      );
      await scrollToRow(tester);
      expect(row(), findsOneWidget);
      await tester.tap(
        find.descendant(of: row(), matching: find.byType(Switch)),
      );
      await tester.pumpAndSettle();
      expect(changed, isTrue);
    });

    testWidgets('无回调时不摆行', (tester) async {
      await openMenu(tester, actions());
      await scrollToRow(tester);
      expect(row(), findsNothing);
    });
  });
}
