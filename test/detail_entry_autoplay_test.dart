// 详情页进页自动播放全覆盖（2026-11-30 用户令「所有视频进入
// 详情页自动播放」）新测：
//
// - 片库详情页（SeriesDetailPage 影视风味）：目录与历史落定后
//   内联播放器自动起播，不用点海报播放钮；有断点时按历史集
//   起播；全部集禁用时不起播、停在详情页。
// - 本站无可播线路时，在线搜线（JavdbDetailSections）经宿主
//   开 entryAutoPlay 门后自动开播：门没开时预搜只备候选不抢
//   播（对照组），开门后已探到的第一条可用线直接交宿主。
// - 番茄侧详情页（DetailPage）视频类：目录落定后自动经内核
//   门面开播放页一次；小说/听书不触发；目录为空不触发。
// - 短剧风味 SeriesDetailPage 不自动推播放页（无内联面，宿主
//   契约是关详情回宿主播放，自动推会自弹页——决定见报告）。
//
// 全部注入假件（受控播放器/假加载器/脚本探活），不真连网。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/javdb_detail_sections.dart';
import 'package:fqapp/models/media_item.dart' hide Episode;
import 'package:fqapp/models/playlet_comment.dart';
import 'package:fqapp/pages/detail_page.dart';
import 'package:fqapp/pages/kernel_player_page.dart';
import 'package:fqapp/pages/series_detail_page.dart';
import 'package:fqapp/services/shelf_store.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';
import 'support/series_detail_fixtures.dart';

/// 等真异步：真时间轮询 + pump，直到条件成立或轮次耗尽。
Future<void> _until(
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

String _envelope(Object? data) => jsonEncode({'success': 1, 'data': data});

// ---------- JavdbDetailSections 侧假件（照 detail_presearch_test） ----------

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
  Future<String> cover(Drama drama, {bool force = false}) async => drama.cover;

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, const []);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: 'https://example.test/x.m3u8');
}

class _ScriptedProbe extends CrossSiteProbeService {
  _ScriptedProbe(this.handlers) : super(repository: _FakeRepository());

  final Map<String, Future<CrossSiteProbeResult> Function()> handlers;

  @override
  Future<CrossSiteProbeResult> probeProvider(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) {
    final handler = handlers[provider.id];
    if (handler != null) return handler();
    return Future.value(
      CrossSiteProbeResult(
        provider: provider,
        siteId: siteId,
        status: CrossSiteProbeStatus.empty,
      ),
    );
  }
}

CrossSiteProbeResult _found(CrossSiteProvider provider, String siteId) {
  final drama = Drama(id: '$siteId-1', source: siteId, title: '样本');
  return CrossSiteProbeResult(
    provider: provider,
    siteId: siteId,
    status: CrossSiteProbeStatus.found,
    versions: [
      CrossSiteVersion(
        label: '正片',
        detail: DramaDetail(drama, [
          Episode({'id': 'e1', 'title': '正片', 'flag': '正片'}, 1),
        ]),
        lines: [CrossSiteLine(label: '正片', episodeIndex: 0)],
      ),
    ],
  );
}

JavdbApiClient _fakeClient() {
  return JavdbApiClient(
    fetch: (url) async {
      if (url.contains('api/v2/search')) {
        return _envelope({
          'movies': [
            {'id': 'wKm94b', 'number': 'FPRE-249', 'title': 'FPRE-249 样本'},
          ],
        });
      }
      if (url.contains('/reviews')) return _envelope({'reviews': const []});
      if (url.contains('lists/related')) return _envelope({'lists': const []});
      return _envelope(null);
    },
  );
}

// ---------- DetailPage 侧 ----------

MediaItem _detailItem(String kind) => MediaItem(
  id: 'episode',
  seriesId: 'series',
  title: '测试条目',
  cover: '',
  author: '',
  badge: '',
  ep: '2',
  kind: kind,
);

final _detailChapters = [
  Chapter(itemId: 'first', title: '第1集', volumeName: ''),
  Chapter(itemId: 'second', title: '第2集', volumeName: ''),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp(
      'detail-entry-autoplay-test-',
    );
    Hive.init(directory.path);
    await ShelfStore.instance.init();
  });
  tearDownAll(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  // ---------- 片库详情页（影视风味）：内联进页起播 ----------

  Future<void> pumpFilmPage(
    WidgetTester tester, {
    required List<Chapter> episodes,
    required List<String> loadedItems,
    required List<ControlledNativePlayer> players,
    MemoryReaderStore? historyStore,
  }) async {
    await tester.pumpWidget(
      hostPage(
        SeriesDetailPage(
          seriesId: 'film-autoplay-1',
          title: '自动播放样本',
          cover: '',
          historyStore: historyStore ?? MemoryReaderStore(),
          seriesLoader: (_) async =>
              seriesDetailFixture(episodeCount: episodes.length),
          commentLoader: (_) async => const PlayletCommentPage(),
          directoryLoader: (_) async => [episodes],
          siteDetailLoader: (_) async => const FilmSiteDetail(
            synopsis: '简介',
            extra: {'play_from': '样本站'},
            stills: [],
          ),
          contentLoader: (itemId, tab) async {
            loadedItems.add(itemId);
            return {'video_url': 'https://example.invalid/$itemId.mp4'};
          },
          playerFactory: () {
            final player = ControlledNativePlayer();
            players.add(player);
            return player;
          },
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('影视详情页：进页自动起播第一集，不用点播放钮', (tester) async {
    final loadedItems = <String>[];
    final players = <ControlledNativePlayer>[];
    await pumpFilmPage(
      tester,
      episodes: [chapterAt(0), chapterAt(1)],
      loadedItems: loadedItems,
      players: players,
    );
    await _until(tester, () => players.isNotEmpty && loadedItems.isNotEmpty);
    expect(players, hasLength(1));
    expect(loadedItems.first, 'ep-0');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('影视详情页：有断点时进页自动播从历史集起播', (tester) async {
    final loadedItems = <String>[];
    final players = <ControlledNativePlayer>[];
    await pumpFilmPage(
      tester,
      episodes: [chapterAt(0), chapterAt(1)],
      loadedItems: loadedItems,
      players: players,
      historyStore: MemoryReaderStore(entry: {'episodeId': 'ep-1'}),
    );
    await _until(tester, () => loadedItems.isNotEmpty);
    expect(loadedItems.first, 'ep-1');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('影视详情页：全部集禁用时不起播，停在详情页', (tester) async {
    final loadedItems = <String>[];
    final players = <ControlledNativePlayer>[];
    await pumpFilmPage(
      tester,
      episodes: [chapterAt(0, disabled: true), chapterAt(1, disabled: true)],
      loadedItems: loadedItems,
      players: players,
    );
    // 给足落定时间：目录与历史都回来后仍不应起播。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players, isEmpty);
    expect(loadedItems, isEmpty);
    expect(find.byType(SeriesDetailPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('短剧风味详情页：进页不自动推播放页（宿主契约，见报告）', (
    tester,
  ) async {
    await tester.pumpWidget(
      hostPage(
        SeriesDetailPage(
          seriesId: 'drama-autoplay-1',
          kind: 'video',
          title: '短剧样本',
          cover: '',
          historyStore: MemoryReaderStore(),
          seriesLoader: (_) async => seriesDetailFixture(),
          commentLoader: (_) async => const PlayletCommentPage(),
          directoryLoader: (_) async => [
            [chapterAt(0), chapterAt(1)],
          ],
        ),
      ),
    );
    await tester.pump();
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(find.byType(SeriesDetailPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // ---------- 在线搜线：entryAutoPlay 开门后进页自动播 ----------

  testWidgets('在线搜线：门未开不抢播，宿主开 entryAutoPlay 后第一条可用线自动开播', (
    tester,
  ) async {
    final autoPlayed = <String>[];
    late CrossSiteProvider avdbProvider;
    final probe = _ScriptedProbe({
      'avdb': () async => _found(avdbProvider, 'avdb-site'),
    });
    // 先从组件同一行表里拿到 avdb 的 provider 实例（脚本按 id 分发，
    // 结果要带组件行内同一个 provider 对象）。
    avdbProvider = javdbEffectiveProviders().firstWhere(
      (provider) => provider.id == 'avdb',
    );

    Widget tree(bool entryAutoPlay) => MaterialApp(
      home: Scaffold(
        body: SingleChildScrollView(
          child: JavdbDetailSections(
            code: 'FPRE-249',
            client: _fakeClient(),
            repository: _FakeRepository(),
            probeService: probe,
            entryAutoPlay: entryAutoPlay,
            onAutoPlayLine: (version, line) async {
              autoPlayed.add(version.label);
              return true;
            },
            onPlayLine: (_, _) async {},
          ),
        ),
      ),
    );

    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(tree(false));
    await _until(
      tester,
      () => find.text('在线播放').evaluate().isNotEmpty,
      rounds: 60,
    );
    // 预搜落定后给自动播足够的机会窗口：门未开，绝不触发。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(autoPlayed, isEmpty);

    // 宿主落定本站无线路 → 开门（同一位置重建，State 保留）。
    await tester.pumpWidget(tree(true));
    await _until(tester, () => autoPlayed.isNotEmpty);
    expect(autoPlayed, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // ---------- 番茄侧详情页：视频类进页开播 ----------

  Future<void> pumpDetailPage(
    WidgetTester tester, {
    required String kind,
    List<Chapter>? chapters,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: DetailPage(
          item: _detailItem(kind),
          readerStore: MemoryReaderStore(),
          detailLoader: (id, {String tab = '小说'}) async => {},
          directoryLoader: (id, {String tab = '小说'}) async => [
            chapters ?? _detailChapters,
          ],
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('番茄视频详情页：进页自动开播放页（经内核门面），不用点播放钮', (
    tester,
  ) async {
    await pumpDetailPage(tester, kind: 'video');
    await _until(
      tester,
      () => find.byType(KernelPlayerPage).evaluate().isNotEmpty,
    );
    expect(find.byType(KernelPlayerPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    // PlayerPage.dispose 里 setKeepScreenOn 会留一个 10 秒定时器
    // （播放页既有行为、非本批引入）：推进假时钟让它烧完，
    // 免得收尾断言报「Timer still pending」。
    await tester.pump(const Duration(seconds: 11));
  });

  testWidgets('番茄小说/听书详情页：进页不自动开播放页', (tester) async {
    for (final kind in ['book', 'audio']) {
      await pumpDetailPage(tester, kind: kind);
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(
        find.byType(KernelPlayerPage),
        findsNothing,
        reason: '$kind 不应自动开播',
      );
      await tester.pumpWidget(const SizedBox.shrink());
    }
  });

  testWidgets('番茄视频详情页：目录为空（加载无果）不自动开播，停在详情页', (
    tester,
  ) async {
    await pumpDetailPage(tester, kind: 'video', chapters: const []);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(find.byType(DetailPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
