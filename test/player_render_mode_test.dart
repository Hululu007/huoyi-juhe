// EXO 渲染方式切换（渲染切换批）新功能套件：
// - PlayerRenderMode.parse 未知值回默认表面；
// - PlayerPreferences.renderMode：未存→表面、存 texture→纹理、
//   set 后落盘往返；
// - NativePlayer.create 通道参数带已解析的 renderMode（起播路径
//   只读内存值、不 await 读盘）；
// - 菜单「渲染方式」行仅在接线了回调的面（EXO 全屏页）出现，
//   未接线（MPV/MDK/内嵌口径）不摆行；点选回调带新值。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/native_player.dart';
import 'package:fqapp/services/playback_fallback.dart';
import 'package:fqapp/services/player_layout_preferences.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_sleep_timer.dart';
import 'package:fqapp/widgets/player/player_embed_menu.dart';

import 'support/fakes.dart';

const _methods = MethodChannel('fqapp/native_player');
const _eventMethods = MethodChannel('fqapp/native_player/events');
const _codec = StandardMethodCodec();

Future<void> _sendEvent(Map<String, dynamic> event) =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          _eventMethods.name,
          _codec.encodeSuccessEnvelope(event),
          (_) {},
        );

PlayerEmbedPageActions _actions({
  PlayerRenderMode? renderMode,
  void Function(PlayerRenderMode)? onRenderMode,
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
    ),
    sleepTimer: PlayerSleepTimer(),
    introSkipSeconds: 0,
    outroSkipSeconds: 0,
    onSkipSettingsChanged: (_, _) {},
    onReload: () {},
    decoder: VideoDecoderPreference.hardware,
    onDecoderChanged: (_) async {},
    backgroundPlay: false,
    onBackgroundPlayChanged: (_) {},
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
    renderMode: renderMode,
    onRenderModeChanged: onRenderMode,
  );
}

Widget _menuApp(PlayerEmbedPageActions actions) {
  return MaterialApp(
    home: Scaffold(
      body: PlayerEmbedMenuBody(
        player: FakeNativePlayer(),
        rate: 1,
        onOpenRatePanel: () {},
        pageActions: actions,
        loadInfo: () async => const PlayerInfoData(
          seriesTitle: '测试剧',
          episodeLabel: '第3集',
          sourceLabel: '站点A',
          sourceUrl: 'https://cdn.test/play.m3u8',
          decoderPrefLabel: '硬解',
          position: Duration.zero,
          duration: Duration(minutes: 24),
          rate: 1,
          episodeIndex: 2,
          episodeCount: 12,
        ),
      ),
    ),
  );
}

Future<void> _scrollMenuToEnd(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.drag(find.byType(ListView), const Offset(0, -500));
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlayerRenderMode.parse', () {
    test('surface/texture 互认，未知值回默认表面', () {
      expect(PlayerRenderMode.parse('surface'), PlayerRenderMode.surface);
      expect(PlayerRenderMode.parse('texture'), PlayerRenderMode.texture);
      expect(PlayerRenderMode.parse(null), PlayerRenderMode.surface);
      expect(PlayerRenderMode.parse(''), PlayerRenderMode.surface);
      expect(PlayerRenderMode.parse('vulkan'), PlayerRenderMode.surface);
    });
  });

  group('PlayerPreferences.renderMode 存取', () {
    setUp(() {
      PlayerPreferences.resetRenderModeForTest();
    });

    test('未存偏好时默认表面', () async {
      SharedPreferences.setMockInitialValues({});
      await PlayerPreferences.loadRenderMode();
      expect(PlayerPreferences.renderMode.value, PlayerRenderMode.surface);
    });

    test('落盘值 texture 读回为纹理', () async {
      SharedPreferences.setMockInitialValues({
        'player_render_mode': 'texture',
      });
      await PlayerPreferences.loadRenderMode();
      expect(PlayerPreferences.renderMode.value, PlayerRenderMode.texture);
    });

    test('setRenderMode 落盘往返：写 texture 后重读仍是纹理', () async {
      SharedPreferences.setMockInitialValues({});
      await PlayerPreferences.loadRenderMode();
      await PlayerPreferences.setRenderMode(PlayerRenderMode.texture);
      expect(PlayerPreferences.renderMode.value, PlayerRenderMode.texture);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('player_render_mode'), 'texture');
      PlayerPreferences.resetRenderModeForTest();
      await PlayerPreferences.loadRenderMode();
      expect(PlayerPreferences.renderMode.value, PlayerRenderMode.texture);
    });
  });

  group('NativePlayer.create 渲染方式通道参数', () {
    late List<MethodCall> calls;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      PlayerPreferences.resetRenderModeForTest();
      calls = [];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_eventMethods, (_) async => null);
      messenger.setMockMethodCallHandler(_methods, (call) async {
        calls.add(call);
        if (call.method == 'create') {
          return {'playerId': 71};
        }
        return null;
      });
    });

    tearDown(() {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(_methods, null);
      messenger.setMockMethodCallHandler(_eventMethods, null);
      PlayerPreferences.resetRenderModeForTest();
    });

    Future<Map<dynamic, dynamic>> createArgs(WidgetTester tester) async {
      final player = NativePlayer();
      final creation = player.create('https://example.invalid/v.mp4', '');
      await tester.pump();
      await _sendEvent({'playerId': 71, 'type': 'created', 'value': 9});
      await tester.pump();
      await creation;
      final args = calls
          .singleWhere((call) => call.method == 'create')
          .arguments as Map<dynamic, dynamic>;
      await player.dispose();
      await tester.pump(const Duration(seconds: 31));
      return args;
    }

    testWidgets('默认（表面）下发 renderMode=surface', (tester) async {
      final args = await createArgs(tester);
      expect(args['renderMode'], 'surface');
    });

    testWidgets('偏好为纹理时下发 renderMode=texture', (tester) async {
      PlayerPreferences.renderMode.value = PlayerRenderMode.texture;
      final args = await createArgs(tester);
      expect(args['renderMode'], 'texture');
    });
  });

  group('菜单渲染方式行', () {
    testWidgets('接线回调时行出现，点选纹理回调带新值', (tester) async {
      // 选择弹层在默认 800x600 测试面下会溢出（「纹理」行落到面外
      // 点不到）：把测试面加高，纯脚手架修正、断言不变。
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      PlayerRenderMode? picked;
      await tester.pumpWidget(
        _menuApp(
          _actions(
            renderMode: PlayerRenderMode.surface,
            onRenderMode: (value) => picked = value,
          ),
        ),
      );
      await tester.pump();
      await _scrollMenuToEnd(tester);
      final row = find.byKey(const ValueKey('embed-menu-render-mode'));
      expect(row, findsOneWidget);
      expect(find.text('渲染方式'), findsOneWidget);
      await tester.tap(row);
      await tester.pump(const Duration(milliseconds: 350));
      // 选项在弹层自己的滚动区下方，先滚到可见再点（纯脚手架）。
      await tester.ensureVisible(find.text('纹理'));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('纹理'));
      await tester.pump(const Duration(milliseconds: 350));
      expect(picked, PlayerRenderMode.texture);
    });

    testWidgets('未接线回调时不摆行（MPV/MDK/内嵌面口径）', (tester) async {
      await tester.pumpWidget(_menuApp(_actions()));
      await tester.pump();
      await _scrollMenuToEnd(tester);
      expect(
        find.byKey(const ValueKey('embed-menu-render-mode')),
        findsNothing,
      );
      expect(find.text('渲染方式'), findsNothing);
    });
  });
}
