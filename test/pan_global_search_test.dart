// 全局搜索网盘段（2026-12-01 媒体墙改版件②）：
// - 纯函数：只搜已刮记录（负记录不进）、标题包含＋番号
//   归一（avCodesMatch 通用规则）两路命中、文件夹不进结
//   果、按落缓存时间倒序；
// - 搜索页：综合页签出网盘段、点卡落点、空结果整段不出。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/pan_global_search.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/search_page.dart';

PanScrapeCacheRecord rec({
  required int at,
  required String idk,
  PanScrapedMeta? meta,
  String fileName = '',
}) => PanScrapeCacheRecord(
  atMs: at,
  identityKey: idk,
  meta: meta,
  fileName: fileName,
);

Map<String, PanScrapeCacheRecord> fixture() => {
  'pan115|f-code': rec(
    at: 300,
    idk: 'code:SSIS-001',
    meta: const PanScrapedMeta(
      title: '某番号作品',
      cover: 'https://x/a.jpg',
      code: 'SSIS-001',
      releaseDate: '2024-05-01',
    ),
    fileName: 'SSIS-001.mp4',
  ),
  'pan115|f-moon': rec(
    at: 200,
    idk: 'film:Moon River|2020|',
    meta: const PanScrapedMeta(
      title: 'Moon River',
      cover: 'https://x/m.jpg',
      releaseDate: '2020-06-01',
      tmdbId: 7,
    ),
    fileName: 'Moon.River.2020.mp4',
  ),
  'pan115|f-moon2': rec(
    at: 400,
    idk: 'film:Moonlight|2021|',
    meta: const PanScrapedMeta(
      title: 'Moonlight City',
      cover: 'https://x/m2.jpg',
      releaseDate: '2021-01-01',
      tmdbId: 8,
    ),
    fileName: 'Moonlight.City.2021.mp4',
  ),
  // 负记录：刮过没刮到，不算「已刮记录」，不许进结果。
  'pan115|f-neg': rec(at: 500, idk: 'code:ABP-999'),
  // 文件夹记录：标题能命中也不进（点结果要进详情/播放）。
  'pan115|folder:fld1': rec(
    at: 600,
    idk: 'film:Moon Folder|2022|',
    meta: const PanScrapedMeta(
      title: 'Moon Folder',
      cover: 'https://x/f.jpg',
      tmdbId: 9,
    ),
  ),
};

void main() {
  group('纯函数 searchPanScrapeRecords', () {
    test('标题包含命中（不分大小写）、按落缓存时间倒序', () {
      final hits = searchPanScrapeRecords(fixture(), 'moon');
      expect(hits.map((e) => e.title).toList(), [
        'Moonlight City',
        'Moon River',
      ]);
    });

    test('番号归一命中：无分隔/小写写法与记录番号算同一部', () {
      final hits = searchPanScrapeRecords(fixture(), 'ssis001');
      expect(hits.map((e) => e.itemKey).toList(), ['pan115|f-code']);
      final hits2 = searchPanScrapeRecords(fixture(), 'SSIS-001');
      expect(hits2.map((e) => e.itemKey).toList(), ['pan115|f-code']);
    });

    test('负记录不进结果：只有负记录的番号搜不到', () {
      expect(searchPanScrapeRecords(fixture(), 'ABP-999'), isEmpty);
      expect(searchPanScrapeRecords(fixture(), 'abp999'), isEmpty);
    });

    test('没命中回空（空段不渲染的数据前提）', () {
      expect(searchPanScrapeRecords(fixture(), '不存在的片名'), isEmpty);
      expect(searchPanScrapeRecords(fixture(), '  '), isEmpty);
      expect(searchPanScrapeRecords(const {}, 'moon'), isEmpty);
    });
  });

  group('搜索页网盘段', () {
    setUp(
      () => SharedPreferences.setMockInitialValues({'search_list_view': false}),
    );

    Future<List<SearchTab>> fanqieLoader(
      String query, {
      required int tabType,
      required int offset,
    }) async => [
      SearchTab(
        title: tabType == 11 ? '短剧' : '综合',
        items: [
          MediaItem(
            id: 'fx-1',
            title: '番茄结果一',
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: tabType == 11 ? 'video' : 'book',
          ),
        ],
        hasMore: false,
      ),
    ];

    PanMediaWallEntry panEntry(String itemKey, String title) =>
        PanMediaWallEntry(
          itemKey: itemKey,
          providerId: 'pan115',
          itemId: 'cloud:pan115:f1',
          identityKey: 'film:x||',
          categoryId: 'movie',
          title: title,
          cover: '',
          backdrop: '',
          rating: '8.7',
          year: '2023',
          atMs: 100,
          scraped: true,
          isFolder: false,
          fileName: 'x.mp4',
        );

    Widget page({
      required PanGlobalSearchLoader panLoader,
      PanGlobalSearchOpener? opener,
    }) {
      return MaterialApp(
        home: SearchPage(
          initialQuery: '月亮',
          searchLoader: fanqieLoader,
          panSearchLoader: panLoader,
          panEntryOpener: opener,
        ),
      );
    }

    testWidgets('综合页签出网盘段、卡在、点卡落点对', (tester) async {
      tester.view.physicalSize = const Size(800, 1500);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final tapped = <PanMediaWallEntry>[];
      await tester.pumpWidget(
        page(
          panLoader: (_) async => [
            panEntry('pan115|f1', '网盘里的月亮'),
            panEntry('pan115|f2', '月亮之上'),
          ],
          opener: (_, e) => tapped.add(e),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('网盘'), findsOneWidget);
      expect(find.text('2 部'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('pan-search-card-pan115|f1')),
        findsOneWidget,
      );
      expect(find.text('网盘里的月亮'), findsOneWidget);
      // 番茄结果照常在。
      expect(find.text('番茄结果一'), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('pan-search-card-pan115|f1')));
      await tester.pumpAndSettle();
      expect(tapped.map((e) => e.itemKey).toList(), ['pan115|f1']);
    });

    testWidgets('空结果：整段不出（不占位、不抢空态）', (tester) async {
      await tester.pumpWidget(page(panLoader: (_) async => const []));
      await tester.pumpAndSettle();
      expect(find.byType(PanMediaWideCard), findsNothing);
      expect(find.text('网盘'), findsNothing);
      expect(find.text('番茄结果一'), findsOneWidget);
    });
  });
}
