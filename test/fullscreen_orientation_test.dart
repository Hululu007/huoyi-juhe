import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/fullscreen_orientation.dart';
import 'package:fqapp/widgets/video_player_chrome.dart';

import 'support/fakes.dart';

/// 全屏方向决策：原生上报的是编码尺寸 + 独立的旋转修正，进全屏的
/// 横竖必须按显示尺寸判。此前 chrome 直接比编码宽高，编码竖版、
/// 显示横版的片源（90/270 旋转元数据）点「全屏观看」会被钉回竖屏。
void main() {
  group('fullscreenOrientationsFor (pure decision)', () {
    test('plain landscape goes landscape', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1920,
          videoHeight: 1080,
          rotationCorrection: 0,
        ),
        fullscreenLandscapeOrientations,
      );
    });

    test('plain portrait stays portrait', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1080,
          videoHeight: 1920,
          rotationCorrection: 0,
        ),
        fullscreenPortraitOrientations,
      );
    });

    test('unknown size requests nothing', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 0,
          videoHeight: 0,
          rotationCorrection: 0,
        ),
        isNull,
      );
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1920,
          videoHeight: 0,
          rotationCorrection: 90,
        ),
        isNull,
      );
    });

    test('entry landscape wins over any source shape', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: true,
          videoWidth: 1080,
          videoHeight: 1920,
          rotationCorrection: 0,
        ),
        fullscreenLandscapeOrientations,
      );
      expect(
        fullscreenOrientationsFor(
          entryLandscape: true,
          videoWidth: 0,
          videoHeight: 0,
          rotationCorrection: 0,
        ),
        fullscreenLandscapeOrientations,
      );
    });

    test('coded portrait with 90 rotation displays landscape', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 720,
          videoHeight: 1280,
          rotationCorrection: 90,
        ),
        fullscreenLandscapeOrientations,
      );
    });

    test('coded portrait with 270 rotation displays landscape', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 720,
          videoHeight: 1280,
          rotationCorrection: 270,
        ),
        fullscreenLandscapeOrientations,
      );
    });

    test('coded landscape with 90 rotation displays portrait', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1280,
          videoHeight: 720,
          rotationCorrection: 90,
        ),
        fullscreenPortraitOrientations,
      );
    });

    test('180 rotation does not swap', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1920,
          videoHeight: 1080,
          rotationCorrection: 180,
        ),
        fullscreenLandscapeOrientations,
      );
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1080,
          videoHeight: 1920,
          rotationCorrection: 180,
        ),
        fullscreenPortraitOrientations,
      );
    });

    test('square stays landscape (not taller than wide)', () {
      expect(
        fullscreenOrientationsFor(
          entryLandscape: false,
          videoWidth: 1080,
          videoHeight: 1080,
          rotationCorrection: 0,
        ),
        fullscreenLandscapeOrientations,
      );
    });
  });

  group('chrome applies the decision with the player rotation', () {
    setUp(
      () =>
          SharedPreferences.setMockInitialValues({'player_playback_rate': 1.0}),
    );

    testWidgets('rotated portrait-coded video goes landscape fullscreen', (
      tester,
    ) async {
      final requests = <List<String>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            final arguments = call.arguments;
            if (arguments is List) {
              requests.add(arguments.map((value) => '$value').toList());
            }
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      // 编码 1080x1920、旋转 90：画面实际横着放。修复前点全屏请求的是
      // portraitUp（照编码宽高比），真机表现为进了全屏仍竖屏。
      final player = FakeNativePlayer(
        width: 1080,
        height: 1920,
        rotationCorrection: 90,
      );
      await tester.pumpWidget(_app(player));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全屏'));
      await tester.pumpAndSettle();
      expect(requests, isNotEmpty);
      expect(requests.last, [
        'DeviceOrientation.landscapeLeft',
        'DeviceOrientation.landscapeRight',
      ]);

      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    });

    testWidgets('rotated landscape-coded video stays portrait fullscreen', (
      tester,
    ) async {
      final requests = <List<String>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            final arguments = call.arguments;
            if (arguments is List) {
              requests.add(arguments.map((value) => '$value').toList());
            }
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      final player = FakeNativePlayer(
        width: 1920,
        height: 1080,
        rotationCorrection: 270,
      );
      await tester.pumpWidget(_app(player));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('全屏'));
      await tester.pumpAndSettle();
      expect(requests, isNotEmpty);
      expect(requests.last, ['DeviceOrientation.portraitUp']);

      await tester.pumpWidget(const SizedBox.shrink());
      await player.dispose();
    });
  });
}

Widget _app(FakeNativePlayer player) => MaterialApp(
  home: VideoPlayerChrome(
    player: player,
    episodes: [
      Chapter(itemId: '1', title: '第一集', volumeName: ''),
      Chapter(itemId: '2', title: '第二集', volumeName: ''),
    ],
    currentIndex: 0,
    duration: player.duration,
    playing: true,
    shortSeries: false,
    onSelectEpisode: (index) async {},
    onError: (error) => throw error,
    child: const ColoredBox(color: Colors.black),
  ),
);
