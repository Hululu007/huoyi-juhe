// 挂载作品详情统一验收（2026-12-05 挂载详情统一批）：
// 挂载作品不再有自有详情页——三个入口都落标准作品详情页
// ActressWorkDetailPage 的挂载形态：直接吃 MountedLibraryItem
// 的现成集列表起页，播放就在详情页内嵌播、不跳播放页；
// 自有页的独有能力（按需补全落覆盖层、死链探活＋跨站替换、
// 磁力集进库内磁力区、续播作用域）都在挂载形态里落位。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_category_works_page.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/actress/missav_categories.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/cloud_drive/magnet_play.dart';
import 'package:fqapp/pages/kernel_player_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_fixtures.dart';
import 'support/controlled_player.dart';

const _mountPath = '/fake/外来库.db';
const _mountName = '外来库';

class _FakeJavdb extends JavdbApiClient {
  _FakeJavdb({this.throwing = false});

  final bool throwing;
  int searchCalls = 0;

  @override
  Future<List<JavdbMovie>> searchMovies(String keyword, {int page = 1}) async {
    searchCalls++;
    if (throwing) throw StateError('接口挂了');
    return const [
      JavdbMovie(
        id: 'm1',
        number: 'ABC-123',
        title: '站点真标题',
        coverUrl: 'https://img.example/poster.jpg',
        releaseDate: '2024-01-02',
        score: '8.6',
      ),
    ];
  }

  @override
  Future<JavdbMovieExtra> movieExtra(String movieId) async {
    if (throwing) throw StateError('接口挂了');
    return const JavdbMovieExtra(
      score: '8.6',
      scoreCount: 123,
      extraInfo: [('制作商', '制作商甲')],
      actors: [
        JavdbActor(id: 'a1', name: '演员甲', avatarUrl: 'https://img.example/av.jpg'),
      ],
    );
  }

  @override
  Future<List<JavdbMagnet>> movieMagnets(String movieId) async =>
      const <JavdbMagnet>[];
}

/// 123AV 假取数（与标准页验收同形）：搜索回 1 张卡、详情页
/// 回内联 player JSON、/stream 回可播地址——跨站替换的赢家。
Future<String> _fakeAv123Fetch(String url, Map<String, String> headers) async {
  if (url.contains('/stream')) {
    return '{"media":{"stream":"https://cdn.test/abc-123.m3u8"}}';
  }
  if (url.contains('/cn/v/')) {
    return '<html><body>'
            '<h1>ABC-123 在线标题</h1>'
            '<script>' +
        r'''player(JSON.parse('[{\\u0022number\\u0022:1,\\u0022name\\u0022:\\u00221\\u0022,\\u0022url\\u0022:\\u0022https:\\\\\\/\\\\\\/embed.test\\\\\\/e\\\\\\/XYZ1\\u0022}]')''' +
        '</script></body></html>';
  }
  return '''
<div class="card">
  <a class="card__cover" href="/cn/v/abc-123"><img class="card__img" data-src="https://img.test/p1.jpg" alt=""></a>
  <div class="card__title">ABC-123 在线标题</div>
</div>
''';
}

/// 探活：dead.m3u8 回 404，其余回带 #EXTM3U 的 200。
Future<FeedProbeResponse> _probe(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  if (url.contains('dead')) {
    return const FeedProbeResponse(statusCode: 404, headers: {}, headBytes: []);
  }
  return FeedProbeResponse(
    statusCode: 200,
    headers: const {},
    headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
  );
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 60,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  fail('等待超时');
}

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 300)),
  );
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late MountedOverlayStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('mounted_detail_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => tempDir.path,
        );
    store = MountedOverlayStore(directoryResolver: () async => tempDir);
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ActressWorkDetailPage page({
    required MountedLibraryItem item,
    JavdbApiClient? javdb,
    ControlledNativePlayer? player,
    Future<String> Function(String, Map<String, String>)? onlineFetch,
    MagnetPlayWaiter? magnetPlay,
  }) {
    return ActressWorkDetailPage.mounted(
      item: item,
      mountPath: _mountPath,
      mountName: _mountName,
      fallback: ActressLibraryDbFallback(pathResolver: () async => null),
      repository: FixtureRepository(),
      javdbClient: javdb,
      onlineFetch: onlineFetch,
      probeFetch: _probe,
      magnetPlay: magnetPlay,
      playerFactory: () => player ?? ControlledNativePlayer(),
      playUrlPrep: (url, headers) async => url,
      mountedOverlayStore: store,
      mountedCodeMetaLoader:
          ({required dramaId, required title, required sourceId}) async => null,
      mountedStillsLoader: ({required code, client}) async => const [],
    );
  }

  testWidgets('坏标题空封面：进页补全、自带死链被跨站替换接管并落盘', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:7',
      title: 'magnet-1663f760dd9abc1234',
      cover: '',
      category: '有码',
      rawPlay: 'https://cdn.example/dead.m3u8',
      code: 'ABC-123',
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: page(
          item: item,
          javdb: _FakeJavdb(),
          player: player,
          onlineFetch: _fakeAv123Fetch,
        ),
      ),
    );

    // 补全：真标题/演员/日期/评分都补上（标准页信息卡口径）。
    await _until(tester, () => find.text('站点真标题').evaluate().isNotEmpty);
    await _until(
      tester,
      () => find.byKey(const ValueKey('work-detail-cast-演员甲')).evaluate().isNotEmpty,
    );
    expect(find.text('2024-01-02'), findsWidgets);
    expect(find.textContaining('123 人评分'), findsWidgets);

    // 自带链接探活不过 → 在线 123AV 线赢下竞速，页内起播
    // （播放器 create 的就是替换地址），全程不跳播放页。
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.test/abc-123.m3u8'),
    );
    expect(find.byType(KernelPlayerPage), findsNothing);
    player.emitFirstFrame();
    player.emitPosition(const Duration(seconds: 3));
    await _settle(tester);

    // 真出画后替换地址落进覆盖层（单集作品）：标题/封面/
    // 集表/评分都落盘，下次进页直接用。
    final overlay = await tester.runAsync(() => store.read(_mountPath, 'id:7'));
    expect(overlay, isNotNull);
    expect(overlay!.title, '站点真标题');
    expect(overlay.cover, 'https://img.example/poster.jpg');
    expect(overlay.playEpisodes, hasLength(1));
    expect(overlay.playEpisodes!.single.url, 'https://cdn.test/abc-123.m3u8');
    expect(overlay.scoreText, contains('8.6'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('覆盖层已修好：坏原值不再重取、直接用替换地址页内起播', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(
      () => store.write(
        _mountPath,
        'id:7',
        const MountedRowOverlay(
          title: '站点真标题',
          cover: 'https://img.example/poster.jpg',
          playEpisodes: [
            MountedPlayEpisode(
              name: '正片',
              url: 'https://cdn.test/abc-123.m3u8',
            ),
          ],
          settled: {'date', 'score', 'tags', 'stills', 'extra', 'cast'},
        ),
      ),
    );
    const item = MountedLibraryItem(
      rowKey: 'id:7',
      title: 'magnet-1663f760dd9abc1234',
      cover: '',
      category: '有码',
      rawPlay: 'https://cdn.example/dead.m3u8',
      code: 'ABC-123',
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      MaterialApp(
        // JavDB 全挂也不影响：修好的值以覆盖层为准。
        home: page(item: item, javdb: _FakeJavdb(throwing: true), player: player),
      ),
    );
    await _until(tester, () => find.text('站点真标题').evaluate().isNotEmpty);
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.test/abc-123.m3u8'),
    );
    expect(find.byType(KernelPlayerPage), findsNothing);
    // 覆盖层没被改坏：集表仍是替换地址。
    final overlay = await tester.runAsync(() => store.read(_mountPath, 'id:7'));
    expect(overlay!.playEpisodes!.single.url, 'https://cdn.test/abc-123.m3u8');
    expect(tester.takeException(), isNull);
  });

  testWidgets('无番号：按标题命中补演员评分、自带活链页内起播', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:9',
      title: '站点真标题',
      cover: 'https://img.example/ok.jpg',
      category: '有码',
      rawPlay: 'https://cdn.example/ok.m3u8',
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      MaterialApp(home: page(item: item, javdb: _FakeJavdb(), player: player)),
    );
    await _until(
      tester,
      () => find.byKey(const ValueKey('work-detail-cast-演员甲')).evaluate().isNotEmpty,
    );
    expect(find.textContaining('123 人评分'), findsWidgets);
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.example/ok.m3u8'),
    );
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('补全全失败：页面照常用原值、自带活链页内起播不崩', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:11',
      title: '普通标题作品',
      cover: 'https://img.example/ok.jpg',
      category: '有码',
      rawPlay: 'https://cdn.example/ok.m3u8',
      code: 'ABC-123',
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(
      MaterialApp(
        home: page(item: item, javdb: _FakeJavdb(throwing: true), player: player),
      ),
    );
    await _until(tester, () => find.text('普通标题作品').evaluate().isNotEmpty);
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.example/ok.m3u8'),
    );
    expect(find.byKey(const ValueKey('work-detail-cast-演员甲')), findsNothing);
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('多集：选集区点第 2 集页内换集起播、不跳页', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:21',
      title: '连续剧作品',
      cover: 'https://img.example/ok.jpg',
      category: '剧集',
      rawPlay:
          '第1集\$https://cdn.example/ep1.m3u8#第2集\$https://cdn.example/ep2.m3u8',
    );
    final player = ControlledNativePlayer();
    await tester.pumpWidget(MaterialApp(home: page(item: item, player: player)));
    // 进页自动起播第 1 集（页内）。
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.example/ep1.m3u8'),
    );
    expect(find.byKey(const ValueKey('mounted-episode-1')), findsOneWidget);
    // 点第 2 集：页内换集重新起播，还是同一个详情页。
    await tester.tap(find.byKey(const ValueKey('mounted-episode-1')));
    await _until(
      tester,
      () => player.calls.any((c) => c == 'create:https://cdn.example/ep2.m3u8'),
    );
    expect(find.byType(ActressWorkDetailPage), findsOneWidget);
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('磁力集：进标准页库内磁力区、点按给中文反馈不崩', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:31',
      title: '磁力作品',
      cover: 'https://img.example/ok.jpg',
      category: '有码',
      rawPlay: 'magnet:?xt=urn:btih:ABCDEF0123456789ABCDEF0123456789ABCDEF01',
      code: 'ABC-123',
    );
    // 注入未登录的磁力等待器（页面磁力缝）：点按后等待链
    // 回未登录，页面给页内中文登录引导。
    final notLoggedInWaiter = MagnetPlayWaiter(
      isLoggedIn: () async => false,
      findInDrive: (_) async => null,
      wasSubmitted: (_) async => false,
      markSubmitted: (_) async {},
      taskExists: (_, _) async => false,
      submit: (_) async => throw StateError('未登录不应提交'),
      listTasks: () async => const [],
    );
    await tester.pumpWidget(
      MaterialApp(home: page(item: item, magnetPlay: notLoggedInWaiter)),
    );
    await _until(
      tester,
      () => find.byKey(const ValueKey('work-detail-db-magnets')).evaluate().isNotEmpty,
    );
    await tester.ensureVisible(find.byKey(const ValueKey('work-detail-db-magnet-0')));
    await tester.tap(find.byKey(const ValueKey('work-detail-db-magnet-0')));
    // 走 115 等待链：测试环境未登录 → 页内弹中文登录引导
    // （不崩、不跳播放页、原因上屏）。
    await _until(tester, () => find.text('未登录 115 网盘').evaluate().isNotEmpty);
    expect(find.text('未登录 115 网盘'), findsOneWidget);
    expect(find.byType(KernelPlayerPage), findsNothing);
    await tester.tap(find.text('取消'));
    await _settle(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('入口三（分类作品页）：挂载条目点卡落标准详情页', (tester) async {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const item = MountedLibraryItem(
      rowKey: 'id:41',
      title: '分类页挂载作品',
      cover: 'https://img.example/ok.jpg',
      category: '有码',
      rawPlay: 'https://cdn.example/ok.m3u8',
      code: 'ABC-123',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: ActressCategoryWorksPage(
          category: const MissavCategory('chinese-subtitle', '中文字幕'),
          repository: FixtureRepository(),
          store: LocalStore(),
          database: MemoryActressDatabase(),
          localLoader: (category, actress) async => const [],
          mountedLoader: (category, actress) async => const [
            CategoryWorkItem(
              title: '分类页挂载作品',
              cover: 'https://img.example/ok.jpg',
              code: 'ABC-123',
              sourceLabel: '挂载库 · 外来库',
              mountedItem: item,
              mountPath: _mountPath,
              mountName: _mountName,
            ),
          ],
          onlineLoader: (category, page) async => const [],
        ),
      ),
    );
    await _until(tester, () => find.text('分类页挂载作品').evaluate().isNotEmpty);
    await tester.tap(find.text('分类页挂载作品'));
    await _until(
      tester,
      () => find.byType(ActressWorkDetailPage).evaluate().isNotEmpty,
    );
    expect(find.byType(ActressWorkDetailPage), findsOneWidget);
    expect(find.byType(KernelPlayerPage), findsNothing);
    expect(tester.takeException(), isNull);

    // 排掉详情页竞速门的待触发定时器（测试框架查待触发
    // 定时器）：退回上一页并推进假时钟过竞速门+后补窗。
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump(const Duration(seconds: 90));
    await tester.pump();
  });
}
