/// whos 一键爬取纯逻辑测试：封面解密向量、六面解析（夹具
/// 按现行口径构造，视频卡用真数据记录）、设置模型与断点
/// 作用域、页范围展开。
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/whos_crawl.dart';

import 'whos_crawl_fixtures.dart';

void main() {
  group('封面解密', () {
    test('规格测试向量（HANDOVER 5.2）', () {
      final decoded = decodeWhosCover(
        '39252521226b7e7e277f3934232230277f3c347e383c303634227e30277e32356932683568676364603333353469606533333362653530306166676661677f3b213651',
      );
      expect(decoded, isNotNull);
      expect(decoded!.hash, 'cd8c9d96251bbde814bbb34daa076706');
      expect(
        decoded.pic,
        'https://v.hersav.me/images/av/cd8c9d96251bbde814bbb34daa076706.jpg',
      );
    });

    test('解不出回 null', () {
      expect(decodeWhosCover('zzzz'), isNull);
      expect(decodeWhosCover('00'), isNull);
    });

    test('vod_id 与播放地址拼装', () {
      // md5('https://whos.tv/videos/sdam-186') 前 8 位（与
      // Python md5_8 同口径，用已知向量核）。
      expect(whosVodId('sdam-186'), hasLength(8));
      expect(
        whosPlayUrl('cd8c9d96251bbde814bbb34daa076706'),
        'https://v.hersav.me/cd8c9d96251bbde814bbb34daa076706/'
        'cd8c9d96251bbde814bbb34daa076706.m3u8',
      );
    });
  });

  group('影片库卡片解析（真数据夹具）', () {
    test('六条真记录逐字对上', () {
      final html = videosPageHtml([
        for (final r in realVideoRecords)
          videoCardHtml(code: r.code, title: r.title, pic: r.pic),
      ]);
      final cards = parseWhosVideoCards(html);
      expect(cards, hasLength(realVideoRecords.length));
      for (var i = 0; i < cards.length; i++) {
        final real = realVideoRecords[i];
        expect(cards[i].code, real.code);
        expect(cards[i].title, real.title);
        expect(cards[i].pic, real.pic);
        expect(cards[i].hash, real.pic.split('/').last.split('.').first);
        expect(cards[i].m3u8, contains(cards[i].hash));
      }
    });

    test('带下划线老番号不漏（050610_828）', () {
      final html = videosPageHtml([
        videoCardHtml(
          code: '050610_828',
          title: '老番号',
          pic: 'https://v.hersav.me/images/av/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.jpg',
        ),
      ]);
      final cards = parseWhosVideoCards(html);
      expect(cards, hasLength(1));
      expect(cards.single.code, '050610_828');
    });

    test('卡上评分按卡提取不串卡', () {
      final html = videosPageHtml([
        videoCardHtml(
          code: 'aaa-001',
          title: '甲',
          pic: 'https://v.hersav.me/images/av/11111111111111111111111111111111.jpg',
          rating: '4.5',
        ),
        videoCardHtml(
          code: 'bbb-002',
          title: '乙',
          pic: 'https://v.hersav.me/images/av/22222222222222222222222222222222.jpg',
        ),
      ]);
      final cards = parseWhosVideoCards(html);
      expect(cards[0].rating, '4.5');
      expect(cards[1].rating, '');
    });
  });

  group('详情页解析', () {
    test('日期/年份/标签/封面/播放地址齐出', () {
      final html = detailPageHtml(
        code: 'sdam-186',
        title: '测试标题',
        date: '2023-05-17',
        tags: ['巨乳', '人妻', '巨乳'],
        pic: 'https://v.hersav.me/images/av/abcd.jpg',
        m3u8: 'https://v.hersav.me/xx/xx.m3u8',
      );
      final detail = parseWhosVideoDetail(html, code: 'sdam-186');
      expect(detail.title, '测试标题');
      expect(detail.date, '2023-05-17');
      expect(detail.year, '2023');
      expect(detail.tags, ['巨乳', '人妻']);
      expect(detail.pic, 'https://v.hersav.me/images/av/abcd.jpg');
      expect(detail.play, 'https://v.hersav.me/xx/xx.m3u8');
      expect(detail.duration, '120分钟');
    });

    test('标题取不到回落列表标题、封面回落列表封面', () {
      final detail = parseWhosVideoDetail(
        '<html><body><source src="https://v.hersav.me/a/a.m3u8"></body></html>',
        code: 'x-1',
        fallbackTitle: '列表标题',
        fallbackPic: 'https://v.hersav.me/images/av/list.jpg',
      );
      expect(detail.title, '列表标题');
      expect(detail.pic, 'https://v.hersav.me/images/av/list.jpg');
      expect(detail.date, '');
    });
  });

  group('演员面解析', () {
    test('索引页：名字/作品数/头像 + 最大页', () {
      final html = actressIndexPageHtml(
        entries: [
          (
            name: '星冬香',
            count: 1234,
            pic: 'https://v.hersav.me/actress/avatar/a.jpg',
          ),
          (
            name: '今井夏目',
            count: 24,
            pic: 'https://v.hersav.me/actress/avatar/b.jpg',
          ),
        ],
        maxPage: 1343,
      );
      final entries = parseWhosActressIndexPage(html);
      expect(entries, hasLength(2));
      expect(entries[0].name, '星冬香');
      expect(entries[0].count, 1234);
      expect(entries[0].pageCount, 103);
      expect(entries[1].pageCount, 2);
      expect(maxPageOf(html, r'href="/actresses/page-(\d+)"'), 1343);
    });

    test('演员页番号去重排序', () {
      final html = actressPageHtml(
        codes: ['zzz-9', 'aaa-1', 'zzz-9', '050610_828'],
      );
      expect(parseWhosActressPageCodes(html), [
        '050610_828',
        'aaa-1',
        'zzz-9',
      ]);
    });

    test('演员卡：评分/作品数/头像', () {
      final html = actressCardsPageHtml([
        (
          name: '星冬香',
          pic: 'https://v.hersav.me/actress/avatar/a.jpg',
          rating: '4.8',
          works: 321,
        ),
      ]);
      final cards = parseWhosActressCards(html);
      expect(cards, hasLength(1));
      expect(cards.single.rating, '4.8');
      expect(cards.single.works, 321);
    });
  });

  group('帧/专题解析', () {
    test('帧：图/时间/标题猜番号', () {
      final html = framesPageHtml(
        frames: [
          (
            id: '778899',
            img: 'https://f.hersav.me/frames/778899.jpg',
            time: 754,
            cap: 'SDAM-186 某个场景',
          ),
        ],
        tags: ['制服', '办公室'],
      );
      final frames = parseWhosFrames(html);
      expect(frames, hasLength(1));
      expect(frames.single.frameId, '778899');
      expect(frames.single.timeSec, 754);
      expect(frames.single.code, 'sdam-186');
      expect(parseWhosFrameDimTags(html), ['制服', '办公室']);
    });

    test('专题列表与详情番号', () {
      final html = topicsPageHtml(
        topics: [
          (id: '101', title: '精选专题一', pic: 'https://v.hersav.me/t.jpg'),
        ],
      );
      final topics = parseWhosTopics(html);
      expect(topics, hasLength(1));
      expect(topics.single.title, '精选专题一');
      expect(
        parseWhosTopicVideoCodes(topicDetailHtml(['abc-123', 'def-456'])),
        ['abc-123', 'def-456'],
      );
    });
  });

  group('设置模型', () {
    test('JSON 往返不丢字段', () {
      const original = WhosCrawlSettings(
        mode: WhosCrawlMode.category,
        rankingSubs: {'video'},
        frameDims: {'clothes'},
        topicCats: {'personal-topic', ''},
        actressName: '星冬香',
        videoStartPage: 3,
        videoPageLimit: 9,
        actressPageLimit: 2,
        saveDir: '/storage/emulated/0/MYTV/db',
      );
      final restored = WhosCrawlSettings.fromJson(original.toJson());
      expect(restored.mode, WhosCrawlMode.category);
      expect(restored.rankingSubs, {'video'});
      expect(restored.topicCats, {'personal-topic', ''});
      expect(restored.videoStartPage, 3);
      expect(restored.videoPageLimit, 9);
      expect(restored.saveDir, '/storage/emulated/0/MYTV/db');
      expect(restored.scopeId, original.scopeId);
    });

    test('作用域：改范围就是另一本账，改保存路径不算', () {
      const base = WhosCrawlSettings(videoPageLimit: 2);
      final otherRange = base.copyWith(videoPageLimit: 3);
      final otherDir = base.copyWith(saveDir: '/tmp/elsewhere');
      expect(otherRange.scopeId, isNot(base.scopeId));
      expect(otherDir.scopeId, base.scopeId);
    });

    test('页范围展开', () {
      expect(pageRange(start: 1, limit: 0, total: 5), [1, 2, 3, 4, 5]);
      expect(pageRange(start: 3, limit: 2, total: 5), [3, 4]);
      expect(pageRange(start: 4, limit: 9, total: 5), [4, 5]);
      expect(pageRange(start: 9, limit: 1, total: 5), isEmpty);
    });
  });
}
