import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/nonvideo_play.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

/// 阅读区（小说 / 漫画 / 听书）详情页的分流口径：
///
/// 那些站的「集」是章节，站源取流回来是 `novel://` 正文、`pics://` 图集
/// 或音频直链，塞给视频内联播放器只会报「获取播放地址失败」。所以
/// 阅读区详情页必须**不挂**内联播放器，选集与播放钮一律走
/// `onPlaySelection`（→ `openDramaSitePlayback` → 阅读器 / 看图 / 听书）；
/// 影视区照旧挂内联播放器，行为不变。
void main() {
  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('reading-split-test-');
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() async => ShelfStore.instance.clear());

  Future<void> pumpDetail(
    WidgetTester tester, {
    required bool inlineVideoPlayback,
    required void Function(int index) onSelect,
  }) async {
    final chapters = <Chapter>[for (var i = 0; i < 6; i++) chapterAt(i)];
    await tester.pumpWidget(
      hostPage(
        KeyedSubtree(
          key: UniqueKey(),
          child: SeriesDetailPage(
            seriesId: 'novel-1',
            historyStore: MemoryReaderStore(),
            title: '某部小说',
            cover: '',
            episodes: chapters,
            shelfKind: 'book',
            inlineVideoPlayback: inlineVideoPlayback,
            seriesLoader: (_) async => seriesDetailFixture(
              episodeCount: chapters.length,
              episodeLabel: '共${chapters.length}章',
            ),
            siteDetailLoader: (_) async => const FilmSiteDetail(
              synopsis: '第一章：开局即大结局。',
              extra: {'author': '某某'},
              stills: [],
            ),
            // 取流注入抛错：本用例只测分流结构，不联网。
            contentLoader: (_, _) async => throw Exception('test-no-stream'),
            relatedLoader: (_) async => const <DramaSiteItem>[],
            onPlaySelection: (index, _, _) => onSelect(index),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
  }

  testWidgets('阅读区详情页不挂内联播放器，播放钮走 onPlaySelection', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    int? played;
    await pumpDetail(
      tester,
      inlineVideoPlayback: false,
      onSelect: (index) => played = index,
    );

    // 核心断言：不再有那块 16:9 的视频播放器。
    expect(find.byKey(const ValueKey('film-inline-player')), findsNothing);

    // 点目录里的第 2 章：阅读区必须走分流回调（→ 阅读器），不进视频播放器。
    await scrollToWidget(tester, find.byKey(const ValueKey('series-episode-1')));
    await tester.tap(find.byKey(const ValueKey('series-episode-1')));
    await tester.pump();
    expect(played, 1, reason: '阅读区的章节点按必须走分流回调，不进视频播放器');
  });

  testWidgets('影视区默认仍挂内联播放器（本开关默认值不动）', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    await pumpDetail(
      tester,
      inlineVideoPlayback: true,
      onSelect: (_) {},
    );

    expect(find.byKey(const ValueKey('film-inline-player')), findsOneWidget);
  });

  test('播放地址分流判据：三种非视频地址都能认出来', () {
    expect(classifyPlayUrl('novel://{"title":"x","content":"y"}'),
        PlayUrlKind.novel);
    expect(classifyPlayUrl('pics://https://a/1.jpg&&https://a/2.jpg'),
        PlayUrlKind.pics);
    expect(classifyPlayUrl('https://a.test/b.mp3'), PlayUrlKind.audio);
    expect(classifyPlayUrl('https://a.test/b.m3u8'), PlayUrlKind.video);
    expect(classifyPlayUrl('https://a.test/b.mp4'), PlayUrlKind.video);
  });
}
