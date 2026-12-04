/// whos 一键爬取跑批测试：假取页器驱动分阶段爬取——切片
/// 全链（取页→断点账→并入累积库→.sql→现行导入路）、失败
/// 不落标记、断点续跑、取消、累积合并（同键同链跳过/异字
/// 段更新/新条追加）、保存路径校验。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/actress_sql_import.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';
import 'package:fqapp/services/unified_import.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;
import 'whos_crawl_fixtures.dart';

Future<Database> _ffiOpener(String p, {bool readOnly = false}) =>
    FfiDatabase.open(p);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory saveDir;

  setUp(() async {
    // 目录名带时间戳保证跨进程唯一：断点账就落在目录里，
    // 复用旧目录会把上一轮的账冒充成本轮已完成（实测踩过）。
    root = await Directory(
      '${Platform.environment['HOME']}/workspace/'
      'xiuxian_whos_oneclick_20261203/tmp_tests/'
      'run_${DateTime.now().microsecondsSinceEpoch}',
    ).create(recursive: true);
    saveDir = Directory(path.join(root.path, 'save'));
    await saveDir.create(recursive: true);
  });

  WhosCrawlStore storeFor(WhosCrawlSettings settings) =>
      WhosCrawlStore(Directory(path.join(root.path, '账', settings.scopeId)));

  WhosCrawlRunner runnerFor(
    WhosCrawlSettings settings,
    FakeWhosFetcher fetcher, {
    WhosCrawlStore? store,
    Directory? save,
    bool Function()? isCancelled,
  }) {
    return WhosCrawlRunner(
      settings: settings,
      saveDir: (save ?? saveDir).path,
      store: store ?? storeFor(settings),
      fetcher: fetcher.call,
      dbOpener: _ffiOpener,
    );
  }

  Future<ImportJobOutcome> runIt(
    WhosCrawlRunner runner, {
    bool Function()? isCancelled,
  }) => runner.run((_) {}, isCancelled ?? () => false);

  Future<int> dbCount(String dbPath, String sql) async {
    final db = await FfiDatabase.open(dbPath);
    try {
      final rows = await db.rawQuery(sql);
      return (rows.first['c'] as num).toInt();
    } finally {
      await db.close();
    }
  }

  String pic(String hash) => 'https://v.hersav.me/images/av/$hash.jpg';
  const h1 = '11111111111111111111111111111111';
  const h2 = '22222222222222222222222222222222';
  const h3 = '33333333333333333333333333333333';

  group('按分类切片全链', () {
    test('四面落库 + .sql + 现行导入路（.db/.sql 各导一次）', () async {
      final r = realVideoRecords;
      final fetcher = FakeWhosFetcher({
        'https://whos.tv/videos': videosPageHtml([
          videoCardHtml(code: r[0].code, title: r[0].title, pic: r[0].pic),
          videoCardHtml(code: r[1].code, title: r[1].title, pic: r[1].pic),
        ]),
        'https://whos.tv/videos/page-2': videosPageHtml([
          videoCardHtml(code: r[2].code, title: r[2].title, pic: r[2].pic),
          videoCardHtml(code: r[3].code, title: r[3].title, pic: r[3].pic),
        ]),
        for (final p in ['24h', '7d', '30d', 'total'])
          'https://whos.tv/ranking/video?period=$p': videosPageHtml([
            videoCardHtml(code: r[4].code, title: r[4].title, pic: r[4].pic),
          ]),
        'https://whos.tv/frames/type-clothes?dim=1': framesPageHtml(
          frames: [
            (
              id: '778899',
              img: 'https://f.hersav.me/frames/778899.jpg',
              time: 754,
              cap: 'SDAM-186 某个场景',
            ),
          ],
          tags: ['制服'],
        ),
        'https://whos.tv/topics/category/personal-topic': topicsPageHtml(
          topics: [
            (id: '101', title: '精选专题一', pic: 'https://v.hersav.me/t.jpg'),
          ],
        ),
        'https://whos.tv/topics/details/101': topicDetailHtml([r[5].code]),
      });
      const settings = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 2,
        rankingSubs: {'video'},
        frameDims: {'clothes'},
        topicCats: {'personal-topic'},
      );
      final outcome = await runIt(runnerFor(settings, fetcher));
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');

      final dbPath = path.join(saveDir.path, 'whos_library.db');
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM videos'), 4);
      expect(
        await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM whos_ranking'),
        4,
      );
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM whos_frames'), 1);
      expect(
        await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM whos_frame_tags'),
        1,
      );
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM whos_topics'), 1);
      expect(
        await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM whos_topic_videos'),
        1,
      );
      final metaDb = await FfiDatabase.open(dbPath);
      final meta = await readActressLibraryVersion(
        (sql) => metaDb.rawQuery(sql),
      );
      await metaDb.close();
      expect(meta.format, 'actress_library_slim');

      // 日志逐条真出（番号与成败可核）。
      expect(WhosCrawlLogBus.lines.value, contains('[影片库] 第 1 页 ✓ 2 条'));

      // .sql 是同一个库的另一种形态：嗅探认作女优库 SQL。
      final sqlPath = path.join(saveDir.path, 'whos_library.sql');
      expect(await File(sqlPath).exists(), isTrue);
      expect(
        await UnifiedImportSniffer.sniff(sqlPath),
        UnifiedImportKind.actressSql,
      );
      expect(
        await UnifiedImportSniffer.sniff(dbPath),
        UnifiedImportKind.actressDb,
      );

      // 现行导入路：.db 与 .sql 各导进一个新导入槽，计数同。
      for (final file in [dbPath, sqlPath]) {
        final slot = Directory(
          path.join(root.path, 'slot_${path.basename(file)}'),
        );
        await slot.create(recursive: true);
        final importedPath = path.join(slot.path, 'imported.db');
        final source = ActressDbSource(
          externalPath: () async => '',
          importedPath: () async => importedPath,
          isIOS: () => false,
        );
        final service = ActressDbImportService(
          source: source,
          dbValidator: (p) async {
            final db = await FfiDatabase.open(p);
            try {
              final rows = await db.rawQuery(
                'SELECT COUNT(*) AS c FROM videos',
              );
              return ActressDbValidation(
                ok: true,
                works: (rows.first['c'] as num).toInt(),
              );
            } finally {
              await db.close();
            }
          },
          dbVersionChecker: (p) async {
            final db = await FfiDatabase.open(p);
            try {
              return (
                info: await readActressLibraryVersion(
                  (sql) => db.rawQuery(sql),
                ),
                error: null,
              );
            } finally {
              await db.close();
            }
          },
          sqlImporter: ActressSqlImporter(
            executorFactory: (tempPath) async =>
                SqfliteImportExecutor(await FfiDatabase.open(tempPath)),
          ),
          magnetDbOpener: (p) => FfiDatabase.open(p),
        );
        final dispatch = UnifiedImportDispatch(
          source: source,
          importService: service,
          onLibraryChanged: () async {},
        );
        final result = await dispatch.run(
          path: file,
          sourceName: path.basename(file),
          deleteAfter: false,
          onProgress: (_) {},
          isCancelled: () => false,
        );
        expect(result.ok, isTrue, reason: result.error ?? '');
        expect(
          await dbCount(importedPath, 'SELECT COUNT(*) AS c FROM videos'),
          4,
        );
      }
    });
  });

  group('整站全量切片（详情+演员线）', () {
    test('详情补全落 tags/日期、演员映射落关联', () async {
      final r = realVideoRecords;
      final fetcher = FakeWhosFetcher({
        'https://whos.tv/videos': videosPageHtml([
          videoCardHtml(code: r[0].code, title: r[0].title, pic: r[0].pic),
          videoCardHtml(code: r[1].code, title: r[1].title, pic: r[1].pic),
        ]),
        'https://whos.tv/actresses': actressIndexPageHtml(
          entries: [
            (
              name: '星冬香',
              count: 12,
              pic: 'https://v.hersav.me/actress/avatar/a.jpg',
            ),
            (
              name: '今井夏目',
              count: 24,
              pic: 'https://v.hersav.me/actress/avatar/b.jpg',
            ),
          ],
          maxPage: 1,
        ),
        'https://whos.tv/actresses/${Uri.encodeComponent('星冬香')}':
            actressPageHtml(codes: [r[0].code]),
        'https://whos.tv/actresses/${Uri.encodeComponent('今井夏目')}':
            actressPageHtml(codes: [r[1].code, r[2].code]),
        'https://whos.tv/videos/${r[0].code}': detailPageHtml(
          code: r[0].code,
          title: '详情标题甲',
          date: '2024-01-02',
          tags: ['巨乳', '人妻'],
          pic: r[0].pic,
          m3u8: 'https://v.hersav.me/x/x.m3u8',
        ),
        'https://whos.tv/videos/${r[1].code}': detailPageHtml(
          code: r[1].code,
          title: '详情标题乙',
          date: '2023-03-04',
          tags: ['辣妈'],
          pic: r[1].pic,
          m3u8: 'https://v.hersav.me/y/y.m3u8',
        ),
      });
      const settings = WhosCrawlSettings(
        mode: WhosCrawlMode.full,
        videoPageLimit: 1,
        actressIndexPageLimit: 1,
        actressPageLimit: 1,
      );
      final outcome = await runIt(runnerFor(settings, fetcher));
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');
      final dbPath = path.join(saveDir.path, 'whos_library.db');
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM videos'), 2);
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM actresses'), 2);
      expect(
        await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM video_actress'),
        3,
      );
      final db = await FfiDatabase.open(dbPath);
      try {
        final detail = await db.rawQuery(
          'SELECT pubdate, year FROM whos_video_detail WHERE code = ?',
          [r[0].code],
        );
        expect(detail.single['pubdate'], '2024-01-02');
        expect(detail.single['year'], '2024');
        final video = await db.rawQuery(
          'SELECT tags, title FROM videos WHERE vod_id = ?',
          [whosVodId(r[0].code)],
        );
        expect(video.single['tags'], '巨乳|人妻');
        expect(video.single['title'], '详情标题甲');
        final extra = await db.rawQuery(
          'SELECT works FROM whos_actress_extra WHERE name = ?',
          ['星冬香'],
        );
        expect((extra.single['works'] as num).toInt(), 12);
      } finally {
        await db.close();
      }
    });
  });

  group('断点与失败', () {
    test('取页失败不落标记、下一轮只补缺页', () async {
      const settings = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        includeVideos: true,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
        videoPageLimit: 2,
      );
      final routes = {
        'https://whos.tv/videos': videosPageHtml([
          videoCardHtml(code: 'aaa-001', title: '甲', pic: pic(h1)),
        ]),
        'https://whos.tv/videos/page-2': videosPageHtml([
          videoCardHtml(code: 'bbb-002', title: '乙', pic: pic(h2)),
        ]),
      };
      final store = storeFor(settings);
      final failing = FakeWhosFetcher(
        routes,
        failUrls: {'https://whos.tv/videos/page-2'},
      );
      final first = await runIt(runnerFor(settings, failing, store: store));
      expect(first.ok, isTrue, reason: 'ERR=${first.error}');
      var records = await store.readAll('videos.jsonl');
      expect({for (final r in records) r['page']}, {1});

      final second = FakeWhosFetcher(routes);
      final outcome = await runIt(runnerFor(settings, second, store: store));
      expect(outcome.ok, isTrue);
      expect(second.callsTo('https://whos.tv/videos'), 0);
      expect(second.callsTo('https://whos.tv/videos/page-2'), 1);
      records = await store.readAll('videos.jsonl');
      expect({for (final r in records) r['page']}, {1, 2});
    });

    test('一页都取不到：中文翻墙线提示、不建库', () async {
      const settings = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 1,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
      );
      final outcome = await runIt(runnerFor(settings, FakeWhosFetcher({})));
      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('翻墙线'));
      expect(
        await File(path.join(saveDir.path, 'whos_library.db')).exists(),
        isFalse,
      );
    });

    test('取消：真停，已爬的先并入库', () async {
      var cancelled = false;
      var videoFetches = 0;
      Future<String> fetcher(String url, {required int minLength}) async {
        if (url.contains('/videos')) {
          videoFetches++;
          if (videoFetches >= 2) cancelled = true;
          final page = url.endsWith('videos')
              ? 1
              : int.parse(url.split('-').last);
          return videosPageHtml([
            videoCardHtml(
              code: 'can-${100 + page}',
              title: '第 $page 页作品',
              pic: pic(h1),
            ),
          ]);
        }
        return '';
      }

      const settings = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 5,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
      );
      final runner = WhosCrawlRunner(
        settings: settings,
        saveDir: saveDir.path,
        store: storeFor(settings),
        fetcher: fetcher,
        dbOpener: _ffiOpener,
      );
      final outcome = await runner.run((_) {}, () => cancelled);
      expect(outcome.ok, isTrue);
      expect(outcome.message, contains('已取消'));
      expect(videoFetches, lessThan(5));
      final records = await storeFor(settings).readAll('videos.jsonl');
      expect(records, isNotEmpty);
      expect(
        await dbCount(
          path.join(saveDir.path, 'whos_library.db'),
          'SELECT COUNT(*) AS c FROM videos',
        ),
        records.length,
      );
    });
  });

  group('累积库合并', () {
    test('按分类 A + 按女优 B：同键更新、新条追加、重跑不重复', () async {
      const settingsA = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 1,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
      );
      final fetcherA = FakeWhosFetcher({
        'https://whos.tv/videos': videosPageHtml([
          videoCardHtml(code: 'xxx-001', title: '标题X', pic: pic(h1)),
          videoCardHtml(code: 'yyy-002', title: '旧标题Y', pic: pic(h2)),
        ]),
      });
      final storeA = storeFor(settingsA);
      expect(
        (await runIt(runnerFor(settingsA, fetcherA, store: storeA))).ok,
        isTrue,
      );

      const settingsB = WhosCrawlSettings(
        mode: WhosCrawlMode.actress,
        actressName: '女优Z',
      );
      final fetcherB = FakeWhosFetcher({
        'https://whos.tv/actresses/${Uri.encodeComponent('女优Z')}':
            actressPageHtml(
              codes: ['yyy-002', 'zzz-003'],
              cards: [
                videoCardHtml(code: 'yyy-002', title: '新标题Y', pic: pic(h2)),
                videoCardHtml(code: 'zzz-003', title: '标题Z', pic: pic(h3)),
              ],
            ),
      });
      expect((await runIt(runnerFor(settingsB, fetcherB))).ok, isTrue);

      final dbPath = path.join(saveDir.path, 'whos_library.db');
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM videos'), 3);
      final db = await FfiDatabase.open(dbPath);
      try {
        final y = await db.rawQuery(
          'SELECT title FROM videos WHERE vod_id = ?',
          [whosVodId('yyy-002')],
        );
        expect(y.single['title'], '新标题Y');
        final links = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM video_actress',
        );
        expect((links.first['c'] as num).toInt(), 2);
      } finally {
        await db.close();
      }

      // 同设置重跑：账已齐、不再取页、库计数不变。
      final fetcherA2 = FakeWhosFetcher({});
      expect(
        (await runIt(runnerFor(settingsA, fetcherA2, store: storeA))).ok,
        isTrue,
      );
      expect(fetcherA2.callsTo('https://whos.tv/videos'), 0);
      expect(await dbCount(dbPath, 'SELECT COUNT(*) AS c FROM videos'), 3);

      // 保存文件夹里只有这一对库文件（无残件）。
      final names = saveDir
          .listSync()
          .map((e) => path.basename(e.path))
          .toSet();
      expect(names, {'whos_library.db', 'whos_library.sql'});
    });

    test('保存路径校验：不可写给中文原因', () async {
      final blocker = File(path.join(root.path, 'blocker'));
      await blocker.writeAsString('x');
      final problem = await validateWhosSaveDir(path.join(blocker.path, 'sub'));
      expect(problem, isNotNull);
      expect(problem, contains('不可写'));
      expect(await validateWhosSaveDir(saveDir.path), isNull);
    });
  });
}
