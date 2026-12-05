/// 苹果CMS 一键爬取跑批测试：假取页器驱动——探活→分类
/// →列表 2 页→详情播放线路→并入站点分区；分区不串账
/// （女优库主表恒空）、断点续跑、不认的站中文拒爬；线程
/// 与暂停与 whos 同成法（同设置、同 Completer 闸口）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/crawl_site.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/maccms_crawl_service.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

Future<Database> _ffiOpener(String p, {bool readOnly = false}) =>
    FfiDatabase.open(p);

class FakeMaccmsFetcher {
  FakeMaccmsFetcher(this.pages);

  final Map<String, String> pages;
  final List<String> calls = [];

  Future<String> call(String url) async {
    calls.add(url);
    return pages[url] ?? '';
  }
}

String listJson({
  List<Map<String, Object?>> classes = const [],
  List<Map<String, Object?>> items = const [],
  int pageCount = 1,
}) {
  return jsonEncode({
    'code': 1,
    'page': 1,
    'pagecount': pageCount,
    'total': items.length,
    'class': classes,
    'list': items,
  });
}

Map<String, Object?> itemJson(int id, String name) => {
  'vod_id': id,
  'vod_name': name,
  'type_id': 32,
  'type_name': '欧美剧',
  'vod_pic': 'https://img.example/$id.jpg',
  'vod_remarks': '完结',
  'vod_year': '2026',
  'vod_area': '美国',
  'vod_play_from': 'bfzym3u8',
};

/// 阻塞取页器（线程/暂停用例共用）：列表分页（第 2 页
/// 起）挂在各自的 Completer 上等测试放行（openAll 后不再
/// 挂）；探活/分类/第 1 页发现取页与详情直通。工人停没
/// 停、取没取新页全看 listCalls 与 active 计数。
class _GatedMaccmsFetcher {
  _GatedMaccmsFetcher(this.pages);

  final Map<String, String> pages;
  final List<String> calls = [];
  var active = 0;
  var maxActive = 0;
  var listCalls = 0;
  var openAll = false;
  final pending = <Completer<void>>[];

  static bool _isGatedListPage(String url) =>
      url.contains('ac=list&t=') && !url.endsWith('&pg=1');

  Future<String> call(String url) async {
    calls.add(url);
    if (_isGatedListPage(url)) {
      listCalls++;
      if (!openAll) {
        active++;
        if (active > maxActive) maxActive = active;
        final gate = Completer<void>();
        pending.add(gate);
        await gate.future;
        active--;
      }
    }
    return pages[url] ?? '';
  }

  void releaseOne() {
    if (pending.isNotEmpty) pending.removeAt(0).complete();
  }

  void releaseAll() {
    openAll = true;
    for (final gate in pending) {
      if (!gate.isCompleted) gate.complete();
    }
    pending.clear();
  }
}

String detailJson(int id, String name) {
  return jsonEncode({
    'code': 1,
    'list': [
      {
        ...itemJson(id, name),
        'vod_play_url':
            '第1集\$https://cdn.example/$id/1.m3u8'
            '#第2集\$https://cdn.example/$id/2.m3u8',
        'vod_blurb': '简介$id',
        'vod_actor': '演员$id',
        'vod_director': '导演$id',
      },
    ],
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late Directory saveDir;

  setUp(() async {
    root = await Directory(
      '${Platform.environment['HOME']}/workspace/'
      'xiuxian_crawl_sites_20261203/tmp_tests/'
      'run_${DateTime.now().microsecondsSinceEpoch}',
    ).create(recursive: true);
    saveDir = Directory(path.join(root.path, 'save'));
    await saveDir.create(recursive: true);
  });

  Future<int> dbCount(String sql, [List<Object?> args = const []]) async {
    final db = await FfiDatabase.open(
      path.join(saveDir.path, 'whos_library.db'),
    );
    try {
      final rows = await db.rawQuery(sql, args);
      return (rows.first['c'] as num).toInt();
    } finally {
      await db.close();
    }
  }

  const api = 'https://bfzyapi.com/api.php/provide/vod/at/json';
  final entry = crawlSiteById('baofengzy')!;

  Map<String, String> slicePages() => {
    '$api?ac=list&pg=1': listJson(
      classes: [
        {'type_id': 32, 'type_name': '欧美剧'},
        {'type_id': 1, 'type_name': '电影'},
      ],
      items: [itemJson(101, '片一')],
    ),
    '$api?ac=list&t=32&pg=1': listJson(
      items: [itemJson(101, '片一'), itemJson(102, '片二')],
      pageCount: 2,
    ),
    '$api?ac=list&t=32&pg=2': listJson(items: [itemJson(103, '片三')]),
    '$api?ac=detail&ids=101': detailJson(101, '片一'),
    '$api?ac=detail&ids=102': detailJson(102, '片二'),
    '$api?ac=detail&ids=103': detailJson(103, '片三'),
  };

  const settings = WhosCrawlSettings(
    siteId: 'baofengzy',
    mode: WhosCrawlMode.category,
    siteCats: {'32'},
    videoPageLimit: 2,
  );

  MaccmsCrawlRunner runnerFor(
    WhosCrawlSettings s,
    FakeMaccmsFetcher fetcher, {
    WhosCrawlStore? store,
  }) {
    return MaccmsCrawlRunner(
      entry: entry,
      settings: s,
      saveDir: saveDir.path,
      store:
          store ??
          WhosCrawlStore(Directory(path.join(root.path, '账', s.scopeId))),
      fetcher: fetcher.call,
      dbOpener: _ffiOpener,
    );
  }

  test('切片全链：探活→分类→列表2页→详情线路→分区落库', () async {
    final fetcher = FakeMaccmsFetcher(slicePages());
    final outcome = await runnerFor(settings, fetcher).run((_) {}, () => false);
    expect(outcome.ok, isTrue, reason: outcome.error ?? '');

    // 分区计数：本站 3 部、每部 2 集 = 6 条播放地址、分类 2 个。
    expect(
      await dbCount('SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?', [
        'baofengzy',
      ]),
      3,
    );
    expect(
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_play_urls WHERE site_id = ?',
        ['baofengzy'],
      ),
      6,
    );
    expect(
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_categories WHERE site_id = ?',
        ['baofengzy'],
      ),
      2,
    );
    // 分区不串账：女优库主表恒空。
    expect(await dbCount('SELECT COUNT(*) AS c FROM videos'), 0);
    expect(await dbCount('SELECT COUNT(*) AS c FROM actresses'), 0);
    expect(await dbCount('SELECT COUNT(*) AS c FROM video_play_urls'), 0);

    // .sql 同步包含分区表。
    final sql = await File(
      path.join(saveDir.path, 'whos_library.sql'),
    ).readAsString();
    expect(sql, contains('site_videos'));
    expect(sql, contains('site_play_urls'));

    // 日志逐条真出（站点/分类/标题/成败可核）。
    final logs = WhosCrawlLogBus.lines.value;
    expect(logs.any((l) => l.contains('[探活] 暴风资源 ✓')), isTrue);
    expect(logs.any((l) => l.contains('[列表] 欧美剧 第 2 页 ✓ 1 条')), isTrue);
    expect(logs.any((l) => l.contains('[详情] 《片三》 ✓ 1 条线路 2 集')), isTrue);
  });

  test('断点续跑：同设置第二轮列表页零重取', () async {
    final store = WhosCrawlStore(
      Directory(path.join(root.path, '账', settings.scopeId)),
    );
    final first = FakeMaccmsFetcher(slicePages());
    final outcome1 = await runnerFor(
      settings,
      first,
      store: store,
    ).run((_) {}, () => false);
    expect(outcome1.ok, isTrue, reason: outcome1.error ?? '');

    final second = FakeMaccmsFetcher(slicePages());
    final outcome2 = await runnerFor(
      settings,
      second,
      store: store,
    ).run((_) {}, () => false);
    expect(outcome2.ok, isTrue, reason: outcome2.error ?? '');
    final listCalls = second.calls
        .where((u) => u.contains('ac=list&t='))
        .toList();
    expect(listCalls, isEmpty, reason: '已爬列表页不该重取：$listCalls');
    final detailCalls = second.calls
        .where((u) => u.contains('ac=detail'))
        .toList();
    expect(detailCalls, isEmpty);
    expect(
      await dbCount('SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?', [
        'baofengzy',
      ]),
      3,
    );
  });

  test('不认的站：回了内容但不是标准接口 → 中文拒爬、不建库', () async {
    final fetcher = FakeMaccmsFetcher({
      'https://bfzyapi.com/api.php/provide/vod/at/json?ac=list&pg=1':
          '<html>普通影视站首页</html>',
      'https://bfzyapi.com/api.php/provide/vod?ac=list&pg=1':
          '<html>普通影视站首页</html>',
    });
    final outcome = await runnerFor(settings, fetcher).run((_) {}, () => false);
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('暂不支持这个站的爬法'));
    expect(
      await File(path.join(saveDir.path, 'whos_library.db')).exists(),
      isFalse,
    );
  });

  test('连不上：全空回包 → 网络口径中文提示、不建库', () async {
    final fetcher = FakeMaccmsFetcher(const {});
    final outcome = await runnerFor(settings, fetcher).run((_) {}, () => false);
    expect(outcome.ok, isFalse);
    expect(outcome.error, contains('没连上'));
  });

  group('线程与暂停（与 whos 同成法补齐）', () {
    Future<void> until(bool Function() cond, String reason) async {
      for (var i = 0; i < 400; i++) {
        if (cond()) return;
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      fail('等不到条件：$reason');
    }

    // 多页分类的页表：类别 32 共 pages 页、每页 1 条（编
    // 号 101 起），详情逐条齐。
    Map<String, String> manyPages(int pages) => {
      '$api?ac=list&pg=1': listJson(
        classes: [
          {'type_id': 32, 'type_name': '欧美剧'},
        ],
        items: [itemJson(101, '片1')],
      ),
      for (var p = 1; p <= pages; p++)
        '$api?ac=list&t=32&pg=$p': listJson(
          items: [itemJson(100 + p, '片$p')],
          pageCount: pages,
        ),
      for (var p = 1; p <= pages; p++)
        '$api?ac=detail&ids=${100 + p}': detailJson(100 + p, '片$p'),
    };

    test('线程数落到跑批器：并发峰值=工人数（显式 4 路／缺省 2 路）', () async {
      Future<int> peak({required bool explicit}) async {
        final fetcher = _GatedMaccmsFetcher(manyPages(8));
        const s = WhosCrawlSettings(
          siteId: 'baofengzy',
          mode: WhosCrawlMode.category,
          siteCats: {'32'},
          videoPageLimit: 8,
        );
        // 两轮设置相同、作用域相同：账本目录必须分开，不
        // 然第二轮拿第一轮的断点账冒充已完成、无页可取。
        final store = WhosCrawlStore(
          Directory(
            path.join(root.path, '账peak${explicit ? 4 : 2}', s.scopeId),
          ),
        );
        final runner = explicit
            ? MaccmsCrawlRunner(
                entry: entry,
                settings: s,
                saveDir: saveDir.path,
                store: store,
                fetcher: fetcher.call,
                dbOpener: _ffiOpener,
                workerCount: 4,
              )
            : MaccmsCrawlRunner(
                entry: entry,
                settings: s,
                saveDir: saveDir.path,
                store: store,
                fetcher: fetcher.call,
                dbOpener: _ffiOpener,
              );
        final future = runner.run((_) {}, () => false);
        await until(() => fetcher.active >= (explicit ? 4 : 2), '工人起齐');
        // 全员挂在取页闸上时并发不应再涨（没有多余工人）。
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(fetcher.active, explicit ? 4 : 2);
        fetcher.releaseAll();
        final outcome = await future.timeout(const Duration(seconds: 30));
        expect(outcome.ok, isTrue, reason: outcome.error ?? '');
        return fetcher.maxActive;
      }

      expect(await peak(explicit: true), 4);
      expect(await peak(explicit: false), 2);
    });

    test('暂停真停、继续真走（手头页处理完停在闸口）', () async {
      final fetcher = _GatedMaccmsFetcher(manyPages(4));
      const s = WhosCrawlSettings(
        siteId: 'baofengzy',
        mode: WhosCrawlMode.category,
        siteCats: {'32'},
        videoPageLimit: 4,
      );
      final store = WhosCrawlStore(
        Directory(path.join(root.path, '账', s.scopeId)),
      );
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: s,
        saveDir: saveDir.path,
        store: store,
        fetcher: fetcher.call,
        dbOpener: _ffiOpener,
        workerCount: 1,
      );
      final future = runner.run((_) {}, () => false);
      // 工人卡在第 2 页取页上时按下暂停。
      await until(() => fetcher.listCalls >= 1, '第 2 页取页中');
      runner.pause();
      expect(runner.isPaused, isTrue);
      expect(whosCrawlStatus.value.paused, isTrue);
      // 放行第 2 页：这一页处理完，工人应停在闸口、不取第 3 页。
      fetcher.releaseOne();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fetcher.listCalls, 1, reason: '暂停后不许取新页');
      // 继续：原地接着取第 3 页。
      runner.resume();
      expect(runner.isPaused, isFalse);
      await until(() => fetcher.listCalls >= 2, '继续后取第 3 页');
      fetcher.releaseAll();
      final outcome = await future.timeout(const Duration(seconds: 30));
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');
      final records = await store.readAll('site_list.jsonl');
      expect(
        {for (final r in records) (r['page'] as num).toInt()},
        {1, 2, 3, 4},
      );
    });

    test('暂停中取消：放行闸后真停、不挂死', () async {
      final fetcher = _GatedMaccmsFetcher(manyPages(5));
      var cancelled = false;
      const s = WhosCrawlSettings(
        siteId: 'baofengzy',
        mode: WhosCrawlMode.category,
        siteCats: {'32'},
        videoPageLimit: 5,
      );
      final store = WhosCrawlStore(
        Directory(path.join(root.path, '账', s.scopeId)),
      );
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: s,
        saveDir: saveDir.path,
        store: store,
        fetcher: fetcher.call,
        dbOpener: _ffiOpener,
        workerCount: 1,
      );
      final future = runner.run((_) {}, () => cancelled);
      await until(() => fetcher.listCalls >= 1, '第 2 页取页中');
      runner.pause();
      fetcher.releaseOne();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(fetcher.listCalls, 1, reason: '工人应停在闸口');
      expect(WhosCrawlLogBus.lines.value.any((l) => l.contains('已暂停')), isTrue);
      // 生产口径的取消：置标志＋放行闸（ImportJobService 的
      // cancelListener 做的就是后半件）。
      cancelled = true;
      runner.releasePauseGate();
      final outcome = await future.timeout(const Duration(seconds: 15));
      expect(outcome.ok, isTrue);
      expect(outcome.message, contains('已取消'));
      expect(fetcher.listCalls, 1, reason: '取消后不许再取页');
    });

    test('Job 接线（站点分发）：设置线程数落跑批器、暂停把手与取消放行全链', () async {
      final fetcher = _GatedMaccmsFetcher(manyPages(8));
      final service = ImportJobService(
        supportDirectoryProvider: () async => root,
        foreground: NoopImportForegroundBridge(),
      );
      final s = WhosCrawlSettings(
        siteId: 'baofengzy',
        mode: WhosCrawlMode.category,
        siteCats: {'32'},
        videoPageLimit: 8,
        threadCount: 5,
        saveDir: saveDir.path,
      );
      final started = startSiteCrawlJob(
        settings: s,
        jobService: service,
        maccmsFetcher: fetcher.call,
        dbOpener: _ffiOpener,
        supportDirectoryProvider: () async => root,
      );
      // 设置里写 5 路：并发峰值应到 5（start 以设置为准，
      // 与 whos 吃同一个 threadCount）。
      await until(() => fetcher.active >= 5, '五路工人起齐');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(fetcher.maxActive, 5);
      // 起始日志带并发数（真实启动值）。
      expect(
        WhosCrawlLogBus.lines.value.any((l) => l.contains('并发 5 线程')),
        isTrue,
      );
      // 窗口把手暂停 → 放行在途页后工人停闸；再经任务机取
      // 消（cancelListener 放行闸）→ 整链不挂死、正常收尾。
      WhosCrawlPauseControl.pause();
      expect(WhosCrawlPauseControl.isPaused, isTrue);
      fetcher.releaseAll();
      await Future<void>.delayed(const Duration(milliseconds: 80));
      service.cancel();
      expect(await started.timeout(const Duration(seconds: 30)), isTrue);
      expect(service.state.value.phase, ImportJobPhase.succeeded);
      // 跑完摘除：把手空转、取消监听清掉。
      expect(WhosCrawlPauseControl.isPaused, isFalse);
      expect(service.cancelListener, isNull);
    });
  });
}
