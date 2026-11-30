import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_mjv_parse.dart';
import 'package:fqapp/actress/actress_mjv_source.dart';
import 'package:fqapp/actress/actress_online_lines.dart';
import 'package:fqapp/actress/actress_online_parse.dart';
import 'package:fqapp/actress/actress_online_sources.dart';
import 'package:fqapp/actress/actress_py_lines.dart';

String _fixture(String name) =>
    File('test/fixtures/$name').readAsStringSync();

void main() {
  setUp(MjvActressSource.resetDomainRotation);

  group('MissAV→MJV 分类映射表', () {
    test('映射 16 类，逐项对位', () {
      expect(kMjvCategoryByMissavTid.length, 16);
      expect(
        mjvTargetForMissavTid('chinese-subtitle')?.value,
        'chinese',
      );
      expect(
        mjvTargetForMissavTid('uncensored-leak')?.value,
        'uncensored',
      );
      expect(
        mjvTargetForMissavTid('release')?.kind,
        MjvCategoryTargetKind.news,
      );
      expect(mjvTargetForMissavTid('siro')?.value, 'amateurjav');
      expect(
        mjvTargetForMissavTid('heyzo')?.value,
        'uncensored_makersr/17/HEYZO',
      );
      expect(
        mjvTargetForMissavTid('xxxav')?.value,
        'uncensored_makersr/126/トリプルエックス (XXX-AV)',
      );
    });

    test('对不上的分类不映射（MissAV 保留）', () {
      for (final tid in [
        'new',
        'genres',
        'makers',
        'genres/VR',
        'today-hot',
        'weekly-hot',
        'monthly-hot',
        'luxu',
        'gana',
        'maan',
        'scute',
        'ara',
        'fc2',
        'madou',
        'twav',
        'furuke',
        'actresses',
        'actreses/ranking',
      ]) {
        expect(mjvTargetForMissavTid(tid), isNull, reason: tid);
      }
    });

    test('目标地址形态：列表/子页/今日新作', () {
      expect(
        mjvTargetForMissavTid('chinese-subtitle')!.urlFor('https://d', 2),
        'https://d/zh/chinese_list/all/2.html',
      );
      final heyzo = mjvTargetForMissavTid('heyzo')!.urlFor('https://d', 1);
      expect(heyzo, startsWith('https://d/zh/uncensored_makersr/17/HEYZO/'));
      expect(heyzo, endsWith('/1.html'));
      final tokyo = mjvTargetForMissavTid('tokyohot')!.urlFor('https://d', 1);
      expect(tokyo, contains('uncensored_makersr/29/'));
      expect(tokyo, isNot(contains('東京熱')), reason: '子页名须编码');
      final news = mjvTargetForMissavTid('release')!;
      expect(news.urlFor('https://d', 1), contains('/zh/content_news/all/'));
      expect(news.urlFor('https://d', 2), isEmpty);
    });
  });

  group('MJV 本站解析（真站夹具）', () {
    test('中文字幕列表页 24 卡、坐标完整', () {
      final cards = parseMjvCards(_fixture('mjv_list_chinese_1.html'));
      expect(cards.length, 24);
      expect(cards.first.ctype, 'chinese');
      expect(cards.first.slug, isNotEmpty);
      expect(cards.first.num, isNotEmpty);
      expect(cards.first.cover, startsWith('http'));
    });

    test('HEYZO 厂商子页 24 卡', () {
      final cards = parseMjvCards(_fixture('mjv_list_maker_heyzo_1.html'));
      expect(cards.length, 24);
      expect(cards.first.slug, startsWith('HEYZO-'));
    });

    test('按女优名搜索页（河北彩花）24 卡', () {
      final cards = parseMjvCards(_fixture('mjv_search_name_1.html'));
      expect(cards.length, 24);
    });

    test('详情页解出播放 pid、详情信息带番号', () {
      final html = _fixture('mjv_detail_ssis123.html');
      expect(extractMjvPids(html), isNotEmpty);
      final info = parseMjvDetailInfo(html);
      expect(info.title, contains('SSIS-123'));
    });
  });

  group('MjvActressSource 取数', () {
    test('按番号搜走搜索址、回卡', () async {
      final seen = <String>[];
      Future<String> fetch(String url, Map<String, String> headers) async {
        seen.add(url);
        expect(headers['Cookie'], mjvAgeCookie);
        return _fixture('mjv_list_chinese_1.html');
      }

      const source = MjvActressSource();
      final cards = await source.fetchCards(
        primaryId: '',
        secondaryId: '',
        query: 'SSIS-123',
        page: 1,
        fetch: fetch,
      );
      expect(seen.single, contains('/zh/chinese_search/all/SSIS-123/1.html'));
      expect(cards.length, 24);
      expect(cards.first.pageUrl, startsWith('https://mjv015.com/zh/'));
    });

    test('列表走分类址', () async {
      final seen = <String>[];
      Future<String> fetch(String url, Map<String, String> headers) async {
        seen.add(url);
        return _fixture('mjv_list_chinese_1.html');
      }

      const source = MjvActressSource();
      await source.fetchCards(
        primaryId: 'uncensored',
        secondaryId: '',
        query: '',
        page: 3,
        fetch: fetch,
      );
      expect(seen.single, 'https://mjv015.com/zh/uncensored_list/all/3.html');
    });

    test('域名轮换：主域名失败自动换下一个', () async {
      final seen = <String>[];
      Future<String> fetch(String url, Map<String, String> headers) async {
        seen.add(url);
        if (url.startsWith('https://mjv015.com')) {
          throw AppFailure('连不上');
        }
        return _fixture('mjv_list_chinese_1.html');
      }

      const source = MjvActressSource();
      final cards = await source.fetchCards(
        primaryId: 'chinese',
        secondaryId: '',
        query: '',
        page: 1,
        fetch: fetch,
      );
      expect(cards, isNotEmpty);
      expect(seen.first, startsWith('https://mjv015.com'));
      expect(seen.last, startsWith('https://mjv011.com'));
      expect(cards.first.pageUrl, startsWith('https://mjv011.com'));
    });

    test('年龄门回路：先访确认页再重试', () async {
      final seen = <String>[];
      var gated = true;
      Future<String> fetch(String url, Map<String, String> headers) async {
        seen.add(url);
        if (url.contains('IamOverEighteenYearsOld')) return 'ok';
        if (gated) {
          gated = false;
          return '<html><body>年齢確認 同意(enter) IamOverEighteenYearsOld</body></html>';
        }
        return _fixture('mjv_list_chinese_1.html');
      }

      const source = MjvActressSource();
      final cards = await source.fetchCards(
        primaryId: 'chinese',
        secondaryId: '',
        query: '',
        page: 1,
        fetch: fetch,
      );
      expect(cards.length, 24);
      expect(seen.length, 3);
      expect(seen[1], contains('IamOverEighteenYearsOld'));
    });

    test('详情取流：pid 解密 + play.php 出 m3u8', () async {
      Future<String> fetch(String url, Map<String, String> headers) async {
        if (url.contains('/js/player/play.php')) {
          expect(url, contains('numresolution=720'));
          return "videoSources = [{src: 'https://cdn.example.com/v/720.m3u8', size: 720}];";
        }
        return _fixture('mjv_detail_ssis123.html');
      }

      const source = MjvActressSource();
      final play = await source.resolvePlay(
        const OnlineVideoCard(
          pageUrl: 'https://mjv015.com/zh/chinese_content/76583/SSIS-123.html',
          title: 'SSIS-123',
          cover: '',
        ),
        fetch: fetch,
      );
      expect(play.streamUrl, 'https://cdn.example.com/v/720.m3u8');
      expect(play.detail.title, contains('SSIS-123'));
    });
  });

  group('尾段取数 fetchMjvTailDramas', () {
    test('映射分类出 Drama（源标记 mjv、番号进 tags）', () async {
      Future<String> fetch(String url, Map<String, String> headers) async {
        expect(url, contains('uncensored_makersr/17/HEYZO'));
        return _fixture('mjv_list_maker_heyzo_1.html');
      }

      final result = await fetchMjvTailDramas(
        missavTid: 'heyzo',
        page: 1,
        fetch: fetch,
      );
      expect(result, isNotNull);
      final (dramas, hasMore) = result!;
      expect(dramas.length, 24);
      expect(hasMore, isTrue);
      expect(dramas.first.source, 'mjv');
      expect(dramas.first.tags.first, startsWith('HEYZO-'));
      expect(dramas.first.id, startsWith('uncensored#'));
    });

    test('未映射分类回 null（走 MissAV 原路）', () async {
      Future<String> fetch(String url, Map<String, String> headers) async =>
          throw StateError('不该发请求');
      expect(
        await fetchMjvTailDramas(missavTid: 'genres', page: 1, fetch: fetch),
        isNull,
      );
    });

    test('今日新作第 2 页直接收尾、不发请求', () async {
      Future<String> fetch(String url, Map<String, String> headers) async =>
          throw StateError('不该发请求');
      final result = await fetchMjvTailDramas(
        missavTid: 'release',
        page: 2,
        fetch: fetch,
      );
      expect(result!.$1, isEmpty);
      expect(result.$2, isFalse);
    });
  });

  group('槽位接线', () {
    test('MJV 进线路全集、懒查询口径', () {
      final mjv = kActressLineSources.where((s) => s.id == 'mjv');
      expect(mjv.length, 1);
      expect(mjv.single.lazySearch, isTrue);
      expect(mjv.single.label, 'MJV');
    });

    test('MissAV 退出 py 线路表与行序、MJV 顶原槽位', () {
      expect(kActressPyLineSources.map((s) => s.id), isNot(contains('missav')));
      expect(kActressLineDisplayOrder, isNot(contains('missav')));
      expect(kActressLineDisplayOrder[5], 'mjv');
    });

    test('卡番号提取与命中判定走 mjv 分支', () {
      const source = MjvActressSource();
      const card = OnlineVideoCard(
        pageUrl: 'https://mjv015.com/zh/chinese_content/76583/SSIS-123.html',
        title: 'x',
        cover: '',
      );
      expect(actressOnlineCardCode(source, card), 'SSIS-123');
      expect(
        actressOnlineCardMatches(source: source, card: card, code: 'SSIS-123'),
        isTrue,
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: 'ssis123'),
        isTrue,
      );
      expect(
        actressOnlineCardMatches(source: source, card: card, code: 'ABF-347'),
        isFalse,
      );
      expect(mjvCardMatches(card, 'SSIS-123'), isTrue);
    });

    test('在线卡转 Drama 坐标正确', () {
      final drama = mjvDramaFromOnlineCard(
        const OnlineVideoCard(
          pageUrl:
              'https://mjv015.com/zh/chinese_content/76583/SSIS-123.html',
          title: 'SSIS-123 标题',
          cover: 'https://img.example.com/c.jpg',
        ),
      );
      expect(drama.id, 'chinese#76583#SSIS-123');
      expect(drama.source, 'mjv');
      expect(drama.tags, ['SSIS-123']);
    });
  });
}
