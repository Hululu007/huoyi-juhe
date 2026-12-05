// 网盘媒体库海报墙（pan_media_ui_20261130）：
// 1) 组墙纯函数：分组与组序、按稳定钥匙去重、范围过滤、
//    hero/最近更新取数与倒序、负记录兜底、虚拟处置摘组；
// 2) 墙视图：hero 评分角标只在有真评分时显、卡片点击与
//    组头「全部」回调；
// 3) 多媒体页：默认媒体库视图、与文件夹视图切换往返。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_client.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_multimedia_body.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/services/source_registry.dart';

PanScrapedMeta meta({
  String title = '',
  String cover = '',
  String poster = '',
  String rating = '',
  String releaseDate = '',
  String code = '',
  int tmdbId = 0,
}) => PanScrapedMeta(
  title: title,
  cover: cover,
  poster: poster,
  rating: rating,
  releaseDate: releaseDate,
  code: code,
  tmdbId: tmdbId,
);

PanScrapeCacheRecord record({
  required int at,
  required String idk,
  PanScrapedMeta? meta,
}) => PanScrapeCacheRecord(atMs: at, identityKey: idk, meta: meta);

/// 假网关（与 cloud_multimedia_entry_test 同款）：按
/// `source|category|query` 回夹具页。
class _FakeGateway implements CloudCatalogGateway {
  _FakeGateway(this.pages);
  final Map<String, CatalogPage> pages;

  @override
  Future<CatalogPage> catalog({
    required String source,
    required int page,
    required String query,
    required String category,
  }) async => pages['$source|$category|$query'] ?? CatalogPage(const []);

  @override
  Future<DramaDetail> detail(Drama drama) => throw UnimplementedError();

  @override
  Future<PlaybackPlan> resolve(Drama drama, Episode episode) =>
      throw UnimplementedError();

  @override
  Future<bool> seedFileEntry({
    required String providerId,
    required CloudDriveFile file,
  }) async => false;
}

void main() {
  group('组墙纯函数 buildPanMediaWall', () {
    test('按分类分组、组序照定稿序，组内时间倒序', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|f-movie': record(
            at: 100,
            idk: 'film:desheng||',
            meta: meta(title: '得胜', cover: 'https://x/c.jpg', tmdbId: 11),
          ),
          'pan115|f-tv': record(
            at: 300,
            idk: 'film:mushenji|2024|1',
            meta: meta(title: '牧神记', cover: 'https://x/t.jpg'),
          ),
          'pan115|f-coded': record(
            at: 200,
            idk: 'code:SSIS-001',
            meta: meta(title: '有码作', cover: 'https://x/a.jpg', code: 'SSIS-001'),
          ),
          'pan115|f-fc2': record(
            at: 400,
            idk: 'code:FC2-PPV-1234567',
            meta: meta(title: 'FC2作', cover: 'https://x/f.jpg', code: 'FC2-PPV-1234567'),
          ),
          'pan115|f-cid': record(
            at: 500,
            idk: 'cid:ssni00321',
            meta: meta(title: '素人作', cover: 'https://x/s.jpg'),
          ),
        },
        providerScope: {'pan115'},
      );
      expect(
        data.groups.map((g) => g.id).toList(),
        ['movie', 'tv', 'coded', 'fc2', 'amateur'],
      );
      expect(data.groups.first.entries.single.title, '得胜');
      expect(data.scrapedCount, 5);
      // 最近更新：全体正记录按落缓存时间倒序。
      expect(
        data.recent.map((e) => e.title).toList(),
        ['素人作', 'FC2作', '牧神记', '有码作', '得胜'],
      );
    });

    test('同稳定钥匙多文件去重，只留最新一条', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|old': record(
            at: 100,
            idk: 'code:SSIS-001',
            meta: meta(title: '旧文件', cover: 'https://x/1.jpg', code: 'SSIS-001'),
          ),
          'pan115|new': record(
            at: 900,
            idk: 'code:SSIS-001',
            meta: meta(title: '新文件', cover: 'https://x/2.jpg', code: 'SSIS-001'),
          ),
        },
        providerScope: {'pan115'},
      );
      expect(data.scrapedCount, 1);
      expect(data.recent.single.itemKey, 'pan115|new');
      expect(data.recent.single.title, '新文件');
    });

    test('范围外网盘不进墙；hero 只收有图者且按时间倒序、限 8', () {
      final records = <String, PanScrapeCacheRecord>{
        'quark|q1': record(
          at: 9999,
          idk: 'code:SSIS-999',
          meta: meta(title: '别盘的', cover: 'https://x/q.jpg', code: 'SSIS-999'),
        ),
      };
      for (var i = 0; i < 10; i++) {
        records['pan115|h$i'] = record(
          at: 100 + i,
          idk: 'code:CODE-$i',
          meta: meta(title: '片$i', cover: 'https://x/$i.jpg', code: 'CODE-$i'),
        );
      }
      records['pan115|noimg'] = record(
        at: 5000,
        idk: 'code:NOIMG-1',
        meta: meta(title: '没图的', code: 'NOIMG-1'),
      );
      final data = buildPanMediaWall(
        records: records,
        providerScope: {'pan115'},
      );
      expect(data.scrapedCount, 11);
      expect(data.hero, hasLength(8));
      expect(data.hero.first.title, '片9');
      expect(data.hero.any((e) => e.title == '没图的'), isFalse);
      expect(data.hero.any((e) => e.title == '别盘的'), isFalse);
      // 最近更新限 12 且倒序：没图的虽无图仍是成果、居首。
      expect(data.recent.first.title, '没图的');
    });

    test('负记录进未识别兜底组，标题回落番号/片名键', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|n1': record(at: 100, idk: 'code:CWPBD-079'),
          'pan115|n2': record(at: 200, idk: 'film:佚名之作||'),
        },
        providerScope: {'pan115'},
      );
      expect(data.groups, isEmpty);
      expect(data.unidentified.map((e) => e.title).toList(), ['佚名之作', 'CWPBD-079']);
      expect(data.unidentified.every((e) => !e.scraped), isTrue);
      expect(data.unidentified.every((e) => e.cover.isEmpty), isTrue);
    });

    test('虚拟处置条目只进广告组，不进分组/未识别/hero', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|ad1': record(
            at: 100,
            idk: 'code:SSIS-001',
            meta: meta(title: '广告片', cover: 'https://x/ad.jpg', code: 'SSIS-001'),
          ),
          'pan115|ad2': record(at: 200, idk: 'code:ADS-002'),
          'pan115|ok': record(
            at: 300,
            idk: 'code:SSIS-002',
            meta: meta(title: '正常片', cover: 'https://x/ok.jpg', code: 'SSIS-002'),
          ),
        },
        providerScope: {'pan115'},
        virtualDisposedKeys: {'pan115|ad1', 'pan115|ad2'},
      );
      expect(data.ads.map((e) => e.itemKey).toList(), ['pan115|ad2', 'pan115|ad1']);
      expect(data.scrapedCount, 1);
      expect(data.unidentified, isEmpty);
      expect(data.hero.single.title, '正常片');
    });

    test('文件夹记录带文件夹标记；正记录判不出分类落「其他」组', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|folder:fld1': record(
            at: 100,
            idk: 'code:SSIS-001',
            meta: meta(title: '番号夹', cover: 'https://x/d.jpg', code: 'SSIS-001'),
          ),
          'pan115|partial': record(
            at: 200,
            idk: '',
            meta: meta(cover: 'https://x/p.jpg'),
          ),
        },
        providerScope: {'pan115'},
      );
      final folderEntry = data.recent.firstWhere((e) => e.itemId == 'folder:fld1');
      expect(folderEntry.isFolder, isTrue);
      final other = data.groups.singleWhere((g) => g.id == panMediaWallOtherGroupId);
      expect(other.entries.single.itemKey, 'pan115|partial');
    });
  });

  group('继续观看组装 buildPanContinueWatching', () {
    Map<String, dynamic> hist({
      required String id,
      double position = 600,
      double duration = 3600,
      int time = 100,
      String title = '历史标题',
      String cover = 'https://x/h.jpg',
      Object? episode = 2,
    }) => {
      'id': id,
      'kind': 'video',
      'title': title,
      'cover': cover,
      'episode': episode,
      'position': position,
      'duration': duration,
      'time': time,
    };

    test('只收没看完的网盘条目，按历史时间倒序', () {
      final entries = buildPanContinueWatching(
        history: [
          hist(id: 'cloud:pan115:f1', time: 100),
          hist(id: 'cloud:pan115:f2', time: 300),
          // 剩 3 秒：判看完，不进。
          hist(id: 'cloud:pan115:f3', position: 3597, time: 400),
          // 才看 2 秒：开头不算，不进。
          hist(id: 'cloud:pan115:f4', position: 2, time: 500),
          // 总长未知：不进。
          hist(id: 'cloud:pan115:f5', duration: 0, time: 600),
          // 非网盘条目：不进。
          hist(id: 'site-a:xyz', time: 700),
          // 范围外网盘：不进。
          hist(id: 'cloud:quark:q1', time: 800),
        ],
        providerScope: {'pan115'},
      );
      expect(entries.map((e) => e.itemId).toList(), [
        'cloud:pan115:f2',
        'cloud:pan115:f1',
      ]);
      expect(entries.first.episodeIndex, 2);
      expect(entries.first.progress, closeTo(600 / 3600, 1e-9));
      expect(entries.first.itemKey, 'pan115|cloud:pan115:f2');
    });

    test('历史标题/封面缺时从刮削成果借', () {
      final entries = buildPanContinueWatching(
        history: [hist(id: 'cloud:pan115:f1', title: '', cover: '')],
        providerScope: {'pan115'},
        scrapedByItemKey: {
          'pan115|cloud:pan115:f1': PanMediaWallEntry(
            itemKey: 'pan115|cloud:pan115:f1',
            providerId: 'pan115',
            itemId: 'cloud:pan115:f1',
            identityKey: 'code:SSIS-001',
            categoryId: 'coded',
            title: '刮到的标题',
            cover: 'https://x/scraped.jpg',
            backdrop: '',
            rating: '',
            year: '',
            atMs: 1,
            scraped: true,
            isFolder: false,
          ),
        },
      );
      expect(entries.single.title, '刮到的标题');
      expect(entries.single.cover, 'https://x/scraped.jpg');
    });
  });

  group('墙视图 PanMediaWallView', () {
    PanMediaWallEntry entry({
      required String itemKey,
      required String title,
      String rating = '',
      String cover = '',
      String backdrop = '',
      String categoryId = 'movie',
    }) => PanMediaWallEntry(
      itemKey: itemKey,
      providerId: 'pan115',
      itemId: itemKey.split('|').last,
      identityKey: '',
      categoryId: categoryId,
      title: title,
      cover: cover,
      backdrop: backdrop,
      rating: rating,
      year: '2024',
      atMs: 100,
      scraped: true,
      isFolder: false,
      meta: meta(title: title, rating: rating),
    );

    Widget scene(PanMediaWallData data, {PanMediaWallTap? onTap}) {
      return MaterialApp(
        home: Scaffold(
          body: PanMediaWallView(
            data: data,
            onTapEntry: onTap ?? (_) {},
            onLongPressEntry: (_) {},
          ),
        ),
      );
    }

    testWidgets('hero 有真评分才显角标，无评分不显', (tester) async {
      final withRating = entry(
        itemKey: 'pan115|h1',
        title: '高分片',
        rating: '8.0',
        backdrop: 'https://x/b.jpg',
      );
      await tester.pumpWidget(
        scene(
          PanMediaWallData(
            hero: [withRating],
            recent: const [],
            groups: const [],
            unidentified: const [],
            ads: const [],
            scrapedCount: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('pan-media-hero-rating')), findsOneWidget);
      expect(find.text('★ 8.0'), findsOneWidget);
      expect(find.text('高分片'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());

      final noRating = entry(
        itemKey: 'pan115|h2',
        title: '无分片',
        backdrop: 'https://x/b2.jpg',
      );
      await tester.pumpWidget(
        scene(
          PanMediaWallData(
            hero: [noRating],
            recent: const [],
            groups: const [],
            unidentified: const [],
            ads: const [],
            scrapedCount: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('pan-media-hero-rating')), findsNothing);
      expect(find.text('无分片'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('hero 缺横图时竖封面模糊垫底＋前景海报，有横图不降级', (tester) async {
      final posterOnly = entry(
        itemKey: 'pan115|hp',
        title: '只有竖封面',
        cover: 'https://x/poster.jpg',
      );
      await tester.pumpWidget(
        scene(
          PanMediaWallData(
            hero: [posterOnly],
            recent: const [],
            groups: const [],
            unidentified: const [],
            ads: const [],
            scrapedCount: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('pan-media-hero-poster')), findsOneWidget);
      expect(find.text('只有竖封面'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());

      final withBackdrop = entry(
        itemKey: 'pan115|hb',
        title: '有横图',
        cover: 'https://x/poster2.jpg',
        backdrop: 'https://x/back.jpg',
      );
      await tester.pumpWidget(
        scene(
          PanMediaWallData(
            hero: [withBackdrop],
            recent: const [],
            groups: const [],
            unidentified: const [],
            ads: const [],
            scrapedCount: 1,
          ),
        ),
      );
      await tester.pump();
      expect(find.byKey(const ValueKey('pan-media-hero-poster')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('继续观看段渲染与点击回调', (tester) async {
      final continued = <PanContinueWatchingEntry>[];
      const cw = PanContinueWatchingEntry(
        itemKey: 'pan115|cloud:pan115:f1',
        providerId: 'pan115',
        itemId: 'cloud:pan115:f1',
        title: '看到一半的剧',
        cover: '',
        episodeIndex: 2,
        positionSec: 600,
        durationSec: 3600,
        timeMs: 100,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PanMediaWallView(
              data: const PanMediaWallData(
                hero: [],
                continueWatching: [cw],
                recent: [],
                groups: [],
                unidentified: [],
                ads: [],
                scrapedCount: 0,
              ),
              onTapEntry: (_) {},
              onLongPressEntry: (_) {},
              onTapContinue: continued.add,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('继续观看'), findsOneWidget);
      expect(find.text('看到一半的剧'), findsOneWidget);
      expect(find.text('第 3 集 · 看到 10:00 / 1:00:00'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('pan-media-continue-wrap-pan115|cloud:pan115:f1')),
      );
      expect(continued.single.itemId, 'cloud:pan115:f1');
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('分组卡片渲染与点击回调、未识别兜底卡显番号', (tester) async {
      final tapped = <PanMediaWallEntry>[];
      final coded = entry(
        itemKey: 'pan115|c1',
        title: '有码作品',
        cover: 'https://x/c.jpg',
        categoryId: 'coded',
      );
      const negative = PanMediaWallEntry(
        itemKey: 'pan115|n1',
        providerId: 'pan115',
        itemId: 'n1',
        identityKey: 'code:CWPBD-079',
        categoryId: 'unidentified',
        title: 'CWPBD-079',
        cover: '',
        backdrop: '',
        rating: '',
        year: '',
        atMs: 50,
        scraped: false,
        isFolder: false,
      );
      await tester.pumpWidget(
        scene(
          PanMediaWallData(
            hero: const [],
            recent: const [],
            groups: [
              PanMediaWallGroup(id: 'coded', label: '有码', entries: [coded]),
            ],
            unidentified: const [negative],
            ads: const [],
            scrapedCount: 1,
          ),
          onTap: tapped.add,
        ),
      );
      await tester.pump();
      expect(find.text('有码'), findsOneWidget);
      expect(find.text('有码作品'), findsOneWidget);
      expect(find.text('未识别'), findsOneWidget);
      expect(find.text('CWPBD-079'), findsOneWidget);
      await tester.tap(find.text('有码作品'));
      expect(tapped.single.itemKey, 'pan115|c1');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('多媒体页视图切换', () {
    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 60));
      }
    }

    testWidgets('默认媒体库视图，切文件夹往返', (tester) async {
      final gateway = _FakeGateway({
        'cloud:pan115||': CatalogPage([
          Drama(
            id: 'cloud:pan115:folder:fld1',
            source: 'cloud:pan115',
            title: '电影收藏',
            kind: 'folder',
            folderId: 'fld1',
          ),
          Drama(id: 'cloud:pan115:f1', source: 'cloud:pan115', title: '某部电影.mkv'),
        ]),
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CloudMultimediaBody(
              driveEntries: () => [
                SourceEntry(
                  id: 'cloud:pan115',
                  name: '115网盘',
                  kind: SourceKind.cloudDrive,
                  extra: const {'contentType': 'video'},
                ),
              ],
              clientFactory: (id) =>
                  CloudDriveContentClient(providerId: id, gateway: gateway),
              coverFetcher: (_) async => '',
              metadataFetcher:
                  ({required String title, String? year, String? typeHint}) async =>
                      null,
            ),
          ),
        ),
      );
      await settle(tester);
      // 默认就是媒体库：缓存还空 → 空态，文件夹内容不出现。
      expect(find.byKey(const ValueKey('pan-media-wall-empty')), findsOneWidget);
      expect(find.text('某部电影.mkv'), findsNothing);
      // 切到文件夹：原有网格原样出现。
      await tester.tap(find.byKey(const ValueKey('pan-multimedia-view-folder')));
      await settle(tester);
      expect(find.text('电影收藏'), findsOneWidget);
      expect(find.text('某部电影.mkv'), findsOneWidget);
      // 切回媒体库：墙回来（此时缓存已有富集落下的负记录，
      // 墙或空态二者必居其一），文件夹网格卡消失。
      await tester.tap(find.byKey(const ValueKey('pan-multimedia-view-wall')));
      await settle(tester);
      expect(
        find.byKey(const ValueKey('pan-media-wall-empty')).evaluate().isNotEmpty ||
            find.byKey(const ValueKey('pan-media-wall')).evaluate().isNotEmpty,
        isTrue,
      );
      expect(
        find.byKey(const ValueKey('pan-media-pan115|cloud:pan115:f1')),
        findsNothing,
      );
    });
  });
}
