/// 苹果CMS 一键爬取跑批测试：假取页器驱动——探活→分类
/// →列表 2 页→详情播放线路→并入站点分区；分区不串账
/// （女优库主表恒空）、断点续跑、不认的站中文拒爬。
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
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?',
        ['baofengzy'],
      ),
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
    final outcome1 = await runnerFor(settings, first, store: store)
        .run((_) {}, () => false);
    expect(outcome1.ok, isTrue, reason: outcome1.error ?? '');

    final second = FakeMaccmsFetcher(slicePages());
    final outcome2 = await runnerFor(settings, second, store: store)
        .run((_) {}, () => false);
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
      await dbCount(
        'SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?',
        ['baofengzy'],
      ),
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
}
