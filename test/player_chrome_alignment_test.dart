import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/mpv_player_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/widgets/player/unified_chrome_spec.dart';

class _FakeStore implements ReaderStore {
  Map<String, dynamic>? entry;

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async =>
      entry == null ? null : Map<String, dynamic>.from(entry!);

  @override
  Future<void> addHistory(Map<String, dynamic> value) async {
    entry = Map<String, dynamic>.from(value);
  }

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {}

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {}

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async => <String>{};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {}

  @override
  Future<void> forgetWatchedEpisodes(String id) async {}
}

List<Chapter> _eps() => [
      for (var i = 0; i < 2; i++)
        Chapter(itemId: 'ep-$i', title: '第 ${i + 1} 集', volumeName: ''),
    ];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UnifiedChromeSpec 与 EXO 铬层现值逐值对齐', () {
    test('seek 两态配色与铬层 StorySeekBar 接线同值', () {
      // video_player_chrome.dart 竖屏常驻条接线：
      // shortSeries 已播 0xFFFA6725／轨 0x4DFFFFFF；通用白／white24。
      expect(
        UnifiedChromeSpec.seekProgressColor(shortSeries: true),
        const Color(0xFFFA6725),
      );
      expect(
        UnifiedChromeSpec.seekTrackColor(shortSeries: true),
        const Color(0x4DFFFFFF),
      );
      expect(
        UnifiedChromeSpec.seekProgressColor(shortSeries: false),
        Colors.white,
      );
      expect(
        UnifiedChromeSpec.seekTrackColor(shortSeries: false),
        Colors.white24,
      );
      // 圆钮跟已播色走，绝不回落主题 primary。
      expect(
        UnifiedChromeSpec.seekThumbColor(shortSeries: true),
        const Color(0xFFFA6725),
      );
      expect(
        UnifiedChromeSpec.seekThumbColor(shortSeries: false),
        Colors.white,
      );
    });

    test('顶/底渐变色表与 stops 与铬层全屏/横屏同值', () {
      expect(UnifiedChromeSpec.topGradientColors, const [
        Color(0xB3000000),
        Color(0x80000000),
        Color(0x00000000),
      ]);
      expect(UnifiedChromeSpec.topGradientStops, const [0, .55, 1]);
      expect(UnifiedChromeSpec.bottomGradientColors, const [
        Color(0x00000000),
        Color(0x66000000),
        Color(0xB3000000),
      ]);
      expect(UnifiedChromeSpec.bottomGradientStops, const [0, .5, 1]);
    });

    test('隐藏延时 3 秒、轨高 3、圆钮半径 6、时间文字色', () {
      expect(
        UnifiedChromeSpec.controlsHideDelay,
        const Duration(seconds: 3),
      );
      expect(UnifiedChromeSpec.seekTrackHeight, 3);
      expect(UnifiedChromeSpec.seekThumbRadius, 6);
      expect(UnifiedChromeSpec.timeCurrentColor, Colors.white);
      expect(UnifiedChromeSpec.timeTotalColor, const Color(0xB3FFFFFF));
      expect(UnifiedChromeSpec.stageFillColor, Colors.black);
    });
  });

  group('MpvPlayerPage 接线不回归', () {
    testWidgets('无 libmpv 环境仍落中文错误面并带切回 EXO（既有行为）',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: MpvPlayerPage(
            bookId: 'b1',
            title: '测试剧',
            eps: _eps(),
            startIndex: 0,
            historyStore: _FakeStore(),
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/v.mp4',
            },
            onFallbackToExo: (episodeIndex, position) {},
          ),
        ),
      );
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MpvPlayerPage), findsOneWidget);
      expect(find.textContaining('切回 EXO'), findsWidgets);
      // 错误面在场时底部条（含 Slider）不出现，规格接线不改变这一行为。
      expect(find.byType(Slider), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
