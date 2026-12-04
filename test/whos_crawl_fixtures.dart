/// whos 一键爬取测试夹具：按现行解析口径（HANDOVER 第五
/// 节）构造的页面 HTML + 假取页器。视频卡片夹具的 (code,
/// pic) 取自爬取侧真数据 data/whos_videos.jsonl 的实测记录
/// （封面密文在测试里按 XOR 规则现编，解回必须与真值逐字
/// 一致——与 whos2.py parse_cards 在同一夹具上的输出已交叉
/// 对验过 12/12）。
library;

import 'dart:convert';

/// XOR 编码封面 URL（key 字节自选，末字节即密钥）。
String xorEncodeCover(String url, {int key = 0x5A}) {
  final bytes = utf8.encode(url);
  final cipher = [for (final b in bytes) b ^ key, key];
  return cipher.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

/// 一张视频卡片的 HTML（结构照列表页卡片）。
String videoCardHtml({
  required String code,
  required String title,
  required String pic,
  String rating = '',
}) {
  final ratingHtml = rating.isEmpty
      ? ''
      : '<span class="text-xs font-semibold">$rating</span>';
  return '<div class="card"><a href="/videos/$code">'
      '<div data-cover-src="${xorEncodeCover(pic)}" alt="$title"></div>'
      '$ratingHtml</a></div>';
}

String videosPageHtml(List<String> cards) =>
    '<html><body>${cards.join()}</body></html>';

/// 真数据记录（code, title, pic）：源 data/whos_videos.jsonl。
const realVideoRecords = <({String code, String title, String pic})>[
  (
    code: 'roe-566',
    title: '[自提征用]被散发成熟魅力的朋友的母亲甜蜜低语，从此深陷快乐沼泽无法自拔…星冬香',
    pic: 'https://v.hersav.me/images/av/33f79caac6965cb2fe9a31ed5a60b014.jpg',
  ),
  (
    code: 'sdnm-565',
    title: '一位身材丰满、人气爆棚的辣妈的日常生活：她使用避孕措施，所以可以接受体内射精。渡日菜，29岁，AV出道。',
    pic: 'https://v.hersav.me/images/av/411ab1a4e9c2f17afc2fc4daa4af6067.jpg',
  ),
  (
    code: 'drpt-127',
    title: '感官剥夺 2：现代女忍者苏娜奥·奎试图通过麻痹自己脖子以下的身体来克服危机。',
    pic: 'https://v.hersav.me/images/av/af1661840ba93408b22fce617588318a.jpg',
  ),
  (
    code: 'awaw-033',
    title: '在新宿区的某个地方，有一位男士美容师，她在一家禁止触摸、禁止性行为的男士美容沙龙工作',
    pic: 'https://v.hersav.me/images/av/bf1e1aef6697a8f6a91b9e484c62bc26.jpg',
  ),
  (
    code: 'cawb-079',
    title: '她AV出道前的珍贵影像现已公开。这位20岁的女学生，如今已是校园里最清纯的少女——今井夏目。',
    pic: 'https://v.hersav.me/images/av/bf9a90a58bd3fc96d69559a0c2b81d8d.jpg',
  ),
  (
    code: 'mfyd-212',
    title: '我在慢跑时遇到的邻居太太真是性感极了。（Saegusa Rei）',
    pic: 'https://v.hersav.me/images/av/8097d96d6184a425647d2400f6542f31.jpg',
  ),
];

/// 详情页 HTML（结构照 whos_detail_one 的取法）。
String detailPageHtml({
  required String code,
  required String title,
  required String date,
  required List<String> tags,
  required String pic,
  required String m3u8,
  String duration = '120分钟',
}) {
  final tagLinks = tags.map((t) => '<a href="/tags/x">$t</a>').join();
  return '<html><head><meta property="og:image" content="$pic"></head>'
      '<body><h1>$code：$title</h1>'
      '<video data-thumbnail="$pic"><source src="$m3u8"></video>'
      '<div>时长：</span><span>$duration</span></div>'
      '<div>发行日期</span><span>$date</span></div>'
      '<h3>标签</h3><div>$tagLinks</div>'
      '</body></html>';
}

/// 演员索引页 HTML。
String actressIndexPageHtml({
  required List<({String name, int count, String pic})> entries,
  required int maxPage,
}) {
  final cards = entries
      .map(
        (e) =>
            '<div><a href="/actresses/${e.name}/frames">x</a>'
            '<span title="${e.count} 部作品">作品</span>'
            '<img src="${e.pic}"></div>',
      )
      .join();
  final pager = [
    for (var p = 2; p <= maxPage; p++) '<a href="/actresses/page-$p">$p</a>',
  ].join();
  return '<html><body>$cards$pager</body></html>';
}

/// 演员页 HTML（番号链接 + 可选整卡）。
String actressPageHtml({
  required List<String> codes,
  List<String> cards = const [],
}) {
  final links = codes.map((c) => '<a href="/videos/$c">v</a>').join();
  return '<html><body>$links${cards.join()}</body></html>';
}

/// 演员榜卡片页 HTML。
String actressCardsPageHtml(
  List<({String name, String pic, String rating, int works})> cards,
) {
  final body = cards
      .map(
        (c) =>
            '<div><a href="/actresses/${c.name}/frames">x</a>'
            '<img src="${c.pic}">'
            '<span aria-label="评分 ${c.rating}"></span>'
            '<span>${c.works} 部作品</span></div>',
      )
      .join();
  return '<html><body>$body</body></html>';
}

/// 帧页 HTML。
String framesPageHtml({
  required List<({String id, String img, int time, String cap})> frames,
  int maxPage = 1,
  String pagerPrefix = '/frames/type-clothes',
  List<String> tags = const [],
}) {
  final items = frames
      .map(
        (f) =>
            '<div><a href="/frames/${f.id}">'
            '<img src="${f.img}">'
            '<span data-frame-time="${f.time}"></span>'
            '<span data-frame-title="${f.cap}"></span></a></div>',
      )
      .join();
  final pager = [
    for (var p = 2; p <= maxPage; p++) '<a href="$pagerPrefix/page-$p">$p</a>',
  ].join();
  final tagLinks = tags.map((t) => '<a href="/frames/tag-$t">$t</a>').join();
  return '<html><body>$tagLinks$items$pager</body></html>';
}

/// 专题列表页 HTML。
String topicsPageHtml({
  required List<({String id, String title, String pic})> topics,
  int maxPage = 1,
  String pagerPrefix = '/topics/category/personal-topic',
}) {
  final items = topics
      .map(
        (t) =>
            '<div><a href="/topics/details/${t.id}">'
            '<img src="${t.pic}"><h3>${t.title}</h3></a></div>',
      )
      .join();
  final pager = [
    for (var p = 2; p <= maxPage; p++) '<a href="$pagerPrefix/page-$p">$p</a>',
  ].join();
  return '<html><body>$items$pager</body></html>';
}

/// 专题详情页 HTML（只有视频链接）。
String topicDetailHtml(List<String> codes) =>
    '<html><body>${codes.map((c) => '<a href="/videos/$c">v</a>').join()}</body></html>';

/// 假取页器：按 URL 路由表回页面；failUrls 里的回空串（取
/// 页失败）；记录每次调用供断点断言。
class FakeWhosFetcher {
  FakeWhosFetcher(this.routes, {Set<String>? failUrls})
    : failUrls = failUrls ?? {};

  final Map<String, String> routes;
  final Set<String> failUrls;
  final List<String> calls = [];

  Future<String> call(String url, {required int minLength}) async {
    calls.add(url);
    if (failUrls.contains(url)) return '';
    return routes[url] ?? '';
  }

  int callsTo(String url) => calls.where((c) => c == url).length;
}
