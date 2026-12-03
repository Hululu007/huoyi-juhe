/// 苹果CMS 实拉切片（真站真链路，默认跳过）：
/// 暴风资源（bfzyapi.com，凡人内置站点生态 assets/stations
/// 的 baofengzy.py）——探活判定→分类清单→列表 2 页→详情
/// 抽条验播放线路→落库分区计数。跑法：
/// LIVE_CRAWL=1 flutter test test/maccms_live_test.dart
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/crawl_site.dart';
import 'package:fqapp/actress/maccms_crawl_service.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

Future<Database> _ffiOpener(String p, {bool readOnly = false}) =>
    FfiDatabase.open(p);

final _live = Platform.environment['LIVE_CRAWL'] == '1';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // flutter_test 默认把 HttpClient 换成挡网假件：实拉必须
  // 放开走真件（仅本文件，别的测试不受影响）。
  HttpOverrides.global = null;

  test(
    '暴风资源实拉：探活→分类→列表2页→详情线路→分区落库',
    () async {
      final entry = crawlSiteById('baofengzy')!;
      final fetcher = HttpMaccmsFetcher().call;

      // 先真拉一次分类，挑第一个类别做有界切片。
      final apiBase = await probeMaccmsApi(fetcher, entry.baseUrl);
      expect(apiBase, isNotNull, reason: '探活应命中标准苹果CMS接口');
      final reply = decodeMaccmsReply(
        await fetcher('$apiBase?ac=list&pg=1'),
      );
      expect(reply, isNotNull);
      final cats = parseMaccmsCategories(reply!);
      expect(cats, isNotEmpty);
      final cat = cats.first;

      final root = await Directory(
        '${Platform.environment['HOME']}/workspace/'
        'xiuxian_crawl_sites_20261203/tmp_tests/'
        'live_${DateTime.now().microsecondsSinceEpoch}',
      ).create(recursive: true);
      final saveDir = Directory(path.join(root.path, 'save'));
      await saveDir.create(recursive: true);
      final settings = WhosCrawlSettings(
        siteId: entry.id,
        mode: WhosCrawlMode.category,
        siteCats: {'${cat.typeId}'},
        videoPageLimit: 2,
      );
      final runner = MaccmsCrawlRunner(
        entry: entry,
        settings: settings,
        saveDir: saveDir.path,
        store: WhosCrawlStore(
          Directory(path.join(root.path, '账', settings.scopeId)),
        ),
        fetcher: fetcher,
        dbOpener: _ffiOpener,
      );
      final outcome = await runner.run((_) {}, () => false);
      expect(outcome.ok, isTrue, reason: outcome.error ?? '');

      final db = await FfiDatabase.open(
        path.join(saveDir.path, 'whos_library.db'),
      );
      try {
        final v = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM site_videos WHERE site_id = ?',
          [entry.id],
        );
        final videos = (v.first['c'] as num).toInt();
        // 两页列表每页 20 条上下，去重后至少 10 部。
        expect(videos, greaterThanOrEqualTo(10));
        final u = await db.rawQuery(
          'SELECT COUNT(*) AS c FROM site_play_urls WHERE site_id = ?',
          [entry.id],
        );
        final urls = (u.first['c'] as num).toInt();
        // 详情真出线路：播放地址必须非零且是 http 链。
        expect(urls, greaterThan(0));
        final sample = await db.rawQuery(
          'SELECT play_url FROM site_play_urls WHERE site_id = ? LIMIT 1',
          [entry.id],
        );
        expect('${sample.first['play_url']}', startsWith('http'));
        final main = await db.rawQuery('SELECT COUNT(*) AS c FROM videos');
        expect((main.first['c'] as num).toInt(), 0);
      } finally {
        await db.close();
      }
    },
    skip: _live ? false : '实拉测试：设环境变量 LIVE_CRAWL=1 才跑',
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
