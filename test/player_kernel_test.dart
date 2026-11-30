import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/kernel_player_page.dart';
import 'package:fqapp/pages/mpv_player_page.dart';
import 'package:fqapp/pages/player_page.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/mpv_subtitle_delivery.dart';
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

  group('PlaybackKernel.parse', () {
    test('mpv/exo 互认，未知值回默认 EXO', () {
      expect(PlaybackKernel.parse('mpv'), PlaybackKernel.mpv);
      expect(PlaybackKernel.parse('exo'), PlaybackKernel.exo);
      expect(PlaybackKernel.parse(null), PlaybackKernel.exo);
      expect(PlaybackKernel.parse('ijk'), PlaybackKernel.exo);
      expect(PlaybackKernel.parse(''), PlaybackKernel.exo);
    });

    test('三核齐全：mdk 可解析、枚举恰好三值', () {
      expect(PlaybackKernel.parse('mdk'), PlaybackKernel.mdk);
      expect(PlaybackKernel.values, [
        PlaybackKernel.exo,
        PlaybackKernel.mpv,
        PlaybackKernel.mdk,
      ]);
    });
  });

  group('effectivePlaybackKernel', () {
    test('只有安卓＋选了 MPV 才生效 MPV', () {
      expect(
        effectivePlaybackKernel(PlaybackKernel.mpv, isAndroid: true),
        PlaybackKernel.mpv,
      );
      expect(
        effectivePlaybackKernel(PlaybackKernel.mpv, isAndroid: false),
        PlaybackKernel.exo,
      );
      expect(
        effectivePlaybackKernel(PlaybackKernel.exo, isAndroid: true),
        PlaybackKernel.exo,
      );
    });

    test('安卓＋选了 MDK 生效 MDK，非安卓回 EXO', () {
      expect(
        effectivePlaybackKernel(PlaybackKernel.mdk, isAndroid: true),
        PlaybackKernel.mdk,
      );
      expect(
        effectivePlaybackKernel(PlaybackKernel.mdk, isAndroid: false),
        PlaybackKernel.exo,
      );
    });
  });

  group('PlayerPreferences.kernel 存取', () {
    setUp(() {
      PlayerPreferences.resetKernelForTest();
    });

    test('落盘值 mpv 读回为 MPV', () async {
      SharedPreferences.setMockInitialValues({'player_kernel_id': 'mpv'});
      await PlayerPreferences.loadKernel();
      expect(PlayerPreferences.kernel.value, PlaybackKernel.mpv);
    });

    test('无落盘值默认 EXO；setKernel 写回落盘', () async {
      SharedPreferences.setMockInitialValues({});
      await PlayerPreferences.loadKernel();
      expect(PlayerPreferences.kernel.value, PlaybackKernel.exo);
      await PlayerPreferences.setKernel(PlaybackKernel.mpv);
      expect(PlayerPreferences.kernel.value, PlaybackKernel.mpv);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('player_kernel_id'), 'mpv');
    });

    test('落盘值 mdk 读回为 MDK；setKernel(mdk) 写回落盘', () async {
      SharedPreferences.setMockInitialValues({'player_kernel_id': 'mdk'});
      await PlayerPreferences.loadKernel();
      expect(PlayerPreferences.kernel.value, PlaybackKernel.mdk);
      await PlayerPreferences.setKernel(PlaybackKernel.exo);
      await PlayerPreferences.setKernel(PlaybackKernel.mdk);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('player_kernel_id'), 'mdk');
    });
  });

  group('mpvSubtitleDeliveryUrl（VobSub 配对改写）', () {
    const sub = ExternalSubtitle(
      url: '/data/movie/ABC-123.sub',
      format: 'sub',
      lang: 'zh',
    );

    test('本地 .sub 有同名 .idx → 递交 .idx', () {
      final delivered = mpvSubtitleDeliveryUrl(
        sub,
        fileExists: (p) => p == '/data/movie/ABC-123.idx',
      );
      expect(delivered, Uri.file('/data/movie/ABC-123.idx').toString());
    });

    test('本地 .sub 无 .idx → 原样（文本字幕 mpv 自认）', () {
      final delivered = mpvSubtitleDeliveryUrl(sub, fileExists: (_) => false);
      expect(delivered, sub.url);
    });

    test('远程 .sub 不做配对改写', () {
      const remote = ExternalSubtitle(
        url: 'https://example.com/subs/ABC-123.sub',
        format: 'sub',
      );
      expect(
        mpvSubtitleDeliveryUrl(remote, fileExists: (_) => true),
        remote.url,
      );
    });

    test('非 .sub 字幕原样；format 空时按扩展名认', () {
      const srt = ExternalSubtitle(url: '/data/movie/a.srt', format: 'srt');
      expect(mpvSubtitleDeliveryUrl(srt, fileExists: (_) => true), srt.url);
      const noFormat = ExternalSubtitle(url: '/data/movie/b.sub');
      expect(
        mpvSubtitleDeliveryUrl(
          noFormat,
          fileExists: (p) => p.endsWith('.idx'),
        ),
        Uri.file('/data/movie/b.idx').toString(),
      );
    });

    test('prepareMpvSubtitles：源字幕逐条改写、远程视频不扫目录', () async {
      final source = EpisodeSource(
        'https://example.com/v.mp4',
        '',
        const [],
        null,
        const [
          ExternalSubtitle(url: 'https://example.com/a.sub', format: 'sub'),
          ExternalSubtitle(url: 'https://example.com/b.srt', format: 'srt'),
        ],
      );
      final prepared = await prepareMpvSubtitles(source);
      expect(prepared.map((s) => s.url), [
        'https://example.com/a.sub',
        'https://example.com/b.srt',
      ]);
    });
  });

  group('KernelPlayerPage 路由', () {
    setUp(() {
      PlayerPreferences.resetKernelForTest();
      debugPlatformIsAndroidOverride = null;
    });
    tearDown(() {
      debugPlatformIsAndroidOverride = null;
      PlayerPreferences.kernel.value = PlaybackKernel.exo;
    });

    testWidgets('默认（EXO）构建 PlayerPage 而非 MPV 页', (tester) async {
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
      await tester.pump();
      expect(find.byType(PlayerPage), findsOneWidget);
      expect(find.byType(MpvPlayerPage), findsNothing);
      // PlayerPage 自带周期/一次性定时器，卸树后冲掉，免收尾不变量报错。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('选 MPV＋安卓 → 构建 MPV 页；测试机无 libmpv 时落中文错误面带切回 EXO',
        (tester) async {
      debugPlatformIsAndroidOverride = true;
      PlayerPreferences.kernel.value = PlaybackKernel.mpv;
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
      // 起播链是异步的：多泵几帧让取源→建内核走到失败落点。
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.byType(MpvPlayerPage), findsOneWidget);
      expect(find.byType(PlayerPage), findsNothing);
      expect(find.textContaining('切回 EXO'), findsWidgets);
    });

    testWidgets('forceExo 时即便选了 MPV 也走 PlayerPage', (tester) async {
      debugPlatformIsAndroidOverride = true;
      PlayerPreferences.kernel.value = PlaybackKernel.mpv;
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
      expect(find.byType(MpvPlayerPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 10));
    });
  });
}
