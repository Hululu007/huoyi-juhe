// 瘦身库详情页补全测试（2026-11-29 瘦身批）：瘦身库作品没
// 有简介字段——详情页本地 detail 回空简介时：
//  1) JavDB 补全链取到简介（v4 详情 summary）→ 简介区出；
//  2) JavDB 也取不到 → 简介区整块不出（不编造、不露空壳）。
// 另验库内剧照（videos.stills）经桥 detail 播种后剧照区出。
//
// 兜底走真桥＋真瘦身夹具文件（FFI 打开），JavDB 走注入假
// 取数；页面装配与 actress_drive_race_test 同款假件。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_still_capture.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart' show CloudDirectLink;
import 'package:fqapp/cloud_drive/drive_code_play.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;
import 'support/controlled_player.dart';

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

class _EmptyCapturer implements ActressStillCapturer {
  @override
  Future<List<Uint8List>> captureFrames({
    required String url,
    Map<String, String> headers = const {},
    int count = 5,
  }) async => const [];
}

Future<String> _fetchDead(String url, Map<String, String> headers) async =>
    throw StateError('no network in test');

Future<FeedProbeResponse> _probeOk(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  return FeedProbeResponse(
    statusCode: 200,
    headers: const {},
    headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
  );
}

/// JavDB 假取数（有简介）：搜索精确命中、v4 详情带 summary。
Future<String> _javdbWithSummary(String url) async {
  if (url.contains('api/v4/movies/')) {
    return jsonEncode({
      'success': true,
      'data': {
        'movie': {
          'id': 'm1',
          'number': 'ABC-001',
          'title': '作品一',
          'summary': '联网补回来的简介。',
          'preview_images': <Object?>[],
        },
      },
    });
  }
  if (url.contains('/magnets')) {
    return jsonEncode({
      'success': true,
      'data': {'magnets': <Object?>[]},
    });
  }
  if (url.contains('/reviews')) {
    return jsonEncode({
      'success': true,
      'data': {'reviews': <Object?>[]},
    });
  }
  return jsonEncode({
    'success': true,
    'data': {
      'movies': [
        {
          'id': 'm1',
          'number': 'ABC-001',
          'title': '作品一',
          'cover_url': 'https://img.test/poster.jpg',
        },
      ],
    },
  });
}

/// JavDB 假取数（取不到）：搜索无命中，补充链回 null。
Future<String> _javdbEmpty(String url) async {
  return jsonEncode({
    'success': true,
    'data': {'movies': <Object?>[]},
  });
}

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 60,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late LocalStore store;
  late Directory dir;
  late Directory cacheDir;
  late String slimDbPath;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('slim_detail_');
    final file = File(path.join(dir.path, 'slim.db'));
    final db = await FfiDatabase.open(file.path);
    for (final ddl in [
      'CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT)',
      'CREATE TABLE actresses (cate_id TEXT, name TEXT, avatar TEXT, sex TEXT, PRIMARY KEY (cate_id)) WITHOUT ROWID',
      'CREATE TABLE videos (vod_id TEXT, title TEXT, pic_url TEXT, category TEXT, tags TEXT, stills TEXT, PRIMARY KEY (vod_id)) WITHOUT ROWID',
      'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id)) WITHOUT ROWID',
      'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url)) WITHOUT ROWID',
      'CREATE TABLE tags (tag_name TEXT, PRIMARY KEY (tag_name)) WITHOUT ROWID',
    ]) {
      await db.execute(ddl);
    }
    await db.insert('schema_meta', {
      'key': 'format',
      'value': 'actress_library_slim',
    });
    await db.insert('schema_meta', {
      'key': 'library_version',
      'value': '20261129slim2',
    });
    await db.insert('actresses', {
      'cate_id': '001',
      'name': '演员甲',
      'avatar': 'https://img.test/a.jpg',
      'sex': 'female',
    });
    await db.insert('videos', {
      'vod_id': 'abc-001',
      'title': '作品一',
      'pic_url': 'https://img.test/abc-001.jpg',
      'category': '有码',
      'tags': '巨乳',
      'stills': 'https://img.test/s1.jpg|https://img.test/s2.jpg',
    });
    await db.insert('video_actress', {'vod_id': 'abc-001', 'cate_id': '001'});
    await db.insert('video_play_urls', {
      'vod_id': 'abc-001',
      'play_url': 'https://cdn.test/abc-001.m3u8',
      'play_from': '线路一',
    });
    await db.close();
    slimDbPath = file.path;
  });

  tearDownAll(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  setUp(() {
    store = LocalStore();
    cacheDir = Directory.systemTemp.createTempSync('slim_detail_cache_');
  });

  tearDown(() {
    store.dispose();
    if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
  });

  ActressWorkDetailPage page({required Future<String> Function(String) fetch}) {
    return ActressWorkDetailPage.local(
      vodId: 'abc-001',
      fallback: ActressLibraryDbFallback(
        pathResolver: () async => slimDbPath,
        opener: (p) async => (await FfiDatabase.open(p)).rawQuery,
      ),
      repository: _FakeRepository(),
      javdbClient: JavdbApiClient(fetch: fetch),
      onlineFetch: _fetchDead,
      stillCapturer: _EmptyCapturer(),
      stillCache: ActressStillCache(directoryOf: () async => cacheDir),
      probeFetch: _probeOk,
      drivePlayFinder: DriveCodePlayFinder(
        isLoggedIn: () async => false,
        search: (keyword) async => const [],
        directLink: (file) async =>
            const CloudDirectLink(url: 'https://x.test/none.m3u8'),
      ),
      pan115VipProbe: () async => null,
      playerFactory: () => ControlledNativePlayer(),
      playUrlPrep: (url, headers) async => url,
    );
  }

  void tallView(WidgetTester tester) {
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }

  testWidgets('瘦身本地无简介：JavDB 补到简介 → 简介区出、剧照播种出区',
      (tester) async {
    tallView(tester);
    await tester.pumpWidget(
      MaterialApp(home: page(fetch: _javdbWithSummary)),
    );
    await _until(
      tester,
      () => find.text('联网补回来的简介。').evaluate().isNotEmpty,
    );
    expect(find.text('联网补回来的简介。'), findsOneWidget);
    expect(find.text('简介'), findsOneWidget);
    // 库内剧照经桥 detail 播种：剧照区在（JavDB 没给剧照）。
    await _until(tester, () => find.text('剧照').evaluate().isNotEmpty);
    expect(find.text('剧照'), findsOneWidget);
  });

  testWidgets('瘦身本地无简介且 JavDB 取不到：简介区整块不出', (tester) async {
    tallView(tester);
    await tester.pumpWidget(MaterialApp(home: page(fetch: _javdbEmpty)));
    // 等本地详情与补充链都落定（标题与剧照区先出）。
    await _until(tester, () => find.text('作品一').evaluate().isNotEmpty);
    await _until(tester, () => find.text('剧照').evaluate().isNotEmpty);
    // 再多泵几轮让 JavDB 补充链跑完，简介区始终不出。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('简介'), findsNothing);
    expect(find.text('联网补回来的简介。'), findsNothing);
  });
}
