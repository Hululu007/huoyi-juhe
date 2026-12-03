import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

/// 阅读站详情风味边界（2026-12-03 三区第三方源适配）：站源宿主对
/// 小说/漫画/听书站（核心站与第三方源同口径）不传 siteDetailLoader，
/// 详情页必须走非影视风味——没有顶部内联视频播放器，选集经
/// onPlaySelection 回宿主分流进原生阅读/播放面；传 siteDetailLoader
/// 的影视站仍是影视风味（对照组，既有 series_detail_film_test 覆盖
/// 细节，这里只钉边界两侧各一个标志）。
void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp(
      'series-detail-reading-test-',
    );
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await ShelfStore.instance.clear();
  });

  testWidgets('阅读站风味：无内联播放器，底栏播放钮回宿主分流', (tester) async {
    final selections = <int>[];
    await tester.pumpWidget(
      hostPage(
        SeriesDetailPage(
          seriesId: 'reading-1',
          historyStore: MemoryReaderStore(),
          title: '第三方小说',
          cover: '',
          episodes: [chapterAt(0), chapterAt(1)],
          seriesLoader: (_) async =>
              seriesDetailFixture(episodeCount: 2, episodeLabel: '共2章'),
          siteDetailLoader: null,
          commentLoader: (_) async => const PlayletCommentPage(),
          onPlaySelection: (index, episodes, detail) {
            selections.add(index);
          },
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // 非影视风味三标志：无内联播放器、有顶栏、有底栏播放钮。
    expect(find.byKey(const ValueKey('film-inline-player')), findsNothing);
    expect(
      find.byKey(const ValueKey('series-detail-topbar')),
      findsOneWidget,
    );
    final playButton = find.byKey(
      const ValueKey('series-detail-bottom-play-button'),
    );
    expect(playButton, findsOneWidget);

    // 点底栏播放钮：必须回宿主 onPlaySelection（宿主再按站类型
    // 分流进 ReaderPage/PicsViewerPage/ListenModePage），页面
    // 自己不建任何播放器。
    await tester.tap(playButton);
    await tester.pump();
    expect(selections, [0]);
    expect(find.byKey(const ValueKey('film-inline-player')), findsNothing);
  });

  testWidgets('影视站风味对照：传 siteDetailLoader 时有内联播放器', (
    tester,
  ) async {
    await tester.pumpWidget(
      hostPage(
        SeriesDetailPage(
          seriesId: 'film-1',
          historyStore: MemoryReaderStore(),
          title: '影视剧',
          cover: '',
          episodes: [chapterAt(0), chapterAt(1)],
          seriesLoader: (_) async =>
              seriesDetailFixture(episodeCount: 2, episodeLabel: '共2集'),
          siteDetailLoader: (_) async => const FilmSiteDetail(
            synopsis: '简介',
            extra: {},
            stills: [],
          ),
          commentLoader: (_) async => const PlayletCommentPage(),
          contentLoader: (itemId, tab) async => {
            'video_url': 'https://example.invalid/$itemId.mp4',
          },
          playerFactory: () => ControlledNativePlayer(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byKey(const ValueKey('film-inline-player')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('series-detail-bottom-play-button')),
      findsNothing,
    );
  });
}
