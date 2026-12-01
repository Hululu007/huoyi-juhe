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

/// 推荐页全局「影视」区：2026-11-30 起无门禁，全量可见；
/// 视频站与阅读站按登记表顺序拼在一起（纯函数 [visibleFilmZoneSites]
/// 不分池，widget 层只取其中视频站平铺推荐，阅读站走各自的分站区）。
/// 同日内置站改版合流：测试条目改按新 manifest 搭（见
/// embedded_test_entries.dart），manifest 的 py/jar 行全是演员库
/// 内部借用（internal），不进影视区——故纯函数口径下视频侧为
/// 空、阅读 38 站全量（2026-12-02 听书补入 7 站前为 31 站）；影视区实际视频站来自插件包与用户导入。
///
/// 影视区不含短剧：短剧站已在统一表里摘掉。视频行
/// 382 行 = 分档影视行 314（第 1 档 68 + 第 2 档 80 + 第 3 档 97 +
/// 第 4 档 69）+ 不分档影视行 68（从未进核心的 jar/种子站
/// 与 YouTube 行；芽果/AI淫航/幻影AI 各 jar+种子两行共 6 行是
/// 短剧站，不分档；2026-11-09 复核又摘掉 AI不用钱与黄果漫剧
/// 2 行种子）；阅读档位按 38 站登记顺序的固定分档
/// （阅读站表不变，变了再改这里；2026-12-02 补入的成人听书
/// 两站并入第 3 档）。
/// 行数与 video_page_tier_test 的统一表一致（382 行）；旧注里的
/// 289 行（240 分档 + 49 不分档）是种子 115 条、登记表 201 站时代
/// 的数，恢复树里种子 207 条、登记表 273 站时改前真数已是 381 行，
/// 本次合入 5 行到 386；2026-11-26 MissAV 收拢摘 4 个 jar 重复
/// 登记行、分档表 278→275，行数再到 382（逐档增减见 IMPL_REPORT）。
/// 2026-11-27 站点库批：测试条目改按随包名单搭（真实分区口径），
/// 行数 382→377（差额见 embedded_test_entries.dart 文件头注），
/// 本文件各处计数断言已同步。
void main() {
  /// 内嵌站测试条目（种子 + jar），与生产登记一致。
  final entries = embeddedTestEntries();

  /// 非成人阅读站 id。
  final nonAdultReading = coreReadingSiteIds
      .where((id) => !coreAdultReadingSiteIds.contains(id))
      .toList();

  /// 成人阅读站全量（原按阅读登记表下标分四档，门禁取消后合并）。
  const readingTierAdult = <int, List<String>>{
    0: [
      '1000novel', '69story', 'buliang', 'canovel', 'cheniyo', 'cjg',
      'h528',
    ],
    1: [
      'hwg4', 'jywx2', 'lbwen', 'ssxxs', 'yinse', '55comics',
      'csmanhua',
    ],
    2: ['ho5ho', 'modu18'],
    3: ['hsvoice31', 'hysxs', 'asmrmoon', 'asmrhoney'],
  };

  test('无门禁＋新 manifest：视频侧为空（py/jar 全 internal），阅读全量，四类齐全，无重复 id', () {
    final sites = visibleFilmZoneSites(entries);
    // manifest py/jar 行全是 internal、不进影视区，视频侧为
    // 空；阅读 38 站全量（2026-11-30 取消门禁后的口径，不再
    // 按修为分档；2026-12-02 听书补入 7 站后 31→38）。
    expect(
      sites.where((s) => s.kind == 'video').length,
      0,
    );
    expect(
      sites.length,
      coreReadingSiteIds.length,
    );
    final kinds = <String, int>{};
    for (final s in sites) {
      kinds[s.kind] = (kinds[s.kind] ?? 0) + 1;
    }
    final readingKinds = <String, int>{};
    for (final kind in coreReadingKinds.values) {
      readingKinds[kind] = (readingKinds[kind] ?? 0) + 1;
    }
    expect(kinds['video'], isNull);
    expect(kinds['novel'], readingKinds['novel']);
    expect(kinds['comic'], readingKinds['comic']);
    expect(kinds['audio'], readingKinds['audio']);
    final ids = sites.map((s) => s.id).toList();
    expect(ids.toSet().length, ids.length);
    // internal 借用行不进影视区（演员库内部用）。
    expect(ids.contains('seed_missav'), isFalse);
    expect(ids.contains('jar:zakatv:ZakaJavrate'), isFalse);
    expect(ids.contains('jar:zakatv:ZakaMjv011'), isFalse);
    expect(ids.contains('hsvoice31'), isTrue);
    expect(ids.contains('hysxs'), isTrue);
    expect(ids.contains('1000novel'), isTrue);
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
    // 阅读成人站全量在列（原分档表四档合并）。
    final reading = [for (final s in sites) if (s.kind != 'video') s];
    expect(
      reading.map((s) => s.id).toSet(),
      {
        ...nonAdultReading,
        for (final tier in readingTierAdult.values) ...tier,
      },
    );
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

    testWidgets('无门禁：原高档站（鉴黄师）打开即进影视区池', (tester) async {
      await setPhoneSurface(tester);
      // 登记表里只放鉴黄师的 jar 行：它原先钉在最高档、要攒够
      // 进度才进池；门禁取消后打开即在池里出卡。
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
      await tester.runAsync(() => SourceRegistry.instance.load());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                HomeFilmZone(
                  gridWidth: 328,
                  clientForSite: (id) =>
                      _FakeFilmClient(title: '作品-$id'),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('作品-jar:zakatv:ZakaJavrate'), findsOneWidget);
      expect(find.text('暂无可显示的影视站'), findsNothing);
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
  Future<List<DramaSiteCategory>> categories() async =>
      const [DramaSiteCategory('all', '全部')];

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
