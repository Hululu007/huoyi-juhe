import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_inline_player.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/inline_video_playback.dart';
import 'package:fqapp/services/playback_resume.dart';
import 'package:fqapp/services/quality_memory.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

MediaItem _series(String id) => MediaItem(
  id: id,
  title: '$id 作品',
  cover: '',
  author: '演员',
  badge: '',
  ep: '全2集',
  kind: 'video',
  seriesId: id,
);

Map<String, dynamic> _entry({
  String episodeId = 'a-2',
  int episode = 1,
  double position = 45,
  double duration = 120,
}) => {
  'id': 'a',
  'kind': 'video',
  'title': 'a 作品',
  'bookId': 'a',
  'seriesId': 'a',
  'episodeId': episodeId,
  'chapterId': episodeId,
  'episode': episode,
  'progress': duration > 0 ? position / duration : 0.0,
  'position': position,
  'duration': duration,
  'maxScroll': duration,
  'cover': '',
  'time': 1000,
};

void main() {
  group('PlaybackResume 统一位置判定', () {
    final episodes = [
      Chapter(itemId: 'a-1', title: '第1集', volumeName: ''),
      Chapter(itemId: 'a-2', title: '第2集', volumeName: ''),
    ];

    test('同集续位：存了第2集 45 秒，问第2集给 45 秒', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(),
          episodes: episodes,
          episodeIndex: 1,
        ),
        const Duration(seconds: 45),
      );
    });

    test('不同集不串：存了第2集，问第1集不给位置', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(),
          episodes: episodes,
          episodeIndex: 0,
        ),
        isNull,
      );
    });

    test('开头几秒等于没看：3 秒不续', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(position: 3),
          episodes: episodes,
          episodeIndex: 1,
        ),
        isNull,
      );
    });

    test('看完不续：剩 2 秒判看完，从头播', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(position: 118),
          episodes: episodes,
          episodeIndex: 1,
        ),
        isNull,
      );
    });

    test('满位不续：位置等于总时长', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(position: 120),
          episodes: episodes,
          episodeIndex: 1,
        ),
        isNull,
      );
    });

    test('总时长未知时信任位置：duration 为 0 也续', () {
      expect(
        PlaybackResume.resumePositionForEpisode(
          saved: _entry(position: 45, duration: 0),
          episodes: episodes,
          episodeIndex: 1,
        ),
        const Duration(seconds: 45),
      );
    });

    test('单片作品不认线路 id：episodeId 变了照样续（演员库换线）', () {
      expect(
        PlaybackResume.resumePositionFromEntry(
          _entry(episodeId: 'line-xyz', position: 66),
        ),
        const Duration(seconds: 66),
      );
    });

    test('单片作品：空条目/开头/看完都不续', () {
      expect(PlaybackResume.resumePositionFromEntry(null), isNull);
      expect(
        PlaybackResume.resumePositionFromEntry(_entry(position: 2)),
        isNull,
      );
      expect(
        PlaybackResume.resumePositionFromEntry(_entry(position: 119)),
        isNull,
      );
    });
  });

  group('InlineVideoPlayback 重开续播（短剧 feed 面）', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      QualityMemory.clearForTesting();
    });
    tearDown(QualityMemory.clearForTesting);

    InlineVideoPlayback session(
      MemoryReaderStore store,
      List<ControlledNativePlayer> players,
    ) => InlineVideoPlayback(
      directoryLoader: (id, tab) async => [
        [
          Chapter(itemId: '$id-1', title: '第 1 集', volumeName: '剧集'),
          Chapter(itemId: '$id-2', title: '第 2 集', volumeName: '剧集'),
        ],
      ],
      contentLoader: (itemId, tab) async => {
        'video_url': 'https://example.invalid/$itemId.mp4',
      },
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
      historyStore: store,
    );

    test('重开同剧：续到存下的集与位置（seek 到 45 秒）', () async {
      final store = MemoryReaderStore()..entry = _entry();
      final players = <ControlledNativePlayer>[];
      final s = session(store, players);
      addTearDown(s.dispose);

      await s.activate(_series('a'));
      expect(s.activeVid.value, 'a-2');
      expect(players.single.calls, contains('seek:45000ms'));
    });

    test('存的是别集：显式选第 1 集不套第 2 集的位置', () async {
      final store = MemoryReaderStore()..entry = _entry();
      final players = <ControlledNativePlayer>[];
      final s = session(store, players);
      addTearDown(s.dispose);

      await s.activate(_series('a'), startEpisodeIndex: 0);
      expect(s.activeVid.value, 'a-1');
      expect(
        players.single.calls.where((call) => call.startsWith('seek:')),
        isEmpty,
      );
    });

    test('看完的集重开从头：不 seek', () async {
      final store = MemoryReaderStore()
        ..entry = _entry(episodeId: 'a-1', episode: 0, position: 119);
      final players = <ControlledNativePlayer>[];
      final s = session(store, players);
      addTearDown(s.dispose);

      await s.activate(_series('a'));
      expect(s.activeVid.value, 'a-1');
      expect(
        players.single.calls.where((call) => call.startsWith('seek:')),
        isEmpty,
      );
    });

    test('开头几秒重开从头：不 seek', () async {
      final store = MemoryReaderStore()..entry = _entry(position: 3);
      final players = <ControlledNativePlayer>[];
      final s = session(store, players);
      addTearDown(s.dispose);

      await s.activate(_series('a'));
      expect(
        players.single.calls.where((call) => call.startsWith('seek:')),
        isEmpty,
      );
    });

    test('显式 startPosition 优先于历史位置', () async {
      final store = MemoryReaderStore()..entry = _entry();
      final players = <ControlledNativePlayer>[];
      final s = session(store, players);
      addTearDown(s.dispose);

      await s.activate(
        _series('a'),
        startEpisodeIndex: 1,
        startPosition: const Duration(seconds: 10),
      );
      expect(players.single.calls, contains('seek:10000ms'));
      expect(players.single.calls, isNot(contains('seek:45000ms')));
    });
  });

  group('ActressInlinePlayer 进度回报（演员库内嵌保存侧）', () {
    Future<void> until(bool Function() check) async {
      for (var i = 0; i < 100 && !check(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(check(), isTrue);
    }

    testWidgets('播放中报位置、暂停补报、销毁前最后一报', (tester) async {
      final player = ControlledNativePlayer();
      final reports = <Duration>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActressInlinePlayer(
              url: 'https://v.test/a.m3u8',
              playerFactory: () => player,
              onProgressReport: (position, duration) =>
                  reports.add(position),
            ),
          ),
        ),
      );
      await until(() => player.calls.contains('created'));
      player.emitFirstFrame();
      await until(() => player.calls.contains('play'));

      // 播放中位置推进：节流首报立即出（此前从未报过）。
      player.emitPosition(const Duration(seconds: 30));
      await tester.pump();
      expect(reports, contains(const Duration(seconds: 30)));

      // 暂停补报一次。
      final beforePause = reports.length;
      await player.pause();
      await tester.pump();
      expect(reports.length, greaterThan(beforePause));
      expect(reports.last, const Duration(seconds: 30));

      // 销毁前最后一报。
      final beforeDispose = reports.length;
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      expect(reports.length, greaterThan(beforeDispose));
      expect(reports.last, const Duration(seconds: 30));
    });

    testWidgets('没报回调时行为不变：不传 onProgressReport 也能正常播', (
      tester,
    ) async {
      final player = ControlledNativePlayer();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ActressInlinePlayer(
              url: 'https://v.test/a.m3u8',
              playerFactory: () => player,
            ),
          ),
        ),
      );
      await until(() => player.calls.contains('created'));
      player.emitFirstFrame();
      player.emitPosition(const Duration(seconds: 12));
      await tester.pump();
      await player.pause();
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      // 走到这里没抛错即过。
      expect(player.disposed, isTrue);
    });
  });
}
