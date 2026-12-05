// 2026-12-05 一键爬取两路修复的回归锁（鸿蒙影视线
// hy-crawl-spider-fix 的 7 例移植适配之编排 3 例：同源
// 不同树，断言对位本树形态——非 whos 路是苹果CMS 跑
// 批器，状态面是 whosCrawlStatus＋WhosCrawlLogBus；取
// 页 4 例在 whos_fetch_fix_test.dart，那边要真 HTTP、
// 不能装 TestWidgetsFlutterBinding）：
// ① 非 whos 路（苹果CMS 站）：阶段总页数按实取页数算、
//    不许冒出「共 0 页」假象；目标站标签用条目自己的名
//    字与接口地址，不许拿 whos 冒充。
// ② 状态面：新一轮开爬必须立刻归本轮——日志总线清空、
//    状态先发清零帧，不许上一轮的收尾账还摆在进度区。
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
import 'whos_crawl_fixtures.dart';

Future<Database> _ffiOpener(String p, {bool readOnly = false}) =>
    FfiDatabase.open(p);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('苹果CMS 路（非 whos 目标）', () {
    late Directory root;
    late Directory saveDir;

    setUp(() async {
      root = await Directory(
        '${Platform.environment['HOME']}/workspace/'
        'xiuxian_crawl_fix_port_20261205/tmp_tests/'
        'run_${DateTime.now().microsecondsSinceEpoch}',
      ).create(recursive: true);
      saveDir = Directory(path.join(root.path, 'save'));
      await saveDir.create(recursive: true);
    });

    const api = 'https://bfzyapi.com/api.php/provide/vod/at/json';
    final entry = crawlSiteById('baofengzy')!;

    Map<String, String> slicePages() => {
      '$api?ac=list&pg=1': _listJson(
        classes: [
          {'type_id': 32, 'type_name': '欧美剧'},
          {'type_id': 1, 'type_name': '电影'},
        ],
        items: [_itemJson(101, '片一')],
      ),
      '$api?ac=list&t=32&pg=1': _listJson(
        items: [_itemJson(101, '片一'), _itemJson(102, '片二')],
        pageCount: 2,
      ),
      '$api?ac=list&t=32&pg=2': _listJson(items: [_itemJson(103, '片三')]),
      '$api?ac=detail&ids=101': _detailJson(101, '片一'),
      '$api?ac=detail&ids=102': _detailJson(102, '片二'),
      '$api?ac=detail&ids=103': _detailJson(103, '片三'),
    };

    const settings = WhosCrawlSettings(
      siteId: 'baofengzy',
      mode: WhosCrawlMode.category,
      siteCats: {'32'},
      videoPageLimit: 2,
    );

    Future<ImportJobOutcome> runSlice() {
      final fetcher = _FakeMaccmsFetcher(slicePages());
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: settings,
        saveDir: saveDir.path,
        store: WhosCrawlStore(
          Directory(path.join(root.path, '账', settings.scopeId)),
        ),
        fetcher: fetcher.call,
        dbOpener: _ffiOpener,
      );
      return runner.run((_) {}, () => false);
    }

    test('总页数按实取页数算：没有「共 0 页」假象、阶段总数对实数', () async {
      final outcome = await runSlice();
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');
      final logs = WhosCrawlLogBus.lines.value;
      expect(
        logs.where((l) => l.contains('（共 0 页）')),
        isEmpty,
        reason: logs.join('\n'),
      );
      expect(logs, contains('—— 列表（暴风资源）（共 2 页）——'));
      final status = whosCrawlStatus.value;
      // 列表 2 页＋详情 3 条＝总页数 5（并入那一页只涨
      // 已爬数、不进总数，是本树既有账法）。
      expect(status.pagesTotal, 5);
      expect(status.pagesDone, greaterThanOrEqualTo(status.pagesTotal));
      expect(status.fraction, 1);
    });

    test('目标站标签：用条目自己的名字与接口地址、不拿 whos 冒充', () async {
      final outcome = await runSlice();
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');
      final logs = WhosCrawlLogBus.lines.value;
      expect(logs.first, contains('开始爬取（站点：暴风资源'));
      expect(
        logs.where((l) => l.contains('whos.tv')),
        isEmpty,
        reason: logs.join('\n'),
      );
      expect(
        logs.any((l) => l.contains('[探活] 暴风资源 ✓') && l.contains(api)),
        isTrue,
        reason: logs.join('\n'),
      );
      expect(whosCrawlStatus.value.jobLabel, '暴风资源');
    });
  });

  group('新一轮开爬的状态面', () {
    late Directory root;
    late Directory saveDir;

    setUp(() async {
      root = await Directory(
        '${Platform.environment['HOME']}/workspace/'
        'xiuxian_crawl_fix_port_20261205/tmp_tests/'
        'run_${DateTime.now().microsecondsSinceEpoch}',
      ).create(recursive: true);
      saveDir = Directory(path.join(root.path, 'save'));
      await saveDir.create(recursive: true);
    });

    test('第二轮开爬：日志总线清空旧尾、状态页账归本轮', () async {
      // 第一轮：分类模式只爬影片库 2 页，跑完留终值。
      const settings1 = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 2,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
      );
      final fetcher1 = FakeWhosFetcher({
        'https://whos.tv/videos': videosPageHtml([
          videoCardHtml(
            code: 'r1-a',
            title: '第一轮一',
            pic:
                'https://v.hersav.me/images/av/'
                '11111111111111111111111111111111.jpg',
          ),
        ]),
        'https://whos.tv/videos/page-2': videosPageHtml([
          videoCardHtml(
            code: 'r1-b',
            title: '第一轮二',
            pic:
                'https://v.hersav.me/images/av/'
                '22222222222222222222222222222222.jpg',
          ),
        ]),
      });
      final runner1 = WhosCrawlRunner(
        settings: settings1,
        saveDir: saveDir.path,
        store: WhosCrawlStore(
          Directory(path.join(root.path, '账1', settings1.scopeId)),
        ),
        fetcher: fetcher1.call,
        dbOpener: _ffiOpener,
      );
      final outcome1 = await runner1.run((_) {}, () => false);
      expect(outcome1.ok, isTrue, reason: outcome1.error ?? '');
      expect(
        WhosCrawlLogBus.lines.value.any((l) => l.contains('并入完成')),
        isTrue,
      );
      expect(whosCrawlStatus.value.pagesDone, 3);

      // 第二轮：换一本账从零爬，取页挂闸停在第一页前。
      const settings2 = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        videoPageLimit: 1,
        rankingSubs: {},
        frameDims: {},
        topicCats: {},
      );
      final gated = _GatedWhosFetcher();
      final runner2 = WhosCrawlRunner(
        settings: settings2,
        saveDir: saveDir.path,
        store: WhosCrawlStore(
          Directory(path.join(root.path, '账2', settings2.scopeId)),
        ),
        fetcher: gated.call,
        dbOpener: _ffiOpener,
      );
      final running = runner2.run((_) {}, () => false);
      for (var i = 0; i < 500 && gated.calls == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(gated.calls, greaterThan(0));

      final lines = WhosCrawlLogBus.lines.value;
      expect(lines.first, contains('开始爬取'));
      expect(
        lines.any((l) => l.contains('并入完成')),
        isFalse,
        reason: lines.join('\n'),
      );
      final status = whosCrawlStatus.value;
      expect(status.pagesDone, 0);
      expect(status.pagesTotal, 1);

      gated.releaseAll();
      final outcome2 = await running;
      expect(outcome2.ok, isTrue, reason: outcome2.error ?? '');
    });
  });
}

/// 苹果CMS 假取页器（网址→回包体，记调用）。
class _FakeMaccmsFetcher {
  _FakeMaccmsFetcher(this.pages);

  final Map<String, String> pages;
  final List<String> calls = [];

  Future<String> call(String url) async {
    calls.add(url);
    return pages[url] ?? '';
  }
}

String _listJson({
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

Map<String, Object?> _itemJson(int id, String name) => {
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

String _detailJson(int id, String name) {
  return jsonEncode({
    'code': 1,
    'list': [
      {
        ..._itemJson(id, name),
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

/// 阻塞取页器：每次取页都挂在 Completer 上等放行（放行
/// 后按网址回一页真卡片），工人走到哪一步看 calls。
class _GatedWhosFetcher {
  var calls = 0;
  var openAll = false;
  final pending = <Completer<void>>[];

  Future<String> call(String url, {required int minLength}) async {
    calls++;
    if (!openAll) {
      final gate = Completer<void>();
      pending.add(gate);
      await gate.future;
    }
    return videosPageHtml([
      videoCardHtml(
        code: 'g-$calls',
        title: '闸口页',
        pic:
            'https://v.hersav.me/images/av/'
            '11111111111111111111111111111111.jpg',
      ),
    ]);
  }

  void releaseAll() {
    openAll = true;
    for (final gate in pending) {
      if (!gate.isCompleted) gate.complete();
    }
    pending.clear();
  }
}
