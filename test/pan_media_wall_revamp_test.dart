// 网盘媒体墙改版（2026-12-01 用户令，火蚁同款改法）：
// 1) 网盘页顶部精简：只剩标题＋设置，切换片/搜索栏/刷新/
//    视图切换片全删；目录浏览经墙空态按钮进、面包屑根级
//    返回媒体库，不断路；
// 2) 分类补国家/年段：推导表（分类→站点→标题文字）、近
//    5 年逐年＋往前按年代、推不出不归、计数真数；
// 3) 横版卡：图源优先级（无水印原图→横封面→竖海报）、
//    评分角标只显真评分、标题＋年份在卡下。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_client.dart';
import 'package:fqapp/cloud_drive/cloud_drive_models.dart';
import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/cloud_multimedia_body.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_archive.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/services/source_registry.dart';

PanMediaWallEntry entry({
  String itemKey = 'pan115|f1',
  String categoryId = 'movie',
  String title = '片名',
  String cover = '',
  String backdrop = '',
  String rating = '',
  String year = '',
  int atMs = 0,
  bool isFolder = false,
  PanScrapedMeta? meta,
}) => PanMediaWallEntry(
  itemKey: itemKey,
  providerId: 'pan115',
  itemId: 'cloud:pan115:f1',
  identityKey: 'film:x||',
  categoryId: categoryId,
  title: title,
  cover: cover,
  backdrop: backdrop,
  rating: rating,
  year: year,
  atMs: atMs,
  scraped: true,
  isFolder: isFolder,
  meta: meta,
);

void main() {
  group('国家推导 panWallCountryOf', () {
    test('分类映射：成人分型与国产/欧美类各归其国', () {
      expect(panWallCountryOf(entry(categoryId: 'coded')), '日本');
      expect(panWallCountryOf(entry(categoryId: 'uncensored')), '日本');
      expect(panWallCountryOf(entry(categoryId: 'fc2')), '日本');
      expect(panWallCountryOf(entry(categoryId: 'amateur')), '日本');
      expect(panWallCountryOf(entry(categoryId: 'domestic_adult')), '国产');
      expect(panWallCountryOf(entry(categoryId: 'western')), '欧美');
    });

    test('站点映射：影视型按来源站推（theporndb 欧美、javdb 日本）', () {
      expect(
        panWallCountryOf(
          entry(
            categoryId: 'movie',
            meta: const PanScrapedMeta(sourceSite: 'theporndb'),
          ),
        ),
        '欧美',
      );
      expect(
        panWallCountryOf(
          entry(
            categoryId: 'tv',
            meta: const PanScrapedMeta(fieldSources: {'cover': 'javdb'}),
          ),
        ),
        '日本',
      );
    });

    test('标题文字兜底：谚文韩国、假名日本、其他语种其他', () {
      expect(
        panWallCountryOf(entry(categoryId: 'tv', title: '한국 드라마')),
        '韩国',
      );
      expect(
        panWallCountryOf(entry(categoryId: 'anime', title: 'アニメのタイトル')),
        '日本',
      );
      expect(
        panWallCountryOf(entry(categoryId: 'movie', title: 'Русский фильм')),
        '其他',
      );
    });

    test('推不出不瞎归：跨国库来源＋纯拉丁/纯汉字标题回空', () {
      expect(
        panWallCountryOf(
          entry(
            categoryId: 'movie',
            title: 'Some Movie',
            meta: const PanScrapedMeta(sourceSite: 'tmdb'),
          ),
        ),
        '',
      );
      expect(
        panWallCountryOf(entry(categoryId: 'movie', title: '月亮的距离')),
        '',
      );
    });
  });

  group('国家分组 buildPanWallCountryGroups', () {
    test('只出有条目的组、组序照桶序、计数真数', () {
      final groups = buildPanWallCountryGroups([
        entry(itemKey: 'k1', categoryId: 'western', title: 'W1'),
        entry(itemKey: 'k2', categoryId: 'coded', title: 'J1'),
        entry(itemKey: 'k3', categoryId: 'coded', title: 'J2'),
        entry(itemKey: 'k4', categoryId: 'movie', title: '无归属'),
      ]);
      expect(groups.map((g) => g.label).toList(), ['日本', '欧美']);
      expect(groups.first.entries, hasLength(2));
      expect(groups.last.entries, hasLength(1));
    });

    test('全推不出时一个组都不出', () {
      expect(
        buildPanWallCountryGroups([entry(categoryId: 'movie', title: 'X')]),
        isEmpty,
      );
    });
  });

  group('年代分组 buildPanWallYearGroups', () {
    test('近 5 年逐年、再往前按年代合并、无年份不进组', () {
      final groups = buildPanWallYearGroups([
        entry(itemKey: 'k1', year: '2026'),
        entry(itemKey: 'k2', year: '2025'),
        entry(itemKey: 'k3', year: '2022'),
        entry(itemKey: 'k4', year: '2021'),
        entry(itemKey: 'k5', year: '2020'),
        entry(itemKey: 'k6', year: '2015'),
        entry(itemKey: 'k7', year: '1998'),
        entry(itemKey: 'k8', year: ''),
      ], currentYear: 2026);
      expect(
        groups.map((g) => g.label).toList(),
        ['2026', '2025', '2022', '2020年代', '2010年代', '1990年代'],
      );
      // 2021 与 2020 合进 2020年代：计数是真数 2。
      expect(groups[3].entries, hasLength(2));
      final total = groups.fold<int>(0, (sum, g) => sum + g.entries.length);
      expect(total, 7);
    });
  });

  group('组墙集成：国家/年段随正记录产出', () {
    test('buildPanMediaWall 带出 countries/years', () {
      PanScrapeCacheRecord rec(int at, String idk, PanScrapedMeta meta) =>
          PanScrapeCacheRecord(atMs: at, identityKey: idk, meta: meta);
      final data = buildPanMediaWall(
        records: {
          'pan115|f1': rec(
            300,
            'code:SSIS-001',
            const PanScrapedMeta(
              title: '有码作',
              cover: 'https://x/a.jpg',
              code: 'SSIS-001',
              releaseDate: '2024-05-01',
            ),
          ),
          'pan115|f2': rec(
            200,
            'code:FC2-PPV-1234567',
            const PanScrapedMeta(
              title: 'FC2作',
              cover: 'https://x/f.jpg',
              code: 'FC2-PPV-1234567',
              releaseDate: '2019-03-01',
            ),
          ),
          'pan115|f3': rec(
            100,
            'film:yueniang|2023|',
            const PanScrapedMeta(
              title: '月亮的距离',
              cover: 'https://x/m.jpg',
              releaseDate: '2023-01-01',
              tmdbId: 9,
            ),
          ),
        },
        providerScope: {'pan115'},
        currentYear: 2026,
      );
      // 日本组收有码＋FC2 两条；影视型推不出国家不进组。
      expect(data.countries.map((g) => g.label).toList(), ['日本']);
      expect(data.countries.single.entries, hasLength(2));
      // 年段：2024/2023 逐年、2019 进 2010年代。
      expect(
        data.years.map((g) => g.label).toList(),
        ['2024', '2023', '2010年代'],
      );
    });
  });

  group('横版卡图源 panWallWideImage', () {
    test('无水印原图优先于横封面，横封面优先于竖海报', () {
      expect(
        panWallWideImage(
          entry(
            backdrop: 'https://x/cover.jpg',
            cover: 'https://x/poster.jpg',
            meta: const PanScrapedMeta(
              coverNoWatermark: 'https://x/nw.jpg',
              cover: 'https://x/cover.jpg',
              poster: 'https://x/poster.jpg',
            ),
          ),
        ),
        'https://x/nw.jpg',
      );
      expect(
        panWallWideImage(
          entry(backdrop: 'https://x/cover.jpg', cover: 'https://x/poster.jpg'),
        ),
        'https://x/cover.jpg',
      );
      expect(
        panWallWideImage(entry(cover: 'https://x/poster.jpg')),
        'https://x/poster.jpg',
      );
    });
  });

  group('横版卡 PanMediaWideCard', () {
    Widget scene(PanMediaWallEntry e) => MaterialApp(
      home: Scaffold(body: PanMediaWideCard(entry: e, onTap: () {})),
    );

    testWidgets('有真评分才显左上角标，标题＋年份在卡下', (tester) async {
      await tester.pumpWidget(
        scene(entry(title: '有分作品', rating: '8.7', year: '2024')),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('pan-media-wide-rating-pan115|f1')),
        findsOneWidget,
      );
      expect(find.text('★ 8.7'), findsOneWidget);
      expect(find.text('有分作品'), findsOneWidget);
      expect(find.text('2024'), findsOneWidget);
    });

    testWidgets('没评分不显角标（不编造）', (tester) async {
      await tester.pumpWidget(scene(entry(title: '无分作品', year: '2023')));
      await tester.pump();
      expect(find.textContaining('★'), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-media-wide-rating-pan115|f1')),
        findsNothing,
      );
    });
  });

  group('墙视图：国家/年段段头与横版卡', () {
    testWidgets('PanMediaWallView 出国家段与年代段', (tester) async {
      tester.view.physicalSize = const Size(800, 2600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final jp = entry(itemKey: 'k1', categoryId: 'coded', title: '日本作品');
      final data = PanMediaWallData(
        hero: const [],
        recent: [jp],
        groups: [
          PanMediaWallGroup(id: 'coded', label: '有码', entries: [jp]),
        ],
        countries: [
          PanMediaWallGroup(id: 'country:日本', label: '日本', entries: [jp]),
        ],
        years: [
          PanMediaWallGroup(id: 'year:2024', label: '2024', entries: [jp]),
        ],
        unidentified: const [],
        ads: const [],
        scrapedCount: 1,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PanMediaWallView(
              data: data,
              onTapEntry: (_) {},
              onLongPressEntry: (_) {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('日本'), findsOneWidget);
      expect(find.text('2024'), findsWidgets);
      expect(find.byType(PanMediaWideCard), findsWidgets);
    });
  });

  group('对齐重做批：dom 钥匙与 self_shot 分型', () {
    test('panIdentityFromStableKey 认 dom 前缀：分型钉死国产、钥匙可往返', () {
      const meta = PanScrapedMeta(title: '国产厂牌作品', cover: 'https://x/d.jpg');
      final identity = panIdentityFromStableKey(
        'dom:国产厂牌作品',
        meta: meta,
      );
      expect(identity.kind, PanScrapeKind.domestic);
      expect(identity.selfShot, isFalse);
      expect(identity.stableKey, 'dom:国产厂牌作品');
      expect(panClassify(identity, meta), 'domestic_adult');
    });

    test('dom 钥匙自拍证据按标题重判：归自拍类、不落未识别', () {
      const meta = PanScrapedMeta(title: '糖心自拍日常', cover: 'https://x/s.jpg');
      final identity = panIdentityFromStableKey(
        'dom:糖心自拍日常',
        meta: meta,
      );
      expect(identity.kind, PanScrapeKind.domestic);
      expect(identity.selfShot, isTrue);
      expect(panClassify(identity, meta), 'self_shot');
    });

    test('组墙消费 dom 记录：自拍/国产进正式分组与国产段', () {
      PanScrapeCacheRecord rec(int at, String idk, PanScrapedMeta meta) =>
          PanScrapeCacheRecord(atMs: at, identityKey: idk, meta: meta);
      final data = buildPanMediaWall(
        records: {
          'pan115|d1': rec(
            200,
            'dom:糖心自拍日常',
            const PanScrapedMeta(
              title: '糖心自拍日常',
              cover: 'https://x/s.jpg',
              releaseDate: '2024-02-01',
            ),
          ),
          'pan115|d2': rec(
            100,
            'dom:国产厂牌作品',
            const PanScrapedMeta(
              title: '国产厂牌作品',
              cover: 'https://x/d.jpg',
              releaseDate: '2023-02-01',
            ),
          ),
        },
        providerScope: {'pan115'},
        currentYear: 2026,
      );
      final groupIds = data.groups.map((g) => g.id).toList();
      expect(groupIds, containsAll(['self_shot', 'domestic_adult']));
      expect(groupIds, isNot(contains(panMediaWallOtherGroupId)));
      expect(data.unidentified, isEmpty);
      // 国家段：两条都归国产（self_shot 属国产成人证据链）。
      expect(data.countries.map((g) => g.label).toList(), ['国产']);
      expect(data.countries.single.entries, hasLength(2));
      // 国家推导表直查：self_shot → 国产。
      expect(
        panWallCountryOf(entry(categoryId: 'self_shot')),
        '国产',
      );
    });

    testWidgets('页面候选筛：容器夹不出候选、正经夹照常刮', (tester) async {
      final gateway = _FakeGateway({
        'cloud:pan115||': CatalogPage([
          _folder('cloud:pan115', 'fldc', '电影'),
          _folder('cloud:pan115', 'fldn', '庆余年'),
        ]),
      });
      final askedTitles = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CloudMultimediaBody(
              driveEntries: () => [_drive('pan115', '115网盘')],
              clientFactory: (id) =>
                  CloudDriveContentClient(providerId: id, gateway: gateway),
              coverFetcher: (_) async => '',
              metadataFetcher:
                  ({required String title, String? year, String? typeHint}) async {
                    askedTitles.add(title);
                    return null;
                  },
            ),
          ),
        ),
      );
      await _settle(tester);
      // 「电影」是容器/分类夹名：页面按名刮削不给它生成候
      // 选（不问 TMDB）；「庆余年」是正经夹名，照常走刮削。
      expect(askedTitles, contains('庆余年'));
      expect(askedTitles, isNot(contains('电影')));
    });
  });

  group('网盘页顶部精简', () {
    testWidgets('无标题、只剩右上设置；切换片/搜索/刷新/视图片全删；目录入口不断路', (
      tester,
    ) async {
      final gateway = _FakeGateway({
        'cloud:pan115||': CatalogPage([
          _folder('cloud:pan115', 'fld1', '电影收藏'),
          _video('cloud:pan115', 'f1', '某部电影.mkv'),
        ]),
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CloudMultimediaBody(
              driveEntries: () => [_drive('pan115', '115网盘')],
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
      await _settle(tester);
      // 顶部无「网盘」标题文字（2026-12-01 晚追加摘除），
      // 只剩右上角设置两入口。
      expect(find.byKey(const ValueKey('pan-multimedia-title')), findsNothing);
      expect(find.text('网盘'), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-multimedia-scrape-settings')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('pan-multimedia-manage')),
        findsOneWidget,
      );
      // 删掉的控件一个都不在。
      expect(find.byKey(const ValueKey('pan-multimedia-search')), findsNothing);
      expect(find.byKey(const ValueKey('pan-multimedia-refresh')), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-multimedia-view-folder')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('pan-multimedia-view-wall')), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-multimedia-drive-chip-all')),
        findsNothing,
      );
      expect(find.widgetWithText(ChoiceChip, '全部网盘'), findsNothing);
      expect(find.widgetWithText(ChoiceChip, '115网盘'), findsNothing);
      expect(find.byType(TextField), findsNothing);

      // 目录浏览不断路：墙空态按钮进文件夹视图，根级面包
      // 屑在、文案「全部文件」，内容照常出。
      expect(find.byKey(const ValueKey('pan-media-wall-empty')), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('pan-media-wall-open-folder')),
      );
      await _settle(tester);
      expect(find.text('电影收藏'), findsOneWidget);
      expect(find.text('某部电影.mkv'), findsOneWidget);
      expect(find.byKey(const ValueKey('pan-multimedia-back')), findsOneWidget);
      expect(find.text('全部文件'), findsOneWidget);

      // 根级返回回媒体库：面包屑消失、墙（空态或墙体）回来。
      await tester.tap(find.byKey(const ValueKey('pan-multimedia-back')));
      await _settle(tester);
      expect(find.byKey(const ValueKey('pan-multimedia-back')), findsNothing);
      expect(
        find.byKey(const ValueKey('pan-media-wall-empty')).evaluate().isNotEmpty ||
            find.byKey(const ValueKey('pan-media-wall')).evaluate().isNotEmpty,
        isTrue,
      );
    });
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

/// 假网关（与 cloud_multimedia_entry_test 同款）。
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

Drama _folder(String source, String folderId, String title) => Drama(
  id: '$source:folder:$folderId',
  source: source,
  title: title,
  kind: 'folder',
  folderId: folderId,
);

Drama _video(String source, String fileId, String title) =>
    Drama(id: '$source:$fileId', source: source, title: title);

SourceEntry _drive(String providerId, String name) => SourceEntry(
  id: 'cloud:$providerId',
  name: name,
  kind: SourceKind.cloudDrive,
  extra: const {'contentType': 'video'},
);
