// 挂载库详情页（2026-11-29 定版＋21:02/21:05 两令）验收：
// 1. 四样之外从站点补：夹具 db 行故意带「假简介」性质的
//    多余信息也没用（读取器不取、页面无从显示）；演员/日
//    期/评分/标签/剧照由站点夹具链填上。
// 2. 只补坏的：标题是哈希串→被站点标题替换；封面为空→
//    被站点海报替换；好的标题/封面不重抓（站点链不为它们
//    被调）。
// 3. 修过不再重取：覆盖层命中后第二次打开，站点夹具链调
//    用数不涨；播放集用替换后的链接。
// 4. 播放链接探活判死→按番号走替换链取现行链接续播，
//    替换写进覆盖层。
// 5. 无番号按标题命中填充；补全全失败时页面只缺信息不
//    报错、播放照常。
// 6. 磁力集走磁力启动器：两路都不通时给中文提示不崩。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_magnet_enrich.dart';
import 'package:fqapp/actress/actress_play.dart';
import 'package:fqapp/actress/javdb_api.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_library_detail_page.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';

import 'actress_fixtures.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeJavdb extends JavdbApiClient {
  _FakeJavdb({this.movies = const [], this.extra, this.throwing = false});

  final List<JavdbMovie> movies;
  final JavdbMovieExtra? extra;
  final bool throwing;
  var searchCalls = 0;
  var extraCalls = 0;
  final List<String> queries = [];

  @override
  Future<List<JavdbMovie>> searchMovies(String query, {int page = 1}) async {
    searchCalls++;
    queries.add(query);
    if (throwing) throw StateError('网络失败（夹具）');
    return movies;
  }

  @override
  Future<JavdbMovieExtra> movieExtra(String movieId) async {
    extraCalls++;
    if (throwing) throw StateError('网络失败（夹具）');
    return extra ?? const JavdbMovieExtra();
  }
}

const _movie = JavdbMovie(
  id: 'm1',
  number: 'ABC-123',
  title: '站点真标题',
  coverUrl: 'https://c0.jdbstatic.com/covers/abc.jpg',
  releaseDate: '2024-01-02',
  previewImages: ['https://c0.jdbstatic.com/stills/p1.jpg'],
);

const _extra = JavdbMovieExtra(
  actors: [
    JavdbActor(
      id: 'a1',
      name: '演员甲',
      avatarUrl: 'https://c0.jdbstatic.com/avatars/a1.jpg',
    ),
  ],
  score: '8.6',
  scoreCount: 123,
  tags: ['标签一', '标签二'],
  poster: 'https://c0.jdbstatic.com/posters/abc.jpg',
  stills: ['https://c0.jdbstatic.com/stills/s1.jpg'],
  extraInfo: [('制作商', '厂商甲')],
);

Future<LocalStore> _makeStore() async {
  SharedPreferences.setMockInitialValues({});
  final store = LocalStore();
  addTearDown(store.dispose);
  return store;
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 30));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync();
    addTearDown(() => temp.deleteSync(recursive: true));
    // 头像/图片组件的缓存层要 documents 目录：给 path_provider
    // 打桩到临时目录（不打桩会在测试区里挂住）。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => temp.path,
        );
  });

  MountedOverlayStore overlayStore() =>
      MountedOverlayStore(directoryResolver: () async => temp);

  late LocalStore _syncStore;

  setUp(() async {
    _syncStore = await _makeStore();
  });

  Widget page({
    required MountedLibraryItem item,
    required _FakeJavdb client,
    MountedPlayProbe? playProbe,
    MountedReplacementProbe? replacementProbe,
    void Function(DramaDetail, int)? onPlay,
    MagnetLineLauncher? magnetLauncher,
    MountedOverlayStore? store,
  }) {
    return MaterialApp(
      home: MountedLibraryDetailPage(
        mountPath: '/mnt/test.db',
        mountName: '测试库.db',
        item: item,
        repository: FixtureRepository(),
        store: _syncStore,
        overlayStore: store ?? overlayStore(),
        javdbClientFactory: () => client,
        codeMetaLoader: ({required dramaId, required title, required sourceId}) async =>
            null,
        stillsLoader: ({required code, client}) async => const [],
        playProbe: playProbe ?? (_) async => true,
        replacementProbe: replacementProbe,
        magnetLauncher: magnetLauncher,
        onPlay: onPlay ?? (_, _) {},
      ),
    );
  }

  testWidgets('哈希标题＋空封面：站点标题/海报替换、详情由站点链填、坏链换新链续播', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _FakeJavdb(movies: const [_movie], extra: _extra);
    DramaDetail? played;
    var playedIndex = -1;
    var replacementCalls = 0;
    const item = MountedLibraryItem(
      rowKey: 'id:1',
      title: 'magnet-1663f760dd9abc1234',
      cover: '',
      category: '有码',
      rawPlay: 'https://cdn.example/dead.m3u8',
      code: 'ABC-123',
    );
    await tester.pumpWidget(
      page(
        item: item,
        client: client,
        store: overlayStore(),
        playProbe: (_) async => false,
        replacementProbe: (code) async {
          replacementCalls++;
          expect(code, 'ABC-123');
          return [
            ActressPlayCandidate(
              detail: DramaDetail(
                Drama(
                  id: 'https://site.example/abc-123',
                  source: 'avdb',
                  title: '站点真标题',
                ),
                [
                  Episode({
                    'id': 'https://cdn.example/new.m3u8',
                    'title': '正片',
                    'direct': true,
                  }, 1),
                ],
              ),
              episodeIndex: 0,
              probeMs: 120,
            ),
          ];
        },
        onPlay: (detail, index) {
          played = detail;
          playedIndex = index;
        },
      ),
    );
    await _settle(tester);
    // 标题被替换、详情字段来自站点链（db 行里没有这些）。
    expect(find.text('站点真标题'), findsWidgets);
    expect(find.text('演员甲'), findsOneWidget);
    expect(find.textContaining('2024-01-02'), findsOneWidget);
    expect(find.textContaining('评分 8.6'), findsOneWidget);
    expect(find.text('标签一'), findsOneWidget);
    expect(find.textContaining('厂商甲'), findsOneWidget);
    expect(find.text('假简介'), findsNothing);
    expect(tester.takeException(), isNull);

    // 点播：原链探活判死 → 替换链按番号取新链续播。
    await tester.tap(find.byKey(const ValueKey('mounted-episode-0')));
    await _settle(tester);
    expect(replacementCalls, 1);
    expect(played, isNotNull);
    expect(played!.episodes.single.id, 'https://cdn.example/new.m3u8');
    expect(playedIndex, 0);

    // 替换与补全都写进了覆盖层（真实文件读要在 runAsync 里做，
    // 假时钟区里直接 await 会死锁）。
    final saved = await tester.runAsync(
      () => overlayStore().read('/mnt/test.db', 'id:1'),
    );
    expect(saved, isNotNull);
    expect(saved!.title, '站点真标题');
    expect(saved.cover, 'https://c0.jdbstatic.com/posters/abc.jpg');
    expect(saved.playEpisodes!.single.url, 'https://cdn.example/new.m3u8');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('修过不再重取：第二次打开站点链调用数不涨、播替换链接', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = overlayStore();
    await tester.runAsync(
      () => store.write(
        '/mnt/test.db',
        'id:1',
        const MountedRowOverlay(
        title: '站点真标题',
        cover: 'https://c0.jdbstatic.com/posters/abc.jpg',
        code: 'ABC-123',
        cast: [(name: '演员甲', avatar: '')],
        dateText: '2024-01-02',
        scoreText: '评分 8.6',
        tags: ['标签一'],
        stills: ['https://c0.jdbstatic.com/stills/s1.jpg'],
        extraInfo: [('制作商', '厂商甲')],
        settled: {'cast', 'date', 'score', 'tags', 'stills', 'extra'},
        playEpisodes: [
          MountedPlayEpisode(name: '正片', url: 'https://cdn.example/new.m3u8'),
        ],
        ),
      ),
    );
    final client = _FakeJavdb(movies: const [_movie], extra: _extra);
    DramaDetail? played;
    const item = MountedLibraryItem(
      rowKey: 'id:1',
      title: 'magnet-1663f760dd9abc1234',
      cover: '',
      category: '有码',
      rawPlay: 'https://cdn.example/dead.m3u8',
      code: 'ABC-123',
    );
    await tester.pumpWidget(
      page(
        item: item,
        client: client,
        store: store,
        playProbe: (_) async => true,
        onPlay: (detail, _) => played = detail,
      ),
    );
    await _settle(tester);
    expect(find.text('站点真标题'), findsWidgets);
    expect(client.searchCalls, 0);
    expect(client.extraCalls, 0);
    await tester.tap(find.byKey(const ValueKey('mounted-episode-0')));
    await _settle(tester);
    expect(played, isNotNull);
    expect(played!.episodes.single.id, 'https://cdn.example/new.m3u8');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('无番号按标题命中：详情由标题链填上', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _FakeJavdb(
      movies: const [
        JavdbMovie(id: 'm9', number: 'XYZ-999', title: '某部作品的完整标题'),
      ],
      extra: _extra,
    );
    const item = MountedLibraryItem(
      rowKey: 'id:5',
      title: '某部作品的完整标题',
      cover: 'https://img.example/ok.jpg',
      category: '剧情',
      rawPlay: 'https://cdn.example/ok.m3u8',
    );
    await tester.pumpWidget(page(item: item, client: client));
    await _settle(tester);
    expect(client.queries, contains('某部作品的完整标题'));
    expect(find.text('演员甲'), findsOneWidget);
    expect(find.textContaining('评分 8.6'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('补全全失败：只缺信息不报错、原链照常播', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _FakeJavdb(throwing: true);
    DramaDetail? played;
    const item = MountedLibraryItem(
      rowKey: 'id:7',
      title: '普通作品标题',
      cover: 'https://img.example/ok.jpg',
      category: '剧情',
      rawPlay: 'https://cdn.example/ok.m3u8',
      code: 'ABC-123',
    );
    await tester.pumpWidget(
      page(
        item: item,
        client: client,
        playProbe: (_) async => true,
        onPlay: (detail, _) => played = detail,
      ),
    );
    await _settle(tester);
    expect(find.text('普通作品标题'), findsOneWidget);
    expect(find.text('演员甲'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('mounted-episode-0')));
    await _settle(tester);
    expect(played, isNotNull);
    expect(played!.episodes.single.id, 'https://cdn.example/ok.m3u8');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('磁力集：115 网关没接上时给中文提示不崩', (tester) async {
    tester.view.physicalSize = const Size(390, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final client = _FakeJavdb();
    // 凡人口径（裁决 #8）：磁力只走 115 网关一路，没有
    // P2P 引擎路；网关没接上（null）即回中文失败。
    final launcher = MagnetLineLauncher(gateway: null);
    const item = MountedLibraryItem(
      rowKey: 'id:8',
      title: '磁力作品',
      cover: '',
      category: '磁力',
      rawPlay: 'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
      code: 'ABC-123',
    );
    await tester.pumpWidget(
      page(item: item, client: client, magnetLauncher: launcher),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('mounted-episode-0')));
    await _settle(tester);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
