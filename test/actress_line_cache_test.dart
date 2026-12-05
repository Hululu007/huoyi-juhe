// 线路缓存（2026-11-29 对齐火蚁移植）测试：
// - 缓存本体：多源存/取/同源覆盖/最近成功排首/删线/两道
//   封顶/番号归一/坏数据吞错——内存后端＋假时钟，不碰真盘。
// - 详情页衔接：搜线真播成才落缓存、搜到没播成不落、缓
//   存命中免搜起播、缓存死线播死删缓存回落重搜覆盖、数
//   据库线路优先且不误存。全注入假件，不碰真库真网。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_line_cache.dart';
import 'package:fqapp/actress/actress_still_capture.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart' show CloudDirectLink;
import 'package:fqapp/cloud_drive/drive_code_play.dart';
import 'package:fqapp/services/native_player.dart' show NativePlayer;
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

// ---------- 缓存本体 ----------

class _MemoryBackend {
  String? stored;
  int nowMs = 1000000;

  ActressLineCache cache() => ActressLineCache(
    read: () async => stored,
    write: (value) async => stored = value,
    clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs),
  );
}

CachedActressLine _line(String sourceId, String url) => CachedActressLine(
  sourceId: sourceId,
  sourceLabel: sourceId,
  url: url,
  savedAtMs: 0,
  lastSuccessAtMs: 0,
);

void _cacheUnitTests() {
  group('ActressLineCache 本体', () {
    test('多源各存一份，按最近成功倒序；同源覆盖刷新地址与时间', () async {
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess('SIGL-020', _line('dart-123av', 'https://a/1'));
      backend.nowMs += 1000;
      await cache.recordSuccess('SIGL-020', _line('py-missav', 'https://b/1'));
      var lines = await cache.linesFor('SIGL-020');
      expect(lines.map((l) => l.sourceId), ['py-missav', 'dart-123av']);
      // 同源再播成：地址覆盖、成功时间刷新、排回首位。
      backend.nowMs += 1000;
      await cache.recordSuccess('SIGL-020', _line('dart-123av', 'https://a/2'));
      lines = await cache.linesFor('sigl020');
      expect(lines.map((l) => l.sourceId), ['dart-123av', 'py-missav']);
      expect(lines.first.url, 'https://a/2');
      // 请求头原样带回。
      await cache.recordSuccess(
        'SIGL-020',
        const CachedActressLine(
          sourceId: 'xsite-s|v|0',
          sourceLabel: '跨站',
          url: 'https://c/1',
          headers: {'Referer': 'https://ref.test/'},
          savedAtMs: 0,
          lastSuccessAtMs: 0,
        ),
      );
      lines = await cache.linesFor('SIGL-020');
      expect(
        lines.firstWhere((l) => l.sourceId == 'xsite-s|v|0').headers,
        {'Referer': 'https://ref.test/'},
      );
    });

    test('番号归一：存读写法不同也命中同一部', () async {
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess('abc-00123', _line('dart-123av', 'https://a/1'));
      expect(await cache.linesFor('ABC00123'), hasLength(1));
      expect(await cache.linesFor('ABC-00123'), hasLength(1));
      expect(await cache.linesFor(''), isEmpty);
      expect(await cache.linesFor('XYZ-999'), isEmpty);
    });

    test('每作品 4 线封顶：第五家进来，最旧成功的那家被挤掉', () async {
      final backend = _MemoryBackend();
      final cache = backend.cache();
      for (var i = 0; i < 5; i++) {
        backend.nowMs += 1000;
        await cache.recordSuccess('CODE-1', _line('src-$i', 'https://a/$i'));
      }
      final lines = await cache.linesFor('CODE-1');
      expect(lines, hasLength(ActressLineCache.maxLinesPerWork));
      expect(lines.map((l) => l.sourceId), [
        'src-4',
        'src-3',
        'src-2',
        'src-1',
      ]);
    });

    test('200 作品封顶：按最近使用淘汰最久没动的', () async {
      final backend = _MemoryBackend();
      final cache = backend.cache();
      for (var i = 0; i <= ActressLineCache.maxWorks; i++) {
        backend.nowMs += 10;
        await cache.recordSuccess('W-${1000 + i}', _line('s', 'https://a/$i'));
      }
      // 第一部（最久没动）已被淘汰，最后一部在。
      expect(await cache.linesFor('W-1000'), isEmpty);
      expect(await cache.linesFor('W-1200'), hasLength(1));
    });

    test('删线只删该家；删空整部移出；删不存在的静默', () async {
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess('CODE-9', _line('a', 'https://a/1'));
      await cache.recordSuccess('CODE-9', _line('b', 'https://b/1'));
      await cache.removeLine('CODE-9', 'a');
      var lines = await cache.linesFor('CODE-9');
      expect(lines.map((l) => l.sourceId), ['b']);
      await cache.removeLine('CODE-9', 'b');
      expect(await cache.linesFor('CODE-9'), isEmpty);
      await cache.removeLine('CODE-9', 'b'); // 不存在：不抛。
    });

    test('坏数据/空后端：只当没有缓存，不抛', () async {
      final corrupt = ActressLineCache(
        read: () async => '{not json',
        write: (_) async {},
      );
      expect(await corrupt.linesFor('CODE-1'), isEmpty);
      final empty = ActressLineCache(read: () async => null, write: (_) async {});
      expect(await empty.linesFor('CODE-1'), isEmpty);
      await empty.recordSuccess('CODE-1', _line('a', 'https://a/1'));
      expect(await empty.linesFor('CODE-1'), isEmpty); // 写读分离后端：读仍空。
    });
  });
}

// ---------- 详情页衔接 ----------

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
      ];
    }
    if (sql.contains('content AS content')) {
      return [
        {'content': '简介。'},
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
      ];
    }
    if (sql.contains('SELECT tag_name AS name FROM video_tag')) {
      return [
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

/// 123AV 假取数（与既有详情页测试同款）：搜索回 1 卡、详情
/// 回内联 player、/stream 回 cdn.test 地址。
Future<String> _fakeAv123Fetch(String url, Map<String, String> headers) async {
  if (url.contains('/stream')) {
    return '{"media":{"stream":"https://cdn.test/sigl-020.m3u8"}}';
  }
  if (url.contains('/cn/v/')) {
    return '<html><body>'
        '<h1>SIGL-020 在线标题</h1>'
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

class _EmptyCapturer extends ActressStillCapturer {
  @override
  Future<List<Uint8List>> captureFrames({
    required String url,
    Map<String, String> headers = const {},
    int count = 5,
  }) async => const [];
}

DriveCodePlayFinder _deadDriveFinder() => DriveCodePlayFinder(
  isLoggedIn: () async => false,
  search: (keyword) async => const [],
  directLink: (file) async => const CloudDirectLink(url: 'https://x.test/none'),
);

FeedProbeFetch _probeOnly(String marker) {
  return (String url, Map<String, String> headers, Duration timeout) async {
    if (url.contains(marker)) {
      return FeedProbeResponse(
        statusCode: 200,
        headers: const {},
        headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
      );
    }
    return const FeedProbeResponse(statusCode: 404, headers: {}, headBytes: []);
  };
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 60,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void _pageTests() {
  group('详情页线路缓存衔接', () {
    late LocalStore store;
    late Directory cacheDir;

    setUp(() async {
      // 内嵌播放器起播会读播放偏好（SharedPreferences），测试
      // 环境无插件实现，先给空 mock（本仓既有惯例）。
      SharedPreferences.setMockInitialValues({});
      store = LocalStore();
      cacheDir = await Directory.systemTemp.createTemp('line_cache_test');
    });
    tearDown(() async {
      store.dispose();
      if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    });

    void tallView(WidgetTester tester) {
      tester.view.physicalSize = const Size(420, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    ActressWorkDetailPage byCodePage({
      required ActressLineCache lineCache,
      required ControlledNativePlayer player,
      required Future<String> Function(String, Map<String, String>) fetch,
      required FeedProbeFetch probeFetch,
      NativePlayer Function()? playerFactory,
    }) {
      return ActressWorkDetailPage.byCode(
        code: 'SIGL-020',
        title: 'SIGL-020',
        fallback: _fallback(_FakeDb()),
        repository: _FakeRepository(),
        onlineFetch: fetch,
        probeFetch: probeFetch,
        playerFactory: playerFactory ?? () => player,
        playUrlPrep: (url, headers) async => url,
        lineCache: lineCache,
        drivePlayFinder: _deadDriveFinder(),
        stillCapturer: _EmptyCapturer(),
        stillCache: ActressStillCache(directoryOf: () async => cacheDir),
      );
    }

    Future<void> openAndTapPlay(
      WidgetTester tester,
      Widget page,
      ControlledNativePlayer player,
    ) async {
      await tester.pumpWidget(MaterialApp(home: page));
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('work-detail-poster-play'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
      await _until(
        tester,
        () => player.calls.any((c) => c.startsWith('create:')),
      );
    }

    testWidgets('搜线真播成（出画＋进度过零）才落缓存', (tester) async {
      tallView(tester);
      final backend = _MemoryBackend();
      final cache = backend.cache();
      final player = ControlledNativePlayer();
      await openAndTapPlay(
        tester,
        byCodePage(
          lineCache: cache,
          player: player,
          fetch: _fakeAv123Fetch,
          probeFetch: _probeOnly('cdn.test'),
        ),
        player,
      );
      // 123AV 搜线赢家起播。
      expect(
        player.calls.where((c) => c.startsWith('create:')).last,
        contains('cdn.test'),
      );
      player.emitFirstFrame();
      player.emitPosition(const Duration(seconds: 3));
      await _until(tester, () => backend.stored != null);
      final lines = await cache.linesFor('SIGL-020');
      expect(lines, hasLength(1));
      // 移植版 123AV 源 id 是 av123（凡人基点作 123av）：
      // 缓存落盘的源 id 以现行源注册名为准。
      expect(lines.single.sourceId, 'dart-av123');
      expect(lines.single.url, contains('cdn.test'));
    });

    testWidgets('搜到并起播但进度恒零（没真出画）：不落缓存', (tester) async {
      tallView(tester);
      final backend = _MemoryBackend();
      final cache = backend.cache();
      final player = ControlledNativePlayer();
      await openAndTapPlay(
        tester,
        byCodePage(
          lineCache: cache,
          player: player,
          fetch: _fakeAv123Fetch,
          probeFetch: _probeOnly('cdn.test'),
        ),
        player,
      );
      player.emitFirstFrame();
      // 不发进度：等几轮，缓存必须保持空。
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      expect(await cache.linesFor('SIGL-020'), isEmpty);
    });

    testWidgets('缓存命中：搜线全挂也直连缓存地址起播（免搜）', (tester) async {
      tallView(tester);
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess(
        'SIGL-020',
        _line('dart-123av', 'https://cached.test/hit.m3u8'),
      );
      final player = ControlledNativePlayer();
      await openAndTapPlay(
        tester,
        byCodePage(
          lineCache: cache,
          player: player,
          // 在线取数全挂：没有缓存就只能「暂无可播线路」。
          fetch: (url, headers) async => throw StateError('net down'),
          probeFetch: _probeOnly('cached.test'),
        ),
        player,
      );
      expect(
        player.calls.where((c) => c.startsWith('create:')).last,
        contains('cached.test'),
      );
    });

    testWidgets('缓存死线播死：删该家缓存、回落重搜、新线播成覆盖', (tester) async {
      tallView(tester);
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess(
        'SIGL-020',
        _line('dart-123av', 'https://cached.test/dead.m3u8'),
      );
      // 换线会销毁旧内嵌播放器：工厂每次新建（与生产同形），
      // 断言跨全部实例看。
      final players = <ControlledNativePlayer>[];
      ControlledNativePlayer makePlayer() {
        final created = ControlledNativePlayer();
        players.add(created);
        return created;
      }

      Iterable<String> allCreates() => players.expand(
        (p) => p.calls.where((c) => c.startsWith('create:')),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: byCodePage(
            lineCache: cache,
            player: ControlledNativePlayer(),
            playerFactory: makePlayer,
            fetch: _fakeAv123Fetch,
            probeFetch: (url, headers, timeout) async {
              if (url.contains('cached.test') || url.contains('cdn.test')) {
                return FeedProbeResponse(
                  statusCode: 200,
                  headers: const {},
                  headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
                );
              }
              return const FeedProbeResponse(
                statusCode: 404,
                headers: {},
                headBytes: [],
              );
            },
          ),
        ),
      );
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('work-detail-poster-play'))
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
      await _until(tester, () => allCreates().isNotEmpty);
      // 先播的是缓存线。
      expect(allCreates().last, contains('cached.test'));
      // 没出画就报错 = 播死：删缓存并自动换到重搜到的线。
      players.first.errors.add('boom');
      await _until(
        tester,
        () => allCreates().any((c) => c.contains('cdn.test')),
      );
      expect(allCreates().last, contains('cdn.test'));
      players.last.emitPosition(const Duration(seconds: 2));
      var covered = false;
      for (var i = 0; i < 40 && !covered; i++) {
        final current = await cache.linesFor('SIGL-020');
        covered = current.any((l) => l.url.contains('cdn.test'));
        if (!covered) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
      }
      expect(covered, isTrue);
      final lines = await cache.linesFor('SIGL-020');
      expect(lines, hasLength(1));
      expect(lines.single.url, contains('cdn.test'));
    });

    testWidgets('数据库线路优先于缓存，且库线播成不误存', (tester) async {
      tallView(tester);
      final backend = _MemoryBackend();
      final cache = backend.cache();
      await cache.recordSuccess(
        'SIGL-020',
        _line('dart-123av', 'https://cached.test/hit.m3u8'),
      );
      final player = ControlledNativePlayer();
      await openAndTapPlay(
        tester,
        ActressWorkDetailPage.local(
          vodId: 'sigl-020',
          fallback: _fallback(_FakeDb()),
          repository: _FakeRepository(),
          javdbClient: JavdbApiClient(
            fetch: (url) async => throw StateError('no javdb'),
          ),
          probeFetch: (url, headers, timeout) async => FeedProbeResponse(
            statusCode: 200,
            headers: const {},
            headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
          ),
          playerFactory: () => player,
          playUrlPrep: (url, headers) async => url,
          lineCache: cache,
          drivePlayFinder: _deadDriveFinder(),
          stillCapturer: _EmptyCapturer(),
          stillCache: ActressStillCache(directoryOf: () async => cacheDir),
        ),
        player,
      );
      // 库线（女优库直达）胜出，不是缓存线。
      expect(
        player.calls.where((c) => c.startsWith('create:')).last,
        contains('hersav.me'),
      );
      player.emitPosition(const Duration(seconds: 5));
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump(const Duration(milliseconds: 30));
      }
      // 缓存原样：只有预置的那条搜线，没有库线被存进来。
      final lines = await cache.linesFor('SIGL-020');
      expect(lines, hasLength(1));
      // 移植版 123AV 源 id 是 av123（凡人基点作 123av）：
      // 缓存落盘的源 id 以现行源注册名为准。
      expect(lines.single.sourceId, 'dart-av123');
    });
  });
}

void main() {
  _cacheUnitTests();
  _pageTests();
}
