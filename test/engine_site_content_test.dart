import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/engine_site_content.dart';

void main() {
  test('TVBox 分类：class 列表转分类，空时退回全部', () {
    final categories = parseTvboxCategories({
      'class': [
        {'type_id': '1', 'type_name': '都市'},
        {'type_id': '', 'type_name': '无名'},
        {'type_id': '2', 'type_name': '古装'},
      ],
    });
    expect(categories.map((c) => c.id), ['1', '2']);
    expect(parseTvboxCategories({}).first.id, 'all');
  });

  test('TVBox 列表：页码与总数算 hasMore', () {
    final page = parseTvboxCatalog({
      'page': '1',
      'pagecount': 3,
      'list': [
        {
          'vod_id': 'v1',
          'vod_name': '剧一',
          'vod_pic': 'https://x/p.jpg',
          'vod_remarks': '全10集',
        },
      ],
    });
    expect(page.items.length, 1);
    expect(page.items.first.remark, '全10集');
    expect(page.hasMore, true);
    final last = parseTvboxCatalog({'page': 3, 'pagecount': 3, 'list': []});
    expect(last.hasMore, false);
  });

  test('TVBox 列表：vod_tag=folder 解析成目录项，其余恒为作品项', () {
    final items = parseTvboxItems({
      'list': [
        {
          'vod_id': 'aX123',
          'vod_name': '波多野結衣',
          'vod_pic': 'https://x/a.jpg',
          'vod_remarks': '演员',
          'vod_tag': 'folder',
        },
        {
          'vod_id': 'v9',
          'vod_name': '某作品',
          'vod_pic': 'https://x/v.jpg',
          'vod_remarks': '',
        },
        {
          'vod_id': 'v10',
          'vod_name': '另一作品',
          'vod_pic': 'https://x/w.jpg',
          'vod_tag': 'Folder',
        },
      ],
    });
    expect(items.length, 3);
    expect(items[0].isFolder, isTrue);
    expect(items[1].isFolder, isFalse);
    // 大小写不对的脏值不算 folder，防站方随手写脏把作品误判成目录。
    expect(items[2].isFolder, isFalse);
  });

  test('TVBox 列表：帝皇文件夹条目形态解析成目录项，标题计数原样保留', () {
    // 帝皇（ZakaGetavAmns）folderCard 的真实回包形态：vod_tag
    // 与 whos 同为 folder，另带 style 提示对象（壳不消费）；id 是
    // subfolder@@ 开头的过滤串，下钻时原样当分类 id 回传。
    final items = parseTvboxItems({
      'list': [
        {
          'vod_id': 'subfolder@@star@@popular@@sortBy=popular@@subtitles=@@resolution=@@name=SONE',
          'vod_name': 'SONE (831部)',
          'vod_pic': 'https://x/sone.jpg',
          'vod_remarks': '831部',
          'vod_tag': 'folder',
          'style': {'type': 'rect', 'ratio': 1.78},
        },
        {
          'vod_id': 'movie-1',
          'vod_name': '某作品',
          'vod_pic': 'https://x/m.jpg',
          'vod_remarks': '150分钟',
        },
      ],
    });
    expect(items.length, 2);
    expect(items[0].isFolder, isTrue);
    // 蜘蛛拼进标题的「(N部)」照原样显示，壳不加工、不丢字。
    expect(items[0].title, 'SONE (831部)');
    expect(items[0].remark, '831部');
    expect(items[1].isFolder, isFalse);
  });

  test('详情归一：vod_tag=folder 不漏成展示标签，真实标签照常映射', () {
    // folder 是结构标记：归一后不许出现 tags，否则详情页会挂
    // 出一个「folder」签（2026-12-02 真机截图）。
    final folder = normalizeTvboxDetailExtra({'vod_tag': 'folder'});
    expect(folder.containsKey('tags'), isFalse);
    // 普通作品的 vod_tag 是真标签，照旧映射，不许误伤。
    final real = normalizeTvboxDetailExtra({'vod_tag': '剧情'});
    expect(real['tags'], '剧情');
  });

  test('TVBox 详情：多线路多集拆成选集，线路名前缀防重名', () {
    final detail = parseTvboxDetail({
      'list': [
        {
          'vod_id': 'v1',
          'vod_name': '剧一',
          'vod_pic': 'https://x/p.jpg',
          'vod_play_from': '线路A\$\$\$线路B',
          'vod_play_url': '第1集\$id1#第2集\$id2\$\$\$第1集\$id3',
        },
      ],
    });
    expect(detail.episodes.length, 3);
    expect(detail.episodes[0].videoId, '线路A\u0001id1');
    expect(detail.episodes[0].title, '线路A-第1集');
    expect(detail.episodes[2].videoId, '线路B\u0001id3');
    expect(detail.episodes[2].seriesId, 'v1');
  });

  test('TVBox 详情：通用列之外的原字段进扩展列，通用列与选集源不重复存', () {
    final detail = parseTvboxDetail({
      'list': [
        {
          'vod_id': 'v1',
          'vod_name': '剧一',
          'vod_pic': 'https://x/p.jpg',
          'vod_content': '简介',
          'vod_actor': '演员A',
          'vod_director': '导演B',
          'vod_year': '2024',
          'vod_area': '内地',
          'vod_remarks': '已完结',
          'vod_play_from': '线路A',
          'vod_play_url': '第1集\$id1',
        },
      ],
    });
    expect(detail.synopsis, '简介');
    expect(detail.extra['vod_actor'], '演员A');
    expect(detail.extra['vod_director'], '导演B');
    expect(detail.extra['vod_year'], '2024');
    expect(detail.extra['vod_area'], '内地');
    expect(detail.extra['vod_remarks'], '已完结');
    expect(detail.extra['vod_play_from'], '线路A');
    expect(detail.extra.containsKey('vod_content'), isFalse);
    expect(detail.extra.containsKey('vod_play_url'), isFalse);
    expect(detail.extra.containsKey('vod_id'), isFalse);
  });

  test('TVBox 取流：直链放行，需壳解析与空地址抛错', () {
    expect(
      parseTvboxPlay({'url': 'https://x/play.m3u8'}).url,
      'https://x/play.m3u8',
    );
    expect(
      () => parseTvboxPlay({'parse': '1', 'url': 'https://x/sniff'}),
      throwsStateError,
    );
    expect(() => parseTvboxPlay({}), throwsStateError);
  });

  test('JS 客户端实现本地代理：壳代理地址转接不再报未实现', () {
    expect(JsSiteContentClient(''), isA<LocalProxyCapable>());
  });

  test('本地代理回包：JS 脚本回包形状与 py/jar 共用解析器', () {
    final response = parseLocalProxyResponse({
      'status': 200,
      'mime': 'application/vnd.apple.mpegurl',
      'bodyBase64': 'I0VYVE0zVQ==',
      'headers': {'Cache-Control': 'no-cache'},
    });
    expect(response.status, 200);
    expect(response.mime, 'application/vnd.apple.mpegurl');
    expect(String.fromCharCodes(response.body), '#EXTM3U');
    expect(response.headers['Cache-Control'], 'no-cache');
  });
}
