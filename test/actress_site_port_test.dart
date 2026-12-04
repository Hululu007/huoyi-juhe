// 演员库站点更新批（2026-11-30，照火蚁TV 现行换法搬入）验收：
// 1) MJV 域名轮换：域名表序（015 主 + 011/008/006/005）、
//    失败换下一个、活动域名记忆、全灭抛中文错；
// 2) py 线路槽位：第 4 位 missav → chaoliu/MJV、竞速四源、
//    慢源表不含 chaoliu、chaoliu 探活按番号直达详情不走搜索；
// 3) 分类尾段映射：映射值、未映射回 null、全 34 类有账
//    （映射/未映射/索引与名册类三者其一）；关联作品页在线
//    段先 MJV、取空回落 MissAV、未映射不问 MJV；
// 4) 磁力网页补位：javpk/1wk 解析（令牌/认亲/磁力表）、
//    客户端按哈希合并去重、补位服务落盘复用不重查。
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_category_works_page.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_magnet_web_sources.dart';
import 'package:fqapp/actress/actress_mjv_mapping.dart';
import 'package:fqapp/actress/actress_onewk_web.dart';
import 'package:fqapp/actress/actress_online_lines.dart';
import 'package:fqapp/actress/actress_py_bridge.dart';
import 'package:fqapp/actress/actress_py_lines.dart';
import 'package:fqapp/actress/missav_categories.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async => CatalogPage(const [], page: page);

  @override
  Future<CatalogPage> searchAcross(List<String> sources, String query) async =>
      CatalogPage(const []);

  @override
  Future<void> searchAcrossProgressive(
    List<String> sources,
    String query, {
    required void Function(String source, List<Drama> items) onSite,
    bool Function()? shouldStop,
  }) async {}

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => drama.cover;

  @override
  Future<DramaDetail> detail(Drama drama) async =>
      DramaDetail(drama, const []);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: '');
}

/// 探活记录型假仓库：记 searchProgress/detail 的调用口径。
class _ProbeRepository extends _FakeRepository {
  var searchProgressCalls = 0;
  Drama? detailDrama;

  @override
  Future<CatalogPage> searchProgress(String source, String query) async {
    searchProgressCalls++;
    return CatalogPage(const []);
  }

  @override
  Future<DramaDetail> detail(Drama drama) async {
    detailDrama = drama;
    return DramaDetail(drama, [
      Episode({'id': 'jpcode:SSIS-123', 'title': '正片'}, 1),
    ]);
  }

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: 'https://cdn.example.com/x.m3u8');
}

/// 关联作品页记录型假仓库：按站给预置行、记目录调用。
class _RecordingRepository extends _FakeRepository {
  _RecordingRepository(this.rowsBySource);

  final Map<String, List<Drama>> rowsBySource;
  final calls = <(String, int, String)>[];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async {
    calls.add((source, page, category));
    final rows = page == 1 ? (rowsBySource[source] ?? const <Drama>[]) : const <Drama>[];
    return CatalogPage(rows, page: page, hasMore: false);
  }
}

const _magnetUrl =
    'magnet:?xt=urn:btih:7CEA8E75017C618461F4558B74C09BFC33D06E98'
    '&dn=SSIS-123';

String _magnetTableHtml() {
  final encoded = base64Encode(utf8.encode(_magnetUrl));
  return '<table id="Magnet-cont"><tr><td>'
      '<a id="$encoded" href="#">[SSIS-123][6.38GB][2022-10-10]</a>'
      '</td><td><span>中字</span></td></tr></table>';
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MJV 域名轮换', () {
    setUp(() => MjvDomainRotation.resetForTest());
    tearDown(() => MjvDomainRotation.resetForTest());

    test('域名表照火蚁 chaoliu 蜘蛛序：015 主 + 011/008/006/005', () {
      expect(kMjvDomains, [
        'https://mjv015.com',
        'https://mjv011.com',
        'https://mjv008.com',
        'https://mjv006.com',
        'https://mjv005.com',
      ]);
      expect(MjvDomainRotation.active, 'https://mjv015.com');
      expect(MjvDomainRotation.order.first, 'https://mjv015.com');
    });

    test('ChaoliuPySource.site 是轮换活动域名（不再钉死 mjv011）', () {
      final source = ChaoliuPySource(ActressPyBridge(_FakeRepository()));
      expect(source.site, 'https://mjv015.com');
    });

    test('主域名失败自动换下一个、成功域名被记住', () async {
      final tried = <String>[];
      Future<String> fetch(String url, Map<String, String> headers) async {
        tried.add(url);
        if (url.startsWith('https://mjv008.com')) return '<html>ok</html>';
        throw AppFailure('连不上');
      }

      final text = await MjvDomainRotation.fetchPath(fetch, '/zh/');
      expect(text, '<html>ok</html>');
      expect(tried, [
        'https://mjv015.com/zh/',
        'https://mjv011.com/zh/',
        'https://mjv008.com/zh/',
      ]);
      expect(MjvDomainRotation.active, 'https://mjv008.com');
      expect(MjvDomainRotation.order.first, 'https://mjv008.com');
    });

    test('全灭抛 AppFailure、不留假活动域名', () async {
      Future<String> fetch(String url, Map<String, String> headers) async =>
          throw AppFailure('连不上');
      await expectLater(
        MjvDomainRotation.fetchPath(fetch, '/zh/'),
        throwsA(isA<AppFailure>()),
      );
      expect(MjvDomainRotation.active, 'https://mjv015.com');
    });
  });

  group('py 线路槽位', () {
    test('第 4 位是 chaoliu/MJV（懒查询）、MissAV 不在表内', () {
      expect(
        [for (final s in kActressPyLineSources) s.id],
        ['avdb', 'javmenu', 'memojav', 'chaoliu'],
      );
      expect(
        [for (final s in kActressPyLineSources) s.label],
        ['AVDB', 'JavMenu', 'MemoJav', 'MJV'],
      );
      expect(kActressPyLineSources.last.lazy, isTrue);
    });

    test('竞速 py 路四源含 chaoliu、不含 missav', () {
      expect(kActressPyRaceSourceIds, [
        'avdb',
        'javmenu',
        'memojav',
        'chaoliu',
      ]);
    });

    test('慢源表只有 javmenu/memojav（chaoliu 直达详情不走搜索、不进慢源）', () {
      expect(kActressSlowPyLineSourceIds, {'javmenu', 'memojav'});
      expect(actressIsSlowPyLineSource('chaoliu'), isFalse);
    });

    test('线路显示序第 6 位是 chaoliu、missav 不在序内', () {
      expect(kActressLineDisplayOrder.indexOf('chaoliu'), 5);
      expect(kActressLineDisplayOrder.contains('missav'), isFalse);
    });

    test('chaoliu 探活按番号直达详情（code_<番号>）、不走搜索', () async {
      final repository = _ProbeRepository();
      final (status, hit) = await actressPyLineProbe(
        repository: repository,
        sourceId: 'chaoliu',
        code: 'SSIS-123',
      );
      expect(status, ActressPyLineProbeStatus.found);
      expect(hit, isNotNull);
      expect(repository.searchProgressCalls, 0);
      expect(repository.detailDrama?.id, 'code_SSIS-123');
      expect(repository.detailDrama?.source, 'chaoliu');
    });

    test('missav 探活口径不变：直达详情吃番号本身', () async {
      final repository = _ProbeRepository();
      final (status, _) = await actressPyLineProbe(
        repository: repository,
        sourceId: 'missav',
        code: 'SSIS-123',
      );
      expect(status, ActressPyLineProbeStatus.found);
      expect(repository.searchProgressCalls, 0);
      expect(repository.detailDrama?.id, 'SSIS-123');
      expect(repository.detailDrama?.source, 'missav');
    });
  });

  group('分类尾段映射', () {
    test('映射值照火蚁表', () {
      expect(mjvTailCategoryFor('chinese-subtitle'), 'chinese_random/all');
      expect(mjvTailCategoryFor('new'), 'content_news/all');
      expect(mjvTailCategoryFor('release'), 'content_news/all');
      expect(
        mjvTailCategoryFor('uncensored-leak'),
        'reducing-mosaic_random/all',
      );
      expect(mjvTailCategoryFor('siro'), 'amateurjav_random/all');
      expect(mjvTailCategoryFor('heyzo'), 'uncensored_makersr/17/HEYZO');
      expect(mjvTailCategoryFor('1pondo'), 'uncensored_makersr/32/一本道(1pondo)');
      expect(
        mjvTailCategoryFor('marriedslash'),
        'uncensored_makersr/38/人妻斬り0930',
      );
    });

    test('未映射类回 null（照旧走 MissAV）', () {
      for (final tid in [
        'fc2',
        'madou',
        'genres',
        'genres/VR',
        'makers',
        'today-hot',
        'luxu',
      ]) {
        expect(mjvTailCategoryFor(tid), isNull, reason: tid);
      }
    });

    test('全 34 类有账：映射 17 + 未映射 14 + genres/名册 3', () {
      expect(kMissavToMjvTailCategory.length, 17);
      expect(kMissavTailUnmappedTids.length, 14);
      const excluded = {'genres', 'actresses', 'actresses/ranking'};
      for (final category in kMissavCategories) {
        final tid = category.tid;
        final accounted =
            kMissavToMjvTailCategory.containsKey(tid) ||
            kMissavTailUnmappedTids.contains(tid) ||
            excluded.contains(tid);
        expect(accounted, isTrue, reason: tid);
      }
      // 映射键与未映射集不许重叠。
      expect(
        kMissavToMjvTailCategory.keys.toSet().intersection(
          kMissavTailUnmappedTids,
        ),
        isEmpty,
      );
    });
  });

  group('关联作品页在线段回落', () {
    Future<void> pumpPage(
      WidgetTester tester,
      _RecordingRepository repository,
      MissavCategory category,
    ) async {
      tester.view.physicalSize = const Size(800, 2000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: ActressCategoryWorksPage(
            category: category,
            repository: repository,
            store: LocalStore(),
            database: MemoryActressDatabase(),
            localLoader: (category, actress) async => const [],
            mountedLoader: (category, actress) async => const [],
          ),
        ),
      );
      await _until(
        tester,
        () =>
            tester
                .widget<Text>(
                  find.byKey(const ValueKey('category-works-total')),
                )
                .data !=
            '',
      );
    }

    testWidgets('映射类：MJV 出货就用 MJV、不问 MissAV 第一页', (tester) async {
      final repository = _RecordingRepository({
        'chaoliu': [
          Drama(id: 'ssis-123', source: 'chaoliu', title: 'SSIS-123 MJV 片'),
        ],
        'missav': [
          Drama(id: 'ssis-999', source: 'missav', title: 'SSIS-999 MissAV 片'),
        ],
      });
      await pumpPage(
        tester,
        repository,
        const MissavCategory('chinese-subtitle', '中文字幕'),
      );
      expect(find.text('SSIS-123 MJV 片'), findsOneWidget);
      expect(find.text('MJV'), findsOneWidget);
      expect(
        repository.calls.where((c) => c.$1 == 'chaoliu' && c.$2 == 1),
        isNotEmpty,
      );
      expect(
        repository.calls.where((c) => c.$1 == 'missav' && c.$2 == 1),
        isEmpty,
      );
      // MJV 分类 id 必须是映射表给的蜘蛛分类 id。
      expect(
        repository.calls.firstWhere((c) => c.$1 == 'chaoliu').$3,
        'chinese_random/all',
      );
    });

    testWidgets('映射类：MJV 取空回落 MissAV', (tester) async {
      final repository = _RecordingRepository({
        'missav': [
          Drama(id: 'ssis-123', source: 'missav', title: 'SSIS-123 MissAV 片'),
        ],
      });
      await pumpPage(
        tester,
        repository,
        const MissavCategory('chinese-subtitle', '中文字幕'),
      );
      expect(find.text('SSIS-123 MissAV 片'), findsOneWidget);
      expect(find.text('MissAV'), findsOneWidget);
      expect(
        repository.calls.where((c) => c.$1 == 'missav' && c.$2 == 1),
        isNotEmpty,
      );
    });

    testWidgets('未映射类：不问 MJV、直接 MissAV', (tester) async {
      final repository = _RecordingRepository({
        'missav': [
          Drama(id: 'fc2-123', source: 'missav', title: 'FC2-123 MissAV 片'),
        ],
      });
      await pumpPage(tester, repository, const MissavCategory('fc2', 'FC2'));
      expect(find.text('FC2-123 MissAV 片'), findsOneWidget);
      expect(repository.calls.where((c) => c.$1 == 'chaoliu'), isEmpty);
    });
  });

  group('磁力网页补位解析', () {
    test('javpk 令牌抽取', () {
      final token = javpkSearchTokenOf(
        '<input type="hidden" name="code" value="12345">'
        '<input type="hidden" name="hash" value="abcdef0123">',
      );
      expect(token?.code, '12345');
      expect(token?.hash, 'abcdef0123');
      expect(javpkSearchTokenOf('<html></html>'), isNull);
    });

    test('javpk 搜索认亲：跳过近似番号、认准目标文章', () {
      final html = '<a href="/article/aaa.html">[SSIS-124 别的片]</a>'
          '<a href="/article/bbb.html">[SSIS-123 目标片]</a>';
      expect(javpkArticlePathOf(html, 'SSIS-123'), '/article/bbb.html');
      expect(javpkArticlePathOf(html, 'SSIS-999'), isNull);
    });

    test('javpk 磁力表：base64 解码 + 大小/日期/标记拆分 + 验真', () {
      final links = javpkMagnetsOf(_magnetTableHtml());
      expect(links, hasLength(1));
      expect(links.single.url, _magnetUrl);
      expect(links.single.sizeLabel, '6.38GB');
      expect(links.single.date, '20221010');
      expect(links.single.tags, ['中字']);
      expect(javpkMagnetsOf('<html>no table</html>'), isEmpty);
    });

    test('1wk 磁力表与 javpk 同模板、同表同解', () {
      final links = onewkMagnetsOf(_magnetTableHtml());
      expect(links, hasLength(1));
      expect(links.single.url, _magnetUrl);
    });

    test('1wk 搜索认亲：帖子卡时间行番号命中才认', () {
      final html = '<div class="post grid">'
          '<a href="/c/xyz123">图</a><span class="time">SSIS-123</span></div>'
          '<div class="post grid">'
          '<a href="/c/other">图</a><span class="time">SSIS-124</span></div>';
      expect(onewkArticlePathOf(html, 'SSIS-123'), '/c/xyz123');
      expect(onewkArticlePathOf(html, 'SSIS-999'), isNull);
    });

    test('客户端合并：同哈希只留先到（javpk 优先于 1wk）', () async {
      final client = MagnetWebClient(
        fetch: (url) async => '',
        sources: [
          MagnetWebSource(
            id: 'javpk',
            label: 'JavPK',
            run: (fetch, code) async => [
              MagnetLink(name: 'a', url: _magnetUrl),
            ],
          ),
          MagnetWebSource(
            id: 'onewk',
            label: '1wk',
            run: (fetch, code) async => [
              MagnetLink(name: 'b', url: _magnetUrl),
            ],
          ),
        ],
      );
      final hits = await client.searchAll('SSIS-123');
      expect(hits, hasLength(1));
      expect(hits.single.sourceId, 'javpk');
    });

    test('补位服务：正结果落盘复用、第二次不重查', () async {
      SharedPreferences.setMockInitialValues({});
      var runs = 0;
      final supplement = WebMagnetSupplement(
        client: MagnetWebClient(
          fetch: (url) async => '',
          sources: [
            MagnetWebSource(
              id: 'javpk',
              label: 'JavPK',
              run: (fetch, code) async {
                runs++;
                return [MagnetLink(name: 'a', url: _magnetUrl)];
              },
            ),
          ],
        ),
      );
      final first = await supplement.resolveOnOpen('SSIS-123');
      final second = await supplement.resolveOnOpen('SSIS-123');
      expect(first, hasLength(1));
      expect(second, hasLength(1));
      expect(runs, 1);
    });

    test('名单只有 javpk → 1wk 两站（javgood/avgod/hotbt 不在）', () {
      expect([for (final s in magnetWebSources) s.id], ['javpk', 'onewk']);
    });
  });
}
