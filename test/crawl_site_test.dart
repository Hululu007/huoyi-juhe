/// 一键爬取站点维度纯逻辑测试：拉选清单（来源与形态）、
/// 苹果CMS 探活判定/分类/列表/详情播放线路解析。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/crawl_site.dart';
import 'package:fqapp/actress/whos_crawl.dart';

String listBody({
  List<Map<String, Object?>> classes = const [],
  List<Map<String, Object?>> items = const [],
  int pageCount = 1,
  int total = 0,
}) {
  return jsonEncode({
    'code': 1,
    'msg': '数据列表',
    'page': 1,
    'pagecount': pageCount,
    'total': total == 0 ? items.length : total,
    'class': classes,
    'list': items,
  });
}

void main() {
  group('拉选清单', () {
    test('whos 第一家、id 不重复、maccms 都带接口根', () {
      expect(crawlSiteCatalog.first.id, whosSiteId);
      expect(crawlSiteCatalog.first.kind, CrawlSiteKind.whos);
      final ids = crawlSiteCatalog.map((e) => e.id).toSet();
      expect(ids.length, crawlSiteCatalog.length);
      // 内置生态 49 家资源站 + whos。
      expect(crawlSiteCatalog.length, 50);
      for (final entry in crawlSiteCatalog.skip(1)) {
        expect(entry.kind, CrawlSiteKind.maccms);
        expect(entry.baseUrl, startsWith('http'));
        expect(entry.name, isNotEmpty);
      }
    });

    test('按 id 查得到、清单外查不到', () {
      expect(crawlSiteById('baofengzy')?.name, '暴风资源');
      expect(crawlSiteById('whos')?.kind, CrawlSiteKind.whos);
      expect(crawlSiteById('not-a-site'), isNull);
    });

    test('设置站点维度：往返与默认', () {
      const settings = WhosCrawlSettings(
        siteId: 'baofengzy',
        siteCats: {'32', '1'},
      );
      final back = WhosCrawlSettings.fromJson(settings.toJson());
      expect(back.siteId, 'baofengzy');
      expect(back.siteCats, {'32', '1'});
      expect(const WhosCrawlSettings().siteId, 'whos');
      // 旧设置（没有站点字段）读出来默认 whos。
      final legacy = WhosCrawlSettings.fromJson({'mode': 'full'});
      expect(legacy.siteId, 'whos');
    });

    test('作用域带站点：换站就是另一本账', () {
      const a = WhosCrawlSettings(siteId: 'whos');
      const b = WhosCrawlSettings(siteId: 'baofengzy');
      const c = WhosCrawlSettings(siteId: 'baofengzy', siteCats: {'32'});
      expect(a.scopeId, isNot(b.scopeId));
      expect(b.scopeId, isNot(c.scopeId));
      expect(b.scopeId, WhosCrawlSettings(siteId: 'baofengzy').scopeId);
    });
  });

  group('苹果CMS 解析', () {
    test('分类/列表页', () {
      final reply = decodeMaccmsReply(
        listBody(
          classes: [
            {'type_id': 32, 'type_name': '欧美剧'},
            {'type_id': 1, 'type_name': '电影'},
          ],
          items: [
            {
              'vod_id': 101,
              'vod_name': '测试片一',
              'type_id': 32,
              'type_name': '欧美剧',
              'vod_pic': 'https://img.example/101.jpg',
              'vod_remarks': '完结',
              'vod_year': '2026',
              'vod_area': '美国',
              'vod_play_from': 'bfzym3u8',
            },
          ],
          pageCount: 7,
          total: 130,
        ),
      )!;
      final cats = parseMaccmsCategories(reply);
      expect(cats.map((c) => c.typeId), [32, 1]);
      expect(cats.first.typeName, '欧美剧');
      final page = parseMaccmsListPage(reply);
      expect(page.pageCount, 7);
      expect(page.total, 130);
      expect(page.items.single.vodId, 101);
      expect(page.items.single.playFrom, 'bfzym3u8');
    });

    test('详情播放线路：\$\$\$ 分线路、# 分集、集名\$地址', () {
      final lines = parseMaccmsPlayLines(
        playFrom: 'bfzym3u8\$\$\$bfzy',
        playUrl:
            '第1集\$https://cdn.example/1.m3u8#第2集\$https://cdn.example/2.m3u8'
            '\$\$\$https://cdn.example/only.m3u8',
      );
      expect(lines.length, 2);
      expect(lines.first.from, 'bfzym3u8');
      expect(lines.first.episodes.length, 2);
      expect(lines.first.episodes.first.name, '第1集');
      expect(lines.first.episodes.first.url, 'https://cdn.example/1.m3u8');
      expect(lines.last.from, 'bfzy');
      expect(lines.last.episodes.single.name, '第1集');
    });

    test('详情整包解析', () {
      final reply = decodeMaccmsReply(
        jsonEncode({
          'code': 1,
          'list': [
            {
              'vod_id': 9,
              'vod_name': '详情片',
              'type_id': 2,
              'type_name': '电视剧',
              'vod_pic': 'https://img.example/9.jpg',
              'vod_play_from': 'line1',
              'vod_play_url': '正片\$https://cdn.example/9.m3u8',
              'vod_blurb': '简介一',
              'vod_actor': '演员甲',
              'vod_director': '导演乙',
            },
          ],
        }),
      )!;
      final details = parseMaccmsDetails(reply);
      expect(details.single.item.vodId, 9);
      expect(
        details.single.lines.single.episodes.single.url,
        'https://cdn.example/9.m3u8',
      );
      expect(details.single.blurb, '简介一');
      expect(details.single.actor, '演员甲');
    });

    test('坏回包一律解不出（code 非 1/非 JSON/空）', () {
      expect(decodeMaccmsReply(''), isNull);
      expect(decodeMaccmsReply('<html>nope</html>'), isNull);
      expect(decodeMaccmsReply('{"code":0,"list":[]}'), isNull);
    });
  });

  group('探活判定', () {
    test('JSON 候选命中即回接口根', () async {
      final api = await probeMaccmsApi(
        (url) async => url.contains('/at/json') ? listBody() : '',
        'https://example.com',
      );
      expect(api, 'https://example.com/api.php/provide/vod/at/json');
    });

    test('JSON 候选不中、老形态命中', () async {
      final api = await probeMaccmsApi(
        (url) async => url.contains('/at/json') ? 'garbage' : listBody(),
        'https://example.com/',
      );
      expect(api, 'https://example.com/api.php/provide/vod');
    });

    test('全不中回 null（不许硬爬）', () async {
      expect(
        await probeMaccmsApi(
          (_) async => '<html>普通网页</html>',
          'https://example.com',
        ),
        isNull,
      );
      expect(
        await probeMaccmsApi((_) async => '', 'https://example.com'),
        isNull,
      );
    });
  });
}
