import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/home/home_film_zone.dart';

import 'embedded_test_entries.dart';

/// 推荐页全局「影视」区：无门禁，站表全量直通；
/// 视频站与阅读站按登记表顺序拼在一起（纯函数 [visibleFilmZoneSites]
/// 不分池，widget 层只取其中视频站平铺推荐，阅读站走各自的分站区）。
///
/// 影视区不含短剧：短剧站已在统一表里摘掉。视频行 377 行、
/// 阅读 38 站（站点库批 2026-11-27 口径，行数与
/// video_page_tier_test 的统一表一致，逐项来历见该文件头注）。
/// 2026-12-05 修仙体系摘除：原按修为分四档的可见性断言全废，
/// 本文件只验全池直通。
void main() {
  /// 内嵌站测试条目（种子 + jar），与生产登记一致。
  final entries = embeddedTestEntries();

  test('无门禁：影视区站池全量直通（视频 377 行 + 阅读全集）', () {
    final sites = visibleFilmZoneSites(entries);
    final video = [
      for (final s in sites)
        if (s.kind == 'video') s,
    ];
    expect(video.length, 377);
    final ids = sites.map((s) => s.id).toSet();
    // 原钉在最高档末尾的站现在无条件在池。
    expect(ids.contains('seed_missav'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaJavrate'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaMjv011'), isTrue);
    // 阅读站全集（含全部成人阅读站）。
    final reading = [
      for (final s in sites)
        if (s.kind != 'video') s,
    ];
    expect(reading.map((s) => s.id).toSet(), coreReadingSiteIds.toSet());
    expect(ids.contains('1000novel'), isTrue);
    expect(ids.contains('hsvoice31'), isTrue);
    expect(ids.contains('asmrmoon'), isTrue);
    // 池子总量 = 统一表视频行 377 + 阅读核心站全集。
    expect(sites.length, 377 + coreReadingSiteIds.length);
  });

  test('全池四类齐全，无重复 id', () {
    final sites = visibleFilmZoneSites(entries);
    // 视频 377 行；阅读 38 站。（站点库批口径，见文件头注）
    expect(sites.where((s) => s.kind == 'video').length, 377);
    expect(sites.length, 377 + coreReadingSiteIds.length);
    final kinds = <String, int>{};
    for (final s in sites) {
      kinds[s.kind] = (kinds[s.kind] ?? 0) + 1;
    }
    final readingKinds = <String, int>{};
    for (final kind in coreReadingKinds.values) {
      readingKinds[kind] = (readingKinds[kind] ?? 0) + 1;
    }
    expect(kinds['video'], 377);
    expect(kinds['novel'], readingKinds['novel']);
    expect(kinds['comic'], readingKinds['comic']);
    expect(kinds['audio'], readingKinds['audio']);
    final ids = sites.map((s) => s.id).toList();
    expect(ids.toSet().length, ids.length);
    expect(ids.contains('seed_missav'), isTrue);
    expect(ids.contains('jar:zakatv:ZakaJavrate'), isTrue);
    expect(ids.contains('hsvoice31'), isTrue);
    expect(ids.contains('hysxs'), isTrue);
    // 阅读站名：有中文名的用中文名，没中文名的用 id；与视频站同 id
    // 的红果听书按阅读侧显示名，不跟视频红果撞。
    final byId = {for (final s in sites) s.id: s};
    expect(byId['dongmanla']!.name, '动漫啦');
    expect(byId['kuaikan']!.name, '快看漫画');
    expect(byId['tencent']!.name, '腾讯动漫');
    expect(byId['shuyinfm']!.name, '书音FM');
    expect(byId['hongguo']!.name, '红果听书');
    expect(byId['hongguo']!.kind, 'audio');
    expect(byId['aabook']!.name, 'aabook');
    expect(byId['aabook']!.kind, 'novel');
  });

  group('影视区 widget', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    /// 表面 360 宽时网格区宽 328（360 - 两侧各 16 边距），与传入
    /// HomeFilmZone 的 gridWidth 一致；不一致时卡片按窄算、按宽排，
    /// 会报 RenderFlex 溢出。
    Future<void> setPhoneSurface(WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    }

    testWidgets('打开即自动取首窗推荐平铺，阅读站不进池', (tester) async {
      await setPhoneSurface(tester);
      final sites = <({String id, String name, String kind})>[
        (id: 'video1', name: '测试视频站', kind: 'video'),
        (id: 'novel1', name: '测试小说站', kind: 'novel'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  sites: sites,
                  clientForSite: (id) => _FakeFilmClient(
                    title: id == 'video1' ? '视频站作品' : '小说站作品',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 区头内限定：卡片 kind 标签也是「影视」，不限定会命中两处。
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('film-zone-header')),
          matching: find.text('影视'),
        ),
        findsOneWidget,
      );
      // 打开就自动取数挂网格，不用点站；池子只留视频站，小说站不进。
      expect(find.text('视频站作品'), findsOneWidget);
      expect(find.text('小说站作品'), findsNothing);
      // 池子只有 1 站，不到 3 站窗口，没有「换一批」。
      expect(find.byKey(const ValueKey('film-zone-next-batch')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('池子超过 3 站时「换一批」换下 3 个站', (tester) async {
      await setPhoneSurface(tester);
      final sites = <({String id, String name, String kind})>[
        for (var i = 1; i <= 4; i++)
          (id: 'video$i', name: '测试视频站$i', kind: 'video'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  sites: sites,
                  clientForSite: (id) => _FakeFilmClient(
                    title: '作品${id.substring('video'.length)}',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('作品1'), findsOneWidget);
      expect(find.text('作品2'), findsOneWidget);
      expect(find.text('作品3'), findsOneWidget);
      expect(find.text('作品4'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('film-zone-next-batch')));
      await tester.pumpAndSettle();
      // 窗口滑到第 4 站起（含回绕）：作品4 出现，作品3 换出。
      expect(find.text('作品4'), findsOneWidget);
      expect(find.text('作品3'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('登记表里的站打开即进池（含原最高档的鉴黄师）', (tester) async {
      await setPhoneSurface(tester);
      // 往登记表里只放鉴黄师的 jar 行：无门禁后打开即进池
      // （原先它钉在最高档、要攒满修为才出现）。
      SharedPreferences.setMockInitialValues({
        // 站点库批：一次性迁移已办标记，防夹具的 builtin jar 行被
        // 迁移清理摘掉（生产里旧内置行本就该摘、改走名单+导入）。
        'juhe_sql_builtin_migration_v1': true,
        'juhe_custom_sources': jsonEncode([
          const SourceEntry(
            id: 'jar:zakatv:ZakaJavrate',
            name: '🔞鉴黄师',
            kind: SourceKind.jarImport,
            extra: {'builtin': true, 'contentType': 'video'},
          ).toJson(),
        ]),
      });
      // 站点库批（2026-11-27）后登记表 load 末尾含站点库落盘同步
      // （真实文件读），在假异步正文里 await 完不成：改走真异步
      // （load 有幂等标记，后续页面内调用即刻返回）。断言未动。
      await tester.runAsync(() => SourceRegistry.instance.load());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  clientForSite: (id) => _FakeFilmClient(title: '作品-$id'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('暂无可显示的影视站'), findsNothing);
      expect(find.text('作品-jar:zakatv:ZakaJavrate'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('回空的站不记失败：有内容的站出卡，不显示“取不到”', (tester) async {
      await setPhoneSurface(tester);
      final sites = <({String id, String name, String kind})>[
        (id: 'video1', name: '测试视频站1', kind: 'video'),
        (id: 'video2', name: '测试视频站2', kind: 'video'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  sites: sites,
                  clientForSite: (id) => id == 'video2'
                      ? _FakeFilmClient(title: '空站作品', emptyCatalog: true)
                      : _FakeFilmClient(title: '视频站作品'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('视频站作品'), findsOneWidget);
      // 回空的站不算失败：不显示「N 个站取不到」。
      expect(find.textContaining('取不到'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('全失败时显示取不到、可重试', (tester) async {
      await setPhoneSurface(tester);
      final sites = <({String id, String name, String kind})>[
        (id: 'video1', name: '测试视频站', kind: 'video'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  sites: sites,
                  clientForSite: (id) =>
                      _FakeFilmClient(title: '视频站作品', throwCatalog: true),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('推荐影视暂时取不到，稍后再试一次。'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('全回空时显示暂无内容，不说取不到', (tester) async {
      await setPhoneSurface(tester);
      final sites = <({String id, String name, String kind})>[
        (id: 'video1', name: '测试视频站', kind: 'video'),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  sites: sites,
                  clientForSite: (id) =>
                      _FakeFilmClient(title: '空站作品', emptyCatalog: true),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 核心正常回空：如实显示暂无内容，不说「取不到」。
      expect(find.text('推荐影视暂无内容。'), findsOneWidget);
      expect(find.text('推荐影视暂时取不到，稍后再试一次。'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeFilmClient extends DramaSiteContentClient {
  _FakeFilmClient({
    required this.title,
    this.throwCatalog = false,
    this.emptyCatalog = false,
  });

  final String title;

  /// catalog 抛错：模拟超时/报错的站（记失败）。
  final bool throwCatalog;

  /// catalog 回空列表：模拟核心正常回空的站（不记失败）。
  final bool emptyCatalog;

  @override
  Future<List<DramaSiteCategory>> categories() async => const [
    DramaSiteCategory('all', '全部'),
  ];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    if (throwCatalog) throw StateError('模拟取数失败');
    if (emptyCatalog) {
      return const DramaSiteCatalogPage(items: [], hasMore: false);
    }
    return DramaSiteCatalogPage(
      items: [DramaSiteItem(id: 'v1', title: title, cover: '')],
      hasMore: false,
    );
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async =>
      const DramaSiteDetail(id: '', title: '', cover: '', episodes: []);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async =>
      const DramaPlaySource(url: '');
}
