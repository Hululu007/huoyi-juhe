// 线路全灭落点钉死（2026-11-30 自查批）：火蚁 hide 批曾出
// 真 bug——耗尽回调在切线前无条件关内嵌播放器，全灭时播放
// 器保持关闭、用户被无声甩回海报。本文件逐面钉死凡人同源
// 落点的现行行为：
// - 演员页播中判死、自动换线全试完：内嵌播放器不关、错误
//   原因与「重试这条线路」留在播放区、海报不复活、无新播
//   放器被建；
// - 演员页竞速全灭：落「暂无可播线路」，海报播放键还在、
//   再点能重跑竞速（探针计数增长）；
// - 片库页内联播放器取流全灭：错误浮层＋「重试」留在钉顶
//   播放区，点重试重新取流；
// - 片库 JavDB 组件自动播全灭：逐行试完即止，候选行仍在
//   屏、手点候选照常起播（全灭不锁死手动路）。
// 全部注入假件，不真连网。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_online_parse.dart';
import 'package:fqapp/actress/actress_online_sources.dart';
import 'package:fqapp/actress/actress_inline_player.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/actress/javdb_detail_sections.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart' show CloudDirectLink;
import 'package:fqapp/cloud_drive/drive_code_play.dart';
import 'package:fqapp/models/media_item.dart' hide Episode;
import 'package:fqapp/widgets/series_detail/film_inline_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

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

/// 等计数稳定：连续三轮不变视为异步链收账。
Future<void> _untilStable(WidgetTester tester, int Function() count) async {
  var last = -1;
  var stable = 0;
  for (var i = 0; i < 40 && stable < 3; i++) {
    final now = count();
    if (now == last) {
      stable++;
    } else {
      stable = 0;
      last = now;
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

// ================= 演员页假件（照作品详情页既有测试同款） =================

class _FakeDb {
  final tables = {
    'videos',
    'video_play_urls',
    'video_actress',
    'actresses',
    'video_tag',
    'video_ranking',
    'index_categories',
  };

  Map<String, Object?> _row(String id, String title) => {
    'vodId': id,
    'title': title,
    'pic': 'https://img.test/poster.jpg',
    'play': 'https://v.hersav.me/abc/abc.m3u8',
    'playAlt': '',
    'date': '2024-05-06',
    'typeName': '剧情',
    'actress': '演员甲',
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
        {'name': '演员甲', 'avatar': 'https://img.test/av-a.jpg'},
        {'name': '男演员乙', 'avatar': ''},
      ];
    }
    if (sql.contains('content AS content')) {
      return [
        {'content': '这是 SIGL-020 的简介内容。'},
      ];
    }
    if (sql.contains('FROM video_play_urls')) {
      return [
        {'play_url': 'https://v.hersav.me/abc/abc.m3u8'},
      ];
    }
    if (sql.contains('SELECT a.name AS name FROM video_actress')) {
      return [
        {'name': '演员甲'},
        {'name': '男演员乙'},
      ];
    }
    if (sql.contains('SELECT tag_name AS name FROM video_tag')) {
      return [
        {'name': '中文字幕'},
        {'name': '剧情'},
      ];
    }
    if (sql.contains('FROM videos v')) {
      if (sql.contains('WHERE v.vod_id = ?')) {
        return [_row('sigl-020', 'SIGL-020 样本标题')];
      }
      return [_row('mida-002', 'MIDA-002 相关作品')];
    }
    return [];
  }
}

ActressLibraryDbFallback _fallback(_FakeDb db) {
  return ActressLibraryDbFallback(
    pathResolver: () async => '/fake/女优库.db',
    opener: (path) async => db.query,
  );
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
    Episode({'id': 'https://example.test/whos.m3u8', 'title': '正片'}, 1),
  ]);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: 'https://example.test/whos.m3u8');
}

Future<String> _fakeAv123Fetch(
  String url,
  Map<String, String> headers,
) async {
  if (url.contains('/stream')) {
    return '{"media":{"stream":"https://cdn.test/sigl-020.m3u8"}}';
  }
  if (url.contains('/cn/v/')) {
    return '<html><body>'
        '<h1>SIGL-020 在线标题</h1>'
        '<div class="preview-images">'
        '<img src="https://img.test/still1.jpg">'
        '<img src="https://img.test/still2.jpg">'
        '<img src="https://img.test/still3.jpg">'
        '<img src="https://img.test/still4.jpg">'
        '</div>'
        '<script>' +
        r'''player(JSON.parse('[{\u0022number\u0022:1,\u0022name\u0022:\u00221\u0022,\u0022url\u0022:\u0022https:\\\/\\\/embed.test\\\/e\\\/XYZ1\u0022}]')''' +
        '</script></body></html>';
  }
  return '''
<div class="card">
  <a class="card__cover" href="/cn/v/sigl-020"><img class="card__img" data-src="https://img.test/p1.jpg" alt=""></a>
  <div class="card__title">SIGL-020 在线标题</div>
</div>
''';
}

Future<String> _fakeJavdbFetch(String url) async {
  if (url.contains('/movies/')) {
    return jsonEncode({
      'success': true,
      'data': {
        'actors': [
          {'name': '演员甲', 'avatar_url': 'https://img.test/av-a.jpg'},
        ],
        'preview_images': [
          {'large_url': 'https://img.test/jdb-still.jpg'},
        ],
        'maker_name': '制作商甲',
        'series_name': '系列甲',
        'score': '8.6',
        'score_count': 321,
      },
    });
  }
  return jsonEncode({
    'success': true,
    'data': {
      'movies': [
        {
          'id': 'm1',
          'number': 'SIGL-020',
          'title': 'SIGL-020 样本标题',
          'thumb_url': 'https://img.test/thumb.jpg',
          'cover_url': 'https://img.test/poster.jpg',
          'duration': 7080,
          'release_date': '2024-05-06',
          'score': '8.6',
        },
      ],
    },
  });
}

/// 可翻转探针：alive 时回真 m3u8 头，翻死后一律 404；
/// 同时数调用次数，验竞速有没有真重跑。
class _FlipProbe {
  var alive = true;
  var calls = 0;

  Future<FeedProbeResponse> call(
    String url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    calls++;
    if (!alive) {
      return const FeedProbeResponse(
        statusCode: 404,
        headers: {},
        headBytes: [],
      );
    }
    return FeedProbeResponse(
      statusCode: 200,
      headers: const {},
      headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
    );
  }
}

DriveCodePlayFinder _noDrive() => DriveCodePlayFinder(
  isLoggedIn: () async => false,
  search: (keyword) async => const [],
  directLink: (file) async =>
      const CloudDirectLink(url: 'https://x.test/none.m3u8'),
);

// ================= 片库 JavDB 组件假件（照预搜测试同款） =================

DramaDetail _detailFor(String providerId, String label) {
  final drama = Drama(id: '$providerId-1', source: providerId, title: label);
  return DramaDetail(drama, [
    Episode({'id': 'e1', 'title': '正片', 'flag': '正片'}, 1),
  ]);
}

CrossSiteProbeResult _found(
  CrossSiteProvider provider,
  String siteId,
  String label,
) {
  return CrossSiteProbeResult(
    provider: provider,
    siteId: siteId,
    status: CrossSiteProbeStatus.found,
    versions: [
      CrossSiteVersion(
        label: label,
        detail: _detailFor(provider.id, label),
        lines: const [CrossSiteLine(label: '正片', episodeIndex: 0)],
      ),
    ],
  );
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalStore store;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    store = LocalStore();
  });
  tearDown(() => store.dispose());

  void tallView(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('演员页播中判死、换线全灭：播放器不关、错误留屏、海报不复活', (
    tester,
  ) async {
    tallView(tester);
    final probe = _FlipProbe();
    final players = <ControlledNativePlayer>[];
    await tester.pumpWidget(
      MaterialApp(
        home: ActressWorkDetailPage.online(
          source: const Av123ActressSource(),
          card: const OnlineVideoCard(
            pageUrl: 'https://123av.com/cn/v/sigl-020',
            title: 'SIGL-020 在线标题',
            cover: 'https://img.test/p1.jpg',
          ),
          fallback: _fallback(_FakeDb()),
          repository: _FakeRepository(),
          onlineFetch: _fakeAv123Fetch,
          javdbClient: JavdbApiClient(fetch: _fakeJavdbFetch),
          drivePlayFinder: _noDrive(),
          probeFetch: probe.call,
          playerFactory: () {
            final player = ControlledNativePlayer();
            players.add(player);
            return player;
          },
          playUrlPrep: (url, headers) async => url,
        ),
      ),
    );
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('work-detail-poster-play')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
    await _until(
      tester,
      () => players.any(
        (p) => p.calls.contains('create:https://cdn.test/sigl-020.m3u8'),
      ),
    );
    final playing = players.last;
    playing.emitFirstFrame();
    playing.emitPosition(const Duration(seconds: 2));
    await tester.pump();
    expect(find.byType(ActressInlinePlayer), findsOneWidget);
    final createsBefore = players
        .expand((p) => p.calls)
        .where((c) => c.startsWith('create:'))
        .length;

    // 正在播的线判死；同时全网翻死，自动换线的每个候选都
    // 过不了验活——换线链必须全灭收场。
    probe.alive = false;
    playing.errors.add(StateError('stream dead'));
    await _until(
      tester,
      () => find.text('重试这条线路').evaluate().isNotEmpty,
    );
    await _untilStable(tester, () => probe.calls);
    await tester.pump();

    // 落点钉死：播放器还挂在播放区（没被关）、错误原因与
    // 重试钮留在屏上、海报播放态没有复活（没被甩回海报）、
    // 没有任何新播放器被建出来（没切成任何一条线）。
    expect(find.byType(ActressWorkDetailPage), findsOneWidget);
    expect(find.byType(ActressInlinePlayer), findsOneWidget);
    expect(find.text('重试这条线路'), findsOneWidget);
    expect(find.textContaining('播放失败'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('work-detail-poster-play')),
      findsNothing,
    );
    final createsAfter = players
        .expand((p) => p.calls)
        .where((c) => c.startsWith('create:'))
        .length;
    expect(createsAfter, createsBefore);
  });

  testWidgets('演员页竞速全灭：落「暂无可播线路」，海报键还在、再点重跑竞速', (
    tester,
  ) async {
    tallView(tester);
    final probe = _FlipProbe()..alive = false;
    await tester.pumpWidget(
      MaterialApp(
        home: ActressWorkDetailPage.online(
          source: const Av123ActressSource(),
          card: const OnlineVideoCard(
            pageUrl: 'https://123av.com/cn/v/sigl-020',
            title: 'SIGL-020 在线标题',
            cover: 'https://img.test/p1.jpg',
          ),
          fallback: _fallback(_FakeDb()),
          repository: _FakeRepository(),
          onlineFetch: _fakeAv123Fetch,
          javdbClient: JavdbApiClient(fetch: _fakeJavdbFetch),
          drivePlayFinder: _noDrive(),
          probeFetch: probe.call,
          playerFactory: () => ControlledNativePlayer(),
          playUrlPrep: (url, headers) async => url,
        ),
      ),
    );
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('work-detail-poster-play')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
    await _until(
      tester,
      () => find.textContaining('暂无可播线路').evaluate().isNotEmpty,
    );
    expect(find.textContaining('暂无可播线路'), findsOneWidget);
    // 全灭不是死局：海报播放键还在，用户能直接再点重试。
    expect(
      find.byKey(const ValueKey('work-detail-poster-play')),
      findsOneWidget,
    );
    final callsBefore = probe.calls;
    await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
    await _until(tester, () => probe.calls > callsBefore);
    await _until(
      tester,
      () => find.textContaining('暂无可播线路').evaluate().isNotEmpty,
    );
    expect(find.textContaining('暂无可播线路'), findsOneWidget);
  });

  testWidgets('片库内联播放器取流全灭：错误浮层留屏、点重试重新取流', (
    tester,
  ) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FilmInlinePlayer(
            seriesId: 'film-exhaust-1',
            title: '全灭样本',
            coverUrl: '',
            episodes: [
              Chapter(itemId: 'ep-1', title: '正片', volumeName: ''),
            ],
            episodeIndex: 0,
            contentLoader: (itemId, tab) async {
              loads++;
              throw Exception('test-no-stream');
            },
            playerFactory: () => ControlledNativePlayer(),
          ),
        ),
      ),
    );
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('film-inline-play')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('film-inline-play')));
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('film-inline-retry')).evaluate().isNotEmpty,
    );
    // 落点钉死：播放器本体还在钉顶区、错误浮层与重试钮在屏上。
    expect(find.byKey(const ValueKey('film-inline-player')), findsOneWidget);
    expect(find.byKey(const ValueKey('film-inline-retry')), findsOneWidget);
    expect(loads, greaterThanOrEqualTo(1));
    final loadsBefore = loads;
    await tester.tap(find.byKey(const ValueKey('film-inline-retry')));
    await _until(tester, () => loads > loadsBefore);
    expect(loads, greaterThan(loadsBefore));
  });

  testWidgets('片库 JavDB 自动播全灭：逐行试完即止、候选行还在、手点照常起播', (
    tester,
  ) async {
    CrossSiteProvider provider(String id, String name, String siteId) =>
        CrossSiteProvider(id: id, name: name, siteIds: [siteId], lazy: false);
    final probe = _ScriptedProbe({
      'avdb': () async =>
          _found(provider('avdb', 'AVDB', 'seed_avdb'), 'seed_avdb', 'AVDB版'),
      'javmenu': () async => _found(
        provider('javmenu', 'JavMenu', 'seed_javmenu'),
        'seed_javmenu',
        'JavMenu版',
      ),
    });
    final autoCalls = <String>[];
    final manualCalls = <String>[];
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: JavdbDetailSections(
              code: 'FPRE-249',
              client: JavdbApiClient(
                fetch: (url) async {
                  if (url.contains('api/v2/search')) {
                    return jsonEncode({
                      'success': 1,
                      'data': {
                        'movies': [
                          {
                            'id': 'wKm94b',
                            'number': 'FPRE-249',
                            'title': 'FPRE-249 样本',
                          },
                        ],
                      },
                    });
                  }
                  return jsonEncode({'success': 1, 'data': null});
                },
              ),
              repository: _FakeRepository(),
              probeService: probe,
              reserveEnabled: true,
              onAutoPlayLine: (version, line) async {
                autoCalls.add(version.label);
                return false; // 每行都起播失败：自动播链必须全灭收场。
              },
              onPlayLine: (version, line) async {
                manualCalls.add(version.label);
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await _until(tester, () => find.text('在线播放').evaluate().isNotEmpty);
    await tester.tap(find.text('在线播放'));
    await tester.pump();
    // 两行 found 都被自动播试过且全败，链收账（不再有第三次）。
    await _until(tester, () => autoCalls.length >= 2);
    await _untilStable(tester, () => autoCalls.length);
    expect(autoCalls, ['AVDB版', 'JavMenu版']);
    // 落点钉死：候选行没有被摘、组件没崩、全灭不锁死手动路。
    expect(
      find.byKey(const ValueKey('javdb-provider-javmenu')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('javdb-provider-javmenu')),
        matching: find.byKey(const ValueKey('javdb-line-chip-线路1-0')),
      ),
    );
    await _until(tester, () => manualCalls.isNotEmpty);
    expect(manualCalls, ['JavMenu版']);
  });
}
