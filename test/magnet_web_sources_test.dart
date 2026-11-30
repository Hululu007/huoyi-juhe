// 在线磁力补位（javpk + 1wk）与 1wk 剧照补位测试（2026-11-30）：
// 夹具全部为实拉真页（1wk/javpk，见 test/fixtures/），解析
// 断言对真数据；服务层与页面接线用注入假件，不碰真网真盘。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_online_detail.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/actress/actress_javdb_api.dart' as javdb_page;
import 'package:fqapp/actress/javdb_api.dart' as javdb_core;
import 'package:fqapp/actress/magnet_web_sources.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

String _fixture(String name) =>
    File('test/fixtures/$name').readAsStringSync();

bool _isMagnet(String url) {
  final match = RegExp(
    r'^magnet:\?xt=urn:btih:([0-9a-fA-F]{40}|[2-7a-zA-Z]{32})(?:&|$)',
  ).firstMatch(url.trim());
  return match != null;
}

void main() {
  group('javpk 真页夹具', () {
    test('SSIS-123 文章页 28 条磁力逐条验形', () {
      final links = magnetContLinksOf(_fixture('javpk_article_ssis123.html'));
      expect(links, hasLength(28));
      for (final link in links) {
        expect(_isMagnet(link.url), isTrue, reason: link.url);
      }
    });

    test('搜索结果页认亲：番号对上才给文章路径', () {
      final html = _fixture('javpk_search_ssis123.html');
      expect(javpkArticlePathOf(html, 'SSIS-123'), isNotNull);
      expect(javpkArticlePathOf(html, 'MIDA-999'), isNull);
    });
  });

  group('1wk 真页夹具', () {
    test('正文藏 base64 块：解码后才见搜索表单与令牌', () {
      final raw = _fixture('onewk_search_page.html');
      expect(raw.contains('search.php'), isFalse);
      final decoded = onewkDecodePayloads(raw);
      expect(decoded.contains('search.php'), isTrue);
      final tokens = magnetSearchTokenOf(decoded);
      expect(tokens, isNotNull);
      expect(tokens!.code, isNotEmpty);
      expect(tokens.hash, isNotEmpty);
    });

    test('搜索结果认亲：SSIS-123 唯一详情路径', () {
      final decoded = onewkDecodePayloads(
        _fixture('onewk_search_ssis123.html'),
      );
      expect(
        onewkDetailPathOf(decoded, 'SSIS-123'),
        '/c/O23g718qGxNh69T0eMEo0A==',
      );
      expect(onewkDetailPathOf(decoded, 'MIDA-999'), isNull);
    });

    test('详情页磁力：SSIS-123 共 28 条、NNOD-001 共 9 条，逐条验形', () {
      final ssis = magnetContLinksOf(
        onewkDecodePayloads(_fixture('onewk_detail_ssis123.html')),
      );
      expect(ssis, hasLength(28));
      for (final link in ssis) {
        expect(_isMagnet(link.url), isTrue, reason: link.url);
        // 大小与日期从名字里拆进字段（[大小][日期] 形态）。
        expect(link.sizeLabel, matches(RegExp(r'^\d+(\.\d+)?[KMGT]i?B$')),
            reason: link.name);
        expect(link.date, matches(RegExp(r'^\d{8}$')), reason: link.name);
      }
      final nnod = magnetContLinksOf(
        onewkDecodePayloads(_fixture('onewk_detail_nnod001.html')),
      );
      expect(nnod, hasLength(9));
      for (final link in nnod) {
        expect(_isMagnet(link.url), isTrue, reason: link.url);
      }
    });

    test('详情页剧照：只认「预览图片」区 DMM 图、按序号排', () {
      final ssis = onewkStillsOf(
        onewkDecodePayloads(_fixture('onewk_detail_ssis123.html')),
      );
      expect(ssis, hasLength(10));
      for (var i = 0; i < ssis.length; i++) {
        expect(ssis[i], contains('jp-${i + 1}.jpg'), reason: ssis[i]);
        expect(ssis[i], contains('dmm.co.jp'), reason: ssis[i]);
      }
      final nnod = onewkStillsOf(
        onewkDecodePayloads(_fixture('onewk_detail_nnod001.html')),
      );
      expect(nnod, hasLength(20));
      expect(nnod.first, contains('jp-1.jpg'));
      expect(nnod.last, contains('jp-20.jpg'));
    });

    test('无「预览图片」区不出剧照（不拿封面/推荐图冒充）', () {
      final decoded = onewkDecodePayloads(
        _fixture('onewk_search_ssis123.html'),
      );
      expect(onewkStillsOf(decoded), isEmpty);
    });
  });

  group('客户端与补位服务', () {
    MagnetLink link(String hash) =>
        MagnetLink(name: '样本', url: 'magnet:?xt=urn:btih:$hash');

    test('双站同磁力按 infohash 去重、来源序稳定', () async {
      final hash = 'a' * 40;
      final client = MagnetWebClient(sources: [
        MagnetWebSource(
          id: 'javpk',
          label: 'JavPK',
          run: (_, _) async => [link(hash)],
        ),
        MagnetWebSource(
          id: 'onewk',
          label: '1wk',
          run: (_, _) async => [link(hash), link('b' * 40)],
        ),
      ]);
      final hits = await client.searchAll('SSIS-123');
      expect(hits, hasLength(2));
      expect(hits.first.sourceId, 'javpk');
      expect(hits.last.sourceId, 'onewk');
    });

    test('单站抛错不拖垮整链', () async {
      final client = MagnetWebClient(sources: [
        MagnetWebSource(
          id: 'javpk',
          label: 'JavPK',
          run: (_, _) async => throw StateError('boom'),
        ),
        MagnetWebSource(
          id: 'onewk',
          label: '1wk',
          run: (_, _) async => [link('c' * 40)],
        ),
      ]);
      final hits = await client.searchAll('SSIS-123');
      expect(hits, hasLength(1));
    });

    test('正结果落盘复用、落空 3 天窗、无番号零请求', () async {
      var calls = 0;
      var found = true;
      final client = MagnetWebClient(sources: [
        MagnetWebSource(
          id: 'javpk',
          label: 'JavPK',
          run: (_, _) async {
            calls++;
            return found ? [link('d' * 40)] : const [];
          },
        ),
      ]);
      SharedPreferences.setMockInitialValues({});
      final svc = WebMagnetSupplement(
        client: client,
        now: () => DateTime(2026, 11, 30),
      );
      expect(await svc.resolveOnOpen('SSIS-123'), hasLength(1));
      expect(calls, 1);
      // 第二次开页走落盘，不再发请求。
      expect(await svc.resolveOnOpen('SSIS-123'), hasLength(1));
      expect(calls, 1);
      // 落空记窗：窗内不重查。
      found = false;
      expect(await svc.resolveOnOpen('NNOD-001'), isEmpty);
      expect(calls, 2);
      expect(await svc.resolveOnOpen('NNOD-001'), isEmpty);
      expect(calls, 2);
      // 无番号（非 JAV 番号）不发任何请求。
      expect(await svc.resolveOnOpen('电视剧'), isEmpty);
      expect(calls, 2);
    });
  });

  group('剧照补位链尾路', () {
    test('JavDB 路空时落 1wk 补位；已有剧照零请求', () async {
      var onewkCalls = 0;
      Future<List<String>> fakeOneWk(String code) async {
        onewkCalls++;
        return const ['https://pics.dmm.co.jp/x/jp-1.jpg'];
      }

      final deadClient = javdb_core.JavdbApiClient(
        fetch: (_) async => throw StateError('offline'),
      );
      final filled = await actressJavdbStillsSupplement(
        current: const [],
        code: 'SSIS-123',
        client: deadClient,
        onewkStills: fakeOneWk,
      );
      expect(filled, hasLength(1));
      expect(onewkCalls, 1);

      final kept = await actressJavdbStillsSupplement(
        current: const ['https://img.test/a.jpg'],
        code: 'SSIS-123',
        client: deadClient,
        onewkStills: fakeOneWk,
      );
      expect(kept, ['https://img.test/a.jpg']);
      expect(onewkCalls, 1);
    });
  });

  group('详情页接线', () {
    late LocalStore store;
    setUp(() => store = LocalStore());
    tearDown(() => store.dispose());

    Future<void> until(
      WidgetTester tester,
      bool Function() ready, {
      int rounds = 40,
    }) async {
      for (var i = 0; i < rounds; i++) {
        if (ready()) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    /// 收尾冲假时钟：把竞速闸等短定时器烧完，免得 pending
    /// timer 污染下一件（框架在每件结束时查此不变量）。
    Future<void> flushTimers(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    void tallView(WidgetTester tester) {
      tester.view.physicalSize = const Size(420, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    ActressWorkDetailPage page({
      required bool dbHasMagnet,
      Future<List<MagnetWebHit>> Function(String code)? webLoader,
      Future<List<String>> Function(String code)? stillsLoader,
    }) {
      return ActressWorkDetailPage.local(
        vodId: 'ssis-123',
        fallback: ActressLibraryDbFallback(
          pathResolver: () async => '/fake/女优库.db',
          opener: (path) async => _FakeDb(dbHasMagnet).query,
        ),
        repository: _FakeRepository(),
        javdbClient: javdb_page.JavdbApiClient(
          fetch: (_) async => throw StateError('offline'),
        ),
        // 集成对账（20261130+3）：合入 MJV 批后竞速集多了 MJV
        // Dart 源，其多域名轮换走真实取数在本组假环境里迟迟不
        // 落定、留 30 秒超时定时器污染用例。本组口径本就是全
        // 离线（JavDB 已注入抛错），在线源取数一并注入极速失败，
        // 让竞速链当场落定；断言对象（磁力补位接线）不变。
        onlineFetch: (_, _) async => throw StateError('offline'),
        probeFetch: (_, _, _) async =>
            const FeedProbeResponse(statusCode: 404, headers: {}, headBytes: []),
        playerFactory: () => ControlledNativePlayer(),
        playUrlPrep: (url, headers) async => url,
        webMagnetLoader: webLoader,
        onewkStillsLoader: stillsLoader,
        // 竞速闸调短：假时钟下让自动播放链在测试内落定，
        // 不留 pending timer 污染下一件。
        raceGate: const Duration(milliseconds: 100),
        lateLineWindow: const Duration(milliseconds: 100),
      );
    }

    testWidgets('本地无磁力：在线补位区出现且逐条带来源标注', (tester) async {
      tallView(tester);
      var webCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: page(
            dbHasMagnet: false,
            webLoader: (code) async {
              webCalls++;
              return [
                MagnetWebHit(
                  link: MagnetLink(
                    url: 'magnet:?xt=urn:btih:${'e' * 40}',
                    name: 'SSIS-123 样本资源',
                    sizeLabel: '2.5GB',
                    date: '20240101',
                  ),
                  sourceId: 'onewk',
                  sourceLabel: '1wk',
                ),
              ];
            },
          ),
        ),
      );
      await until(
        tester,
        () => find
            .byKey(const ValueKey('work-detail-web-magnets'))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.byKey(const ValueKey('work-detail-web-magnets')),
        findsOneWidget,
      );
      expect(find.text('磁力（在线补位）'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('work-detail-web-magnet-source-0')),
        findsOneWidget,
      );
      expect(find.textContaining('1wk · 2.5GB · 2024-01-01'), findsWidgets);
      expect(webCalls, 1);
      // 库内区不出（本地没有）。
      expect(find.text('磁力（库内）'), findsNothing);
      await flushTimers(tester);
    });

    testWidgets('本地有磁力：不查在线补位、补位区不出', (tester) async {
      tallView(tester);
      var webCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: page(
            dbHasMagnet: true,
            webLoader: (code) async {
              webCalls++;
              return const [];
            },
          ),
        ),
      );
      await until(
        tester,
        () => find.text('磁力（库内）').evaluate().isNotEmpty,
      );
      // 给补位链留足时间：若误触发也会在这段时间内落定。
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 600)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      expect(webCalls, 0);
      expect(
        find.byKey(const ValueKey('work-detail-web-magnets')),
        findsNothing,
      );
      await flushTimers(tester);
    });

    testWidgets('剧照全空时 1wk 补位回填剧照区', (tester) async {
      tallView(tester);
      await tester.pumpWidget(
        MaterialApp(
          home: page(
            dbHasMagnet: false,
            webLoader: (_) async => const [],
            stillsLoader: (code) async => const [
              'https://pics.dmm.co.jp/digital/video/ssis00123/ssis00123jp-1.jpg',
              'https://pics.dmm.co.jp/digital/video/ssis00123/ssis00123jp-2.jpg',
              'https://pics.dmm.co.jp/digital/video/ssis00123/ssis00123jp-3.jpg',
              'https://pics.dmm.co.jp/digital/video/ssis00123/ssis00123jp-4.jpg',
            ],
          ),
        ),
      );
      await until(
        tester,
        () => find.text('全部 4 >').evaluate().isNotEmpty,
        rounds: 150,
      );
      expect(find.text('全部 4 >'), findsOneWidget);
      await flushTimers(tester);
    });
  });
}

class _FakeDb {
  _FakeDb(this.hasMagnet);

  final bool hasMagnet;

  final tables = {
    'videos',
    'video_play_urls',
    'video_actress',
    'actresses',
    'video_tag',
    'video_ranking',
    'index_categories',
  };

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (sql.contains('sqlite_master')) {
      return [for (final t in tables) {'name': t}];
    }
    if (sql.contains('PRAGMA table_info(actresses)')) {
      return [
        {'name': 'name'},
        {'name': 'avatar'},
      ];
    }
    if (sql.contains('PRAGMA table_info(videos)')) {
      return [
        {'name': 'content'},
      ];
    }
    if (sql.contains('PRAGMA')) return [];
    if (sql.contains('a.avatar AS avatar')) {
      return [
        {'name': '演员甲', 'avatar': ''},
      ];
    }
    if (sql.contains('content AS content')) {
      return [
        {'content': 'SSIS-123 的简介内容。'},
      ];
    }
    if (sql.contains('FROM video_play_urls')) {
      // 桥的磁力专用查询带 LIKE 'magnet:%' 尺：按真 SQL 语义
      // 回行（本地没磁力时该查询回空）。
      if (sql.contains("LIKE 'magnet:%'")) {
        return hasMagnet
            ? [
                {
                  'vod_id': 'ssis-123',
                  'play_url': 'magnet:?xt=urn:btih:${'f' * 40}',
                },
              ]
            : [];
      }
      return [
        {
          'play_url': hasMagnet
              ? 'magnet:?xt=urn:btih:${'f' * 40}'
              : 'https://v.test/ssis123.m3u8',
        },
      ];
    }
    if (sql.contains('SELECT a.name AS name FROM video_actress')) {
      return [
        {'name': '演员甲'},
      ];
    }
    if (sql.contains('SELECT tag_name AS name FROM video_tag')) {
      return [
        {'name': '剧情'},
      ];
    }
    if (sql.contains('FROM videos v')) {
      return [
        {
          'vodId': 'ssis-123',
          'title': 'SSIS-123 样本标题',
          'pic': 'https://img.test/poster.jpg',
          'play': 'https://v.test/ssis123.m3u8',
          'playAlt': '',
          'date': '2024-05-06',
          'typeName': '剧情',
          'actress': '演员甲',
        },
      ];
    }
    return [];
  }
}

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory('all', '全部')];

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
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, [
    Episode({'id': 'https://example.test/x.m3u8', 'title': '正片'}, 1),
  ]);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: 'https://example.test/x.m3u8');
}
