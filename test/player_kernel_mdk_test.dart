import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/kernel_player_page.dart';
import 'package:fqapp/pages/mdk_player_page.dart';
import 'package:fqapp/pages/mpv_player_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/mdk_subtitle_overlay.dart';
import 'package:fqapp/services/player_kernel.dart';
import 'package:fqapp/services/player_preferences.dart';
import 'package:fqapp/services/player_tracks.dart';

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

  group('MDK 外挂字幕叠加解析', () {
    test('SRT：序号＋逗号毫秒＋多行台词，标签剥掉', () {
      final cues = parseTimedTextCues(
        '1\n'
        '00:00:01,000 --> 00:00:03,500\n'
        '第一句<i>台词</i>\n'
        '\n'
        '2\n'
        '00:00:04,000 --> 00:00:05,000\n'
        '第二句\n'
        '跨两行\n',
      );
      expect(cues.length, 2);
      expect(cues[0].start, const Duration(seconds: 1));
      expect(cues[0].end, const Duration(milliseconds: 3500));
      expect(cues[0].text, '第一句台词');
      expect(cues[1].text, '第二句\n跨两行');
    });

    test('WebVTT：点毫秒＋无序号＋结束戳带位置参数', () {
      final cues = parseTimedTextCues(
        'WEBVTT\n'
        '\n'
        '00:00:02.000 --> 00:00:04.250 position:50%\n'
        'VTT 台词\n',
      );
      expect(cues.length, 1);
      expect(cues.single.start, const Duration(seconds: 2));
      expect(cues.single.end, const Duration(milliseconds: 4250));
      expect(cues.single.text, 'VTT 台词');
    });

    test('subtitleCueAt：命中区间内、间隙与越界回 null', () {
      final cues = parseTimedTextCues(
        '1\n00:00:01,000 --> 00:00:02,000\n甲\n\n'
        '2\n00:00:05,000 --> 00:00:06,000\n乙\n',
      );
      expect(
        subtitleCueAt(cues, const Duration(milliseconds: 1500))?.text,
        '甲',
      );
      expect(subtitleCueAt(cues, const Duration(seconds: 3)), isNull);
      expect(subtitleCueAt(cues, const Duration(seconds: 5))?.text, '乙');
      expect(subtitleCueAt(cues, Duration.zero), isNull);
    });

    test('mdkOverlaySubtitleSupported：srt/vtt 可叠加、ass 不行', () {
      expect(
        mdkOverlaySubtitleSupported(
          const ExternalSubtitle(url: 'https://x/a.srt', format: 'srt'),
        ),
        isTrue,
      );
      expect(
        mdkOverlaySubtitleSupported(
          const ExternalSubtitle(url: 'https://x/a.vtt'),
        ),
        isTrue,
      );
      expect(
        mdkOverlaySubtitleSupported(
          const ExternalSubtitle(url: 'https://x/a.ass', format: 'ass'),
        ),
        isFalse,
      );
    });
  });

  group('KernelPlayerPage 路由（MDK）', () {
    setUp(() {
      PlayerPreferences.resetKernelForTest();
      debugPlatformIsAndroidOverride = null;
    });
    tearDown(() {
      debugPlatformIsAndroidOverride = null;
      PlayerPreferences.kernel.value = PlaybackKernel.exo;
    });

    testWidgets('选 MDK＋安卓 → 构建 MDK 页；测试机无 MDK 时落中文错误面带切回 EXO',
        (tester) async {
      debugPlatformIsAndroidOverride = true;
      PlayerPreferences.kernel.value = PlaybackKernel.mdk;
      await tester.pumpWidget(
        MaterialApp(
          home: KernelPlayerPage(
            bookId: 'b1',
            title: '测试剧',
            eps: _eps(),
            startIndex: 0,
            historyStore: _FakeStore(),
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/v.mp4',
            },
          ),
        ),
      );
      // 起播链是异步的：多泵几帧让取源→注册/建内核走到失败落点。
      for (var i = 0; i < 30; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MdkPlayerPage), findsOneWidget);
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.byType(MpvPlayerPage), findsNothing);
      expect(find.textContaining('切回 EXO'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('forceExo 时即便选了 MDK 也走 PlayerPage', (tester) async {
      debugPlatformIsAndroidOverride = true;
      PlayerPreferences.kernel.value = PlaybackKernel.mdk;
      await tester.pumpWidget(
        MaterialApp(
          home: KernelPlayerPage(
            bookId: 'b1',
            title: '测试剧',
            eps: _eps(),
            startIndex: 0,
            historyStore: _FakeStore(),
            contentLoader: (_) async => {
              'video_url': 'https://example.invalid/v.mp4',
            },
            forceExo: true,
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(find.byType(MdkPlayerPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
