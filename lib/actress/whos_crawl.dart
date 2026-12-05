import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// whos.tv 一键爬取的纯逻辑层（2026-12-03 用户令：whos 爬取
/// 搬进 App）：取页（多通道代取兜底）、六个数据面的页面解
/// 析、爬取设置模型。取法逐项照爬取侧现行实现（HANDOVER 第
/// 十一节 + crawl.py 的 whos 旧面解析），参数/正则/阈值原样
/// 抄录，不自创。
///
/// 铁律：取页失败（回空串）绝不许写完成标记——断点续跑不丢
/// 页靠这一条。whos 是翻墙线：取不到页是网络/梯子问题，给
/// 中文提示、不许静默失败。

/// iPhone UA（validator 取页固定这一串，规格 11.1）。
const whosValidatorUa =
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) '
    'AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 '
    'Mobile/15E148 Safari/604.1';

/// 影片库总页数（站方宣称 341,844 部、每页 12 条；常量照
/// 规格 11.2，站方改版后以实际取到的页为准）。
const whosVideosTotalPages = 28487;

/// 演员索引总页数（实测 1,343；运行时以第一页分页链接发现
/// 的最大页为准，这个常量只作发现失败时的兜底）。
const whosActressIndexFallbackPages = 1343;

/// 取页器：给目标页 URL 与最低源码长度，回源码；取不到回
/// 空串（失败语义见文件头铁律）。测试注入假件。
typedef WhosPageFetcher =
    Future<String> Function(String targetUrl, {required int minLength});

/// 一次取页失败的分类（多通道全灭后按它给定级，界面与日
/// 志只许引用 [WhosFetchFailure.detail] 的中文短句，不许
/// 把服务名/英文原文/状态码打给用户——2026-12-05 真机报：
/// 日志里直吐「validator 回 HTTP 502」原文是投诉点之一）。
enum WhosFetchFailureKind {
  /// 一次都没连上/超时：多半是本机没网或没梯子。
  network,

  /// 代取通道回了非 200（通道服务端暂时不可用）。
  badStatus,

  /// 回了 200 但源码为空/过短/是挑战页：被盾或页面异常。
  shielded,
}

class WhosFetchFailure {
  const WhosFetchFailure(this.kind, this.detail);

  final WhosFetchFailureKind kind;

  /// 中文短句（不许带服务名/英文原文，日志直接引用它）。
  final String detail;
}

/// whos.tv 取页实现：多通道兜底（2026-12-05 并入鸿蒙影
/// 视线修复，与站点列表里 who's.py 蜘蛛已实证可用的同一
/// 套路）：代取入口一（validator.nu）→ 代取入口二
/// （validator.w3.org/nu）→ 直连，每通道最多
/// [triesPerChannel] 次、单次超时 [timeout]、失败间隔 2
/// 秒；任一通道取回真页面即返回。真页门槛＝源码长度超过
/// 调用方门槛（本树既有口径，列表页 10000、其余页 5000）
/// 且不是 Cloudflare 挑战页。
///
/// 历史教训：早先只挂第一个代取入口一条通道（规格 11.1
/// 的旧实现），该入口 2026-12-03 起服务端回 502 坏掉、
/// 爬取随之全灭，而同机蜘蛛靠后两条通道仍能取页——不许
/// 再退回单通道。
///
/// 代理：读环境变量（桌面/测试环境有 egress 代理；手机上
/// 没有这些变量就是直连，梯子由系统网络承接），并认
/// NO_PROXY 名单（名单内的主机直连，本地/内网地址不许
/// 被代理带偏）。
class ValidatorWhosFetcher {
  ValidatorWhosFetcher({
    HttpClient Function()? clientFactory,
    Future<void> Function(Duration)? sleep,
    this.timeout = const Duration(seconds: 60),
    this.triesPerChannel = 2,
    String validatorBase = 'https://validator.nu/',
    String w3ValidatorBase = 'https://validator.w3.org/nu/',
  }) : _clientFactory = clientFactory ?? (() => HttpClient()),
       _sleep = sleep ?? Future.delayed,
       _validatorBase = validatorBase.endsWith('/')
           ? validatorBase
           : '$validatorBase/',
       _w3ValidatorBase = w3ValidatorBase.endsWith('/')
           ? w3ValidatorBase
           : '$w3ValidatorBase/';

  final HttpClient Function() _clientFactory;
  final Future<void> Function(Duration) _sleep;
  final Duration timeout;
  final int triesPerChannel;
  final String _validatorBase;
  final String _w3ValidatorBase;

  /// 最近一次取页失败的原因（成功后清零）。服务层据此在
  /// 连续失败时给中文提示，单个页失败不打扰。
  WhosFetchFailure? lastFailure;

  /// 重试过程的日志出口（服务层接进日志框：取不到不许静
  /// 默重试，第几次、什么错、等几秒——只打中文短句）。
  void Function(String message)? onAttemptLog;

  /// 拼代取请求地址（doc 参数全编码，照 quote(safe='')）。
  static String validatorUrlFor(String base, String targetUrl) =>
      '$base?doc=${Uri.encodeComponent(targetUrl)}'
      '&showsource=yes&out=json';

  /// 真页门槛：长度超过调用方门槛且不是 Cloudflare 挑战
  /// 页（照 who's.py 蜘蛛 `_looks_real` 的口径）。
  static bool looksRealPage(String body, {required int minLength}) {
    return body.length > minLength && !body.contains('Just a moment');
  }

  Future<String> call(String targetUrl, {required int minLength}) async {
    // 通道序与 who's.py 蜘蛛一致：代取入口一 → 代取入
    // 口二 → 直连。
    final channels = <({String url, bool viaProxyJson})>[
      (url: validatorUrlFor(_validatorBase, targetUrl), viaProxyJson: true),
      (url: validatorUrlFor(_w3ValidatorBase, targetUrl), viaProxyJson: true),
      (url: targetUrl, viaProxyJson: false),
    ];
    final totalAttempts = channels.length * triesPerChannel;
    var attempt = 0;
    WhosFetchFailure? worst;
    for (final channel in channels) {
      for (var i = 0; i < triesPerChannel; i++) {
        attempt++;
        final (page, failure) = await _attempt(
          channel.url,
          viaProxyJson: channel.viaProxyJson,
        );
        if (page != null && looksRealPage(page, minLength: minLength)) {
          lastFailure = null;
          return page;
        }
        final f =
            failure ??
            const WhosFetchFailure(WhosFetchFailureKind.shielded, '页面被拦截或内容为空');
        worst = _worse(worst, f);
        lastFailure = worst;
        if (attempt < totalAttempts) {
          onAttemptLog?.call(
            '取页第 $attempt 次没取到（${f.detail}），'
            '2 秒后换个方式再试：$targetUrl',
          );
          await _sleep(const Duration(seconds: 2));
        }
      }
    }
    return '';
  }

  /// 多通道全灭时给界面留哪条原因：被盾 > 通道不可用 >
  /// 网络问题（越靠前越接近「站那边/通道那边」的问题，
  /// 避免把通道坏了误报成用户没网）。
  static WhosFetchFailure? _worse(
    WhosFetchFailure? current,
    WhosFetchFailure next,
  ) {
    if (current == null) return next;
    int rank(WhosFetchFailureKind kind) => switch (kind) {
      WhosFetchFailureKind.shielded => 3,
      WhosFetchFailureKind.badStatus => 2,
      WhosFetchFailureKind.network => 1,
    };
    return rank(next.kind) > rank(current.kind) ? next : current;
  }

  /// 单通道单次取页：回 (页面正文, null) 或 (null, 失败
  /// 分类)。代取通道的正文要先从 JSON 里取 source.code；
  /// 直连通道正文就是回包本体。取回的正文是否算真页由
  /// [looksRealPage] 在 [call] 里统一判（挑战页可能出自
  /// 任一通道）。
  Future<(String?, WhosFetchFailure?)> _attempt(
    String url, {
    required bool viaProxyJson,
  }) async {
    try {
      final raw = await _fetchRaw(Uri.parse(url));
      if (raw.statusCode != 200) {
        return (
          null,
          const WhosFetchFailure(WhosFetchFailureKind.badStatus, '取页通道暂时不可用'),
        );
      }
      final page = viaProxyJson ? _extractSourceCode(raw.body) : raw.body;
      return (page, null);
    } catch (_) {
      return (
        null,
        const WhosFetchFailure(WhosFetchFailureKind.network, '网络连不上或超时'),
      );
    }
  }

  /// 一次裸取：回状态码与正文（正文按 UTF-8 解）。网络层
  /// 异常直接抛给 [_attempt] 归类。
  Future<({int statusCode, String body})> _fetchRaw(Uri url) async {
    final client = _clientFactory();
    try {
      _applyProxy(client);
      client.connectionTimeout = timeout;
      final request = await client.getUrl(url);
      request.headers.set(HttpHeaders.userAgentHeader, whosValidatorUa);
      final response = await request.close().timeout(timeout);
      if (response.statusCode != 200) {
        await response.drain<void>();
        return (statusCode: response.statusCode, body: '');
      }
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(timeout);
      return (statusCode: 200, body: body);
    } finally {
      client.close(force: true);
    }
  }

  /// 环境代理接线：有代理变量才挂；NO_PROXY 名单内的主
  /// 机直连（照通用口径，免得本地/内网地址被代理带偏）。
  void _applyProxy(HttpClient client) {
    final proxy =
        Platform.environment['HTTPS_PROXY'] ??
        Platform.environment['https_proxy'] ??
        Platform.environment['HTTP_PROXY'] ??
        Platform.environment['http_proxy'];
    if (proxy == null || proxy.isEmpty) return;
    final authority = Uri.parse(proxy).authority;
    final noProxy =
        (Platform.environment['NO_PROXY'] ??
                Platform.environment['no_proxy'] ??
                '')
            .split(',')
            .map((e) => e.trim().toLowerCase())
            .where((e) => e.isNotEmpty)
            .toSet();
    client.findProxy = (uri) => noProxy.contains(uri.host.toLowerCase())
        ? 'DIRECT'
        : 'PROXY $authority';
  }

  /// 代取 JSON 里取 source.code；结构不对回 null。
  static String? _extractSourceCode(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is! Map) return null;
      final source = decoded['source'];
      if (source is! Map) return null;
      final code = source['code'];
      return code is String ? code : null;
    } catch (_) {
      return null;
    }
  }
}

/// 封面密文解码（规格 11.2）：hex 转字节，末字节是 XOR 密
/// 钥，其余逐字节 XOR 后 UTF-8 解码得封面 URL；从中取 32
/// 位 hash。解不出回 null（该卡跳过）。
({String pic, String hash})? decodeWhosCover(String hexCipher) {
  try {
    final bytes = <int>[];
    for (var i = 0; i + 1 < hexCipher.length; i += 2) {
      bytes.add(int.parse(hexCipher.substring(i, i + 2), radix: 16));
    }
    if (bytes.length < 2) return null;
    final key = bytes.last;
    final plain = bytes
        .sublist(0, bytes.length - 1)
        .map((b) => b ^ key)
        .toList();
    final url = utf8.decode(plain);
    final match = RegExp(r'/images/av/([0-9a-f]{32})\.jpg').firstMatch(url);
    if (match == null) return null;
    return (pic: url, hash: match.group(1)!);
  } catch (_) {
    return null;
  }
}

/// vod_id = md5('https://whos.tv/videos/' + code) 前 8 位。
String whosVodId(String code) => md5
    .convert(utf8.encode('https://whos.tv/videos/$code'))
    .toString()
    .substring(0, 8);

/// 播放地址拼装（规格 11.2）：不取详情页。
String whosPlayUrl(String hash) => 'https://v.hersav.me/$hash/$hash.m3u8';

String whosCoverUrl(String hash) => 'https://v.hersav.me/images/av/$hash.jpg';

/// 影片库列表卡片（视频列表页与演员页共用同一卡片结构）。
class WhosVideoCard {
  const WhosVideoCard({
    required this.code,
    required this.title,
    required this.pic,
    required this.hash,
    this.rating = '',
  });

  final String code;
  final String title;
  final String pic;
  final String hash;

  /// 列表卡上的评分（规格 5.3：data-cover-src 后
  /// `<span class="text-xs font-semibold">` 的数字，whos2.py
  /// 的 RATING_RE；卡上没有就空）。
  final String rating;

  String get m3u8 => whosPlayUrl(hash);

  Map<String, Object?> toJson() => {
    'code': code,
    'title': title,
    'pic': pic,
    'hash': hash,
    'm3u8': m3u8,
    'rating': rating,
  };

  factory WhosVideoCard.fromJson(Map<String, Object?> json) => WhosVideoCard(
    code: '${json['code'] ?? ''}',
    title: '${json['title'] ?? ''}',
    pic: '${json['pic'] ?? ''}',
    hash: '${json['hash'] ?? ''}',
    rating: '${json['rating'] ?? ''}',
  );
}

final _videoCardPattern = RegExp(
  r'href="/videos/([a-z0-9_-]+)"[^>]*>.*?data-cover-src="([0-9a-f]+)"[^>]*alt="([^"]*)"',
  dotAll: true,
);

final _cardRatingPattern = RegExp(
  r'<span class="text-xs font-semibold">([\d.]+)</span>',
);

/// 解析视频卡片（规格 5.2 正则，字符集带下划线——老番号
/// `050610_828` 漏了会整页 0 条）。解不出封面的卡跳过。
/// 评分在卡片段内找（本卡起到下一卡止），避免串卡。
List<WhosVideoCard> parseWhosVideoCards(String html) {
  final matches = _videoCardPattern.allMatches(html).toList();
  final out = <WhosVideoCard>[];
  for (var i = 0; i < matches.length; i++) {
    final match = matches[i];
    final decoded = decodeWhosCover(match.group(2)!);
    if (decoded == null) continue;
    final segEnd = i + 1 < matches.length ? matches[i + 1].start : html.length;
    final rating = _cardRatingPattern
        .firstMatch(html.substring(match.start, segEnd))
        ?.group(1);
    out.add(
      WhosVideoCard(
        code: match.group(1)!,
        title: match.group(3)!.trim(),
        pic: decoded.pic,
        hash: decoded.hash,
        rating: rating ?? '',
      ),
    );
  }
  return out;
}

/// 详情页解析结果（指南第三节 whos_detail_one 口径）。
class WhosVideoDetail {
  const WhosVideoDetail({
    required this.code,
    this.title = '',
    this.pic = '',
    this.date = '',
    this.year = '',
    this.tags = const [],
    this.rating = '',
    this.duration = '',
    this.play = '',
  });

  final String code;
  final String title;
  final String pic;
  final String date;
  final String year;
  final List<String> tags;
  final String rating;
  final String duration;

  /// 详情页内的播放地址（<source src>）；列表拼装地址仍是
  /// 主口径，这个只作详情实证留痕。
  final String play;

  Map<String, Object?> toJson() => {
    'code': code,
    'title': title,
    'pic': pic,
    'date': date,
    'year': year,
    'tags': tags,
    'rating': rating,
    'duration': duration,
    'play': play,
  };

  factory WhosVideoDetail.fromJson(Map<String, Object?> json) =>
      WhosVideoDetail(
        code: '${json['code'] ?? ''}',
        title: '${json['title'] ?? ''}',
        pic: '${json['pic'] ?? ''}',
        date: '${json['date'] ?? ''}',
        year: '${json['year'] ?? ''}',
        tags: [for (final tag in (json['tags'] as List? ?? const [])) '$tag'],
        rating: '${json['rating'] ?? ''}',
        duration: '${json['duration'] ?? ''}',
        play: '${json['play'] ?? ''}',
      );
}

String _stripTags(String html) => html.replaceAll(RegExp(r'<[^>]+>'), '');

/// 详情页解析（照 whos_detail_one 逐项）：播放地址、标题
/// （去掉开头番号）、封面（data-thumbnail → og:image）、
/// 发行日期 span、时长、标签（「标签</h3>」后 2000 字符内
/// 链接文本去重）、评分（aria-label 口径，页面没有就空）。
WhosVideoDetail parseWhosVideoDetail(
  String html, {
  required String code,
  String fallbackTitle = '',
  String fallbackPic = '',
}) {
  var play = '';
  final sourceMatch = RegExp(
    r'<source[^>]+src="([^"]+\.m3u8[^"]*)"',
  ).firstMatch(html);
  if (sourceMatch != null) {
    play = sourceMatch.group(1)!;
  } else {
    final anyM3u8 = RegExp(
      r'''(https?://[^"'\s>]+?\.m3u8[^"'\s>]*)''',
    ).firstMatch(html);
    if (anyM3u8 != null) play = anyM3u8.group(1)!;
  }
  var title = '';
  final h1 = RegExp(r'<h1[^>]*>([\s\S]*?)</h1>').firstMatch(html);
  if (h1 != null) title = _stripTags(h1.group(1)!).trim();
  title = title
      .replaceFirst(
        RegExp(
          r'^\s*' + RegExp.escape(code) + r'\s*[:：\-–—|]*',
          caseSensitive: false,
        ),
        '',
      )
      .trim();
  if (title.isEmpty) title = fallbackTitle;
  var pic = '';
  final thumb = RegExp(r'data-thumbnail="([^"]+)"').firstMatch(html);
  if (thumb != null) {
    pic = thumb.group(1)!;
  } else {
    final og = RegExp(
      r'property="og:image"\s+content="([^"]+)"',
    ).firstMatch(html);
    if (og != null) pic = og.group(1)!;
  }
  if (pic.isEmpty) pic = fallbackPic;
  var date = '';
  final dateMatch = RegExp(
    r'发行日期</span>\s*<span>([^<]*)</span>',
  ).firstMatch(html);
  if (dateMatch != null) date = dateMatch.group(1)!.trim();
  final year = date.length >= 4 && RegExp(r'^\d{4}').hasMatch(date)
      ? date.substring(0, 4)
      : '';
  var duration = '';
  final durMatch = RegExp(
    r'时长：</span>\s*<span>([^<]*)</span>',
  ).firstMatch(html);
  if (durMatch != null) duration = durMatch.group(1)!.trim();
  final tags = <String>[];
  final tagHead = html.indexOf('标签</h3>');
  if (tagHead >= 0) {
    final window = html.substring(
      tagHead,
      (tagHead + 2000).clamp(0, html.length),
    );
    for (final match in RegExp(
      r'<a[^>]+href="[^"]+"[^>]*>\s*([^<]{1,24})\s*</a>',
    ).allMatches(window)) {
      final tag = match.group(1)!.trim();
      if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
    }
  }
  var rating = '';
  final ratingMatch = RegExp(r'aria-label="评分\s*([\d.]+)"').firstMatch(html);
  if (ratingMatch != null) rating = ratingMatch.group(1)!;
  return WhosVideoDetail(
    code: code,
    title: title,
    pic: pic,
    date: date,
    year: year,
    tags: tags,
    rating: rating,
    duration: duration,
    play: play,
  );
}

/// 演员索引一条（规格 11.3 第一步）。
class WhosActressEntry {
  const WhosActressEntry({
    required this.name,
    required this.count,
    required this.pic,
  });

  final String name;

  /// 站方作品数（取不到为 0）。
  final int count;
  final String pic;

  int get pageCount => count <= 0 ? 1 : (count + 11) ~/ 12;

  Map<String, Object?> toJson() => {'name': name, 'count': count, 'pic': pic};

  factory WhosActressEntry.fromJson(Map<String, Object?> json) =>
      WhosActressEntry(
        name: '${json['name'] ?? ''}',
        count: (json['count'] as num?)?.toInt() ?? 0,
        pic: '${json['pic'] ?? ''}',
      );
}

/// 演员索引页解析（规格 11.3）：名字在 /frames 链接里，每
/// 人往后 4000 字符窗口内找作品数与头像。name 是 href 里的
/// 原始片段（站方已编码形态），拼演员页 URL 时再 quote 一
/// 次——照现行代码这样做能通，不先 decode。
List<WhosActressEntry> parseWhosActressIndexPage(String html) {
  final out = <WhosActressEntry>[];
  final seen = <String>{};
  for (final match in RegExp(
    r'href="/actresses/([^"/]+)/frames"',
  ).allMatches(html)) {
    final name = match.group(1)!;
    if (!seen.add(name)) continue;
    final end = (match.end + 4000).clamp(0, html.length);
    final window = html.substring(match.end, end);
    final worksMatch = RegExp(r'title="([\d,]+) 部作品"').firstMatch(window);
    final count = worksMatch == null
        ? 0
        : int.tryParse(worksMatch.group(1)!.replaceAll(',', '')) ?? 0;
    final picMatch = RegExp(
      r'src="(https://v\.hersav\.me/actress/avatar/[^"]+)"',
    ).firstMatch(window);
    out.add(
      WhosActressEntry(name: name, count: count, pic: picMatch?.group(1) ?? ''),
    );
  }
  return out;
}

/// 分页链接里的最大页码（pattern 给组 1 是页码的正则）。
int maxPageOf(String html, String pattern) {
  var max = 1;
  for (final match in RegExp(pattern).allMatches(html)) {
    final page = int.tryParse(match.group(1) ?? '') ?? 0;
    if (page > max) max = page;
  }
  return max;
}

/// 演员页内的番号（规格 11.3 第二步）：页内去重排序。
List<String> parseWhosActressPageCodes(String html) {
  final codes = <String>{
    for (final match in RegExp(
      r'href="/videos/([a-z0-9_-]+)"',
    ).allMatches(html))
      match.group(1)!,
  };
  return codes.toList()..sort();
}

/// 演员卡（排行榜演员榜与演员库列表共用，照 crawl.py 的
/// whos_parse_actresses）：窗口内取头像/评分/作品数。
class WhosActressCard {
  const WhosActressCard({
    required this.name,
    this.pic = '',
    this.rating = '',
    this.works = 0,
  });

  final String name;
  final String pic;
  final String rating;
  final int works;

  Map<String, Object?> toJson() => {
    'name': name,
    'pic': pic,
    'rating': rating,
    'works': works,
  };

  factory WhosActressCard.fromJson(Map<String, Object?> json) =>
      WhosActressCard(
        name: '${json['name'] ?? ''}',
        pic: '${json['pic'] ?? ''}',
        rating: '${json['rating'] ?? ''}',
        works: (json['works'] as num?)?.toInt() ?? 0,
      );
}

List<WhosActressCard> parseWhosActressCards(String html) {
  final wins = [
    for (final match in RegExp(
      r'href="/actresses/([^"/]+)/frames"',
    ).allMatches(html))
      (pos: match.start, name: match.group(1)!),
  ];
  final out = <WhosActressCard>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final name = wins[i].name;
    if (name == 'frames' || !seen.add(name)) continue;
    final segEnd = i + 1 < wins.length
        ? wins[i + 1].pos
        : (wins[i].pos + 6000).clamp(0, html.length);
    final seg = html.substring(wins[i].pos, segEnd);
    final pic = RegExp(
      r'<img[^>]+src="(https?://v\.hersav\.me/actress[^"]+)"',
    ).firstMatch(seg);
    final rating = RegExp(r'aria-label="评分\s*([\d.]+)"').firstMatch(seg);
    final works = RegExp(r'([\d,]+)\s*部作品').firstMatch(seg);
    final card = WhosActressCard(
      name: name,
      pic: pic?.group(1) ?? '',
      rating: rating?.group(1) ?? '',
      works: works == null
          ? 0
          : int.tryParse(works.group(1)!.replaceAll(',', '')) ?? 0,
    );
    if (card.pic.isNotEmpty || card.rating.isNotEmpty || card.works > 0) {
      out.add(card);
    }
  }
  return out;
}

/// 从帧标题猜番号（照 crawl.py guess_code）。
String guessWhosCode(String text) {
  final s = text.trim();
  final head = RegExp(
    r'^([A-Za-z]{2,6}-?\d{2,6}(?:-[a-z0-9]+)*)\s',
  ).firstMatch(s);
  if (head != null) return head.group(1)!.toLowerCase();
  final any = RegExp(
    r'(FC2[-_ ]?PPV[-_ ]?\d{4,}|[A-Za-z]{2,6}[-_]\d{2,5}(?:[-_][A-Za-z0-9]+)*)',
    caseSensitive: false,
  ).firstMatch(s);
  if (any == null) return '';
  return any.group(0)!.toLowerCase().replaceAll('_', '-').replaceAll(' ', '-');
}

/// 帧一条（帧探索与帧榜共用，照 whos_parse_frames）。
class WhosFrame {
  const WhosFrame({
    required this.frameId,
    this.img = '',
    this.timeSec = 0,
    this.caption = '',
    this.code = '',
  });

  final String frameId;
  final String img;
  final int timeSec;
  final String caption;
  final String code;

  Map<String, Object?> toJson() => {
    'frame_id': frameId,
    'img': img,
    'time': timeSec,
    'cap': caption,
    'code': code,
  };

  factory WhosFrame.fromJson(Map<String, Object?> json) => WhosFrame(
    frameId: '${json['frame_id'] ?? ''}',
    img: '${json['img'] ?? ''}',
    timeSec: (json['time'] as num?)?.toInt() ?? 0,
    caption: '${json['cap'] ?? ''}',
    code: '${json['code'] ?? ''}',
  );
}

List<WhosFrame> parseWhosFrames(String html) {
  final wins = [
    for (final match in RegExp(r'href="/frames/(\d+)"').allMatches(html))
      (pos: match.start, id: match.group(1)!),
  ];
  final out = <WhosFrame>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final id = wins[i].id;
    if (!seen.add(id)) continue;
    final segEnd = i + 1 < wins.length
        ? wins[i + 1].pos
        : (wins[i].pos + 6000).clamp(0, html.length);
    final seg = html.substring(wins[i].pos, segEnd);
    var img = '';
    final imgMatch =
        RegExp(
          r'<img[^>]+src="(https?://f\.hersav\.me[^"]+)"',
        ).firstMatch(seg) ??
        RegExp(
          r'<img[^>]+src="(https?://[^"]*video_frames[^"]+)"',
        ).firstMatch(seg) ??
        RegExp(r'data-frame-image="(https?://[^"]+)"').firstMatch(seg);
    if (imgMatch != null) img = imgMatch.group(1)!;
    var timeSec = 0;
    final timeMatch = RegExp(r'data-frame-time="(\d+)"').firstMatch(seg);
    if (timeMatch != null) timeSec = int.tryParse(timeMatch.group(1)!) ?? 0;
    var caption = '';
    final capMatch =
        RegExp(r'data-frame-title="([^"]*)"').firstMatch(seg) ??
        RegExp(r'alt="([^"]{2,})"').firstMatch(seg);
    if (capMatch != null) caption = capMatch.group(1)!.trim();
    if (img.isEmpty) continue;
    out.add(
      WhosFrame(
        frameId: id,
        img: img,
        timeSec: timeSec,
        caption: caption,
        code: guessWhosCode(caption),
      ),
    );
  }
  return out;
}

/// 专题一条（照 whos_parse_topics）。
class WhosTopic {
  const WhosTopic({required this.topicId, this.pic = '', this.title = ''});

  final String topicId;
  final String pic;
  final String title;

  Map<String, Object?> toJson() => {
    'topic_id': topicId,
    'pic': pic,
    'title': title,
  };

  factory WhosTopic.fromJson(Map<String, Object?> json) => WhosTopic(
    topicId: '${json['topic_id'] ?? ''}',
    pic: '${json['pic'] ?? ''}',
    title: '${json['title'] ?? ''}',
  );
}

List<WhosTopic> parseWhosTopics(String html) {
  final wins = [
    for (final match in RegExp(
      r'href="/topics/details/(\d+)"',
    ).allMatches(html))
      (pos: match.start, id: match.group(1)!),
  ];
  final out = <WhosTopic>[];
  final seen = <String>{};
  for (var i = 0; i < wins.length; i++) {
    final id = wins[i].id;
    if (!seen.add(id)) continue;
    final segEnd = i + 1 < wins.length
        ? wins[i + 1].pos
        : (wins[i].pos + 6000).clamp(0, html.length);
    final seg = html.substring(wins[i].pos, segEnd);
    final pic = RegExp(r'<img[^>]+src="(https?://[^"]+)"').firstMatch(seg);
    final h3 = RegExp(r'<h3[^>]*>([\s\S]*?)</h3>').firstMatch(seg);
    final title = h3 == null ? '' : _stripTags(h3.group(1)!).trim();
    if (title.isEmpty) continue;
    out.add(WhosTopic(topicId: id, pic: pic?.group(1) ?? '', title: title));
  }
  return out;
}

/// 专题详情页里的视频番号（照 _topics_task 的取法）。
List<String> parseWhosTopicVideoCodes(String html) {
  return {
    for (final match in RegExp(r'href="/videos/([^"/]+)"').allMatches(html))
      match.group(1)!.toLowerCase(),
  }.toList();
}

/// 帧维度首页的标签清单（尽力取：指向 /frames/ 的非分页、
/// 非详情、非维度链接的锚文本；页面没有这种结构就回空，
/// 不编造）。
List<String> parseWhosFrameDimTags(String html) {
  final tags = <String>[];
  for (final match in RegExp(
    r'<a[^>]+href="(/frames/[^"]*)"[^>]*>([^<]{1,30})</a>',
  ).allMatches(html)) {
    final href = match.group(1)!;
    if (href.contains('/page-') ||
        RegExp(r'^/frames/\d+$').hasMatch(href) ||
        href.startsWith('/frames/type-')) {
      continue;
    }
    final text = match.group(2)!.trim();
    if (text.isNotEmpty && !tags.contains(text)) tags.add(text);
  }
  return tags;
}

/// 帧维度定义（crawl.py WHOS_DIMS，含 id 与 slug；首项是
/// 「全部帧」——整站全量时照旧实现全爬，按分类勾选时与八
/// 维度并列出现）。
const whosFrameDims = <({String id, String slug, String name})>[
  (id: '', slug: '', name: '全部帧'),
  (id: '1', slug: 'clothes', name: '服装'),
  (id: '2', slug: 'location', name: '地点'),
  (id: '3', slug: 'closeup', name: '特写'),
  (id: '4', slug: 'pose', name: '姿势'),
  (id: '5', slug: 'action', name: '行为'),
  (id: '6', slug: 'expression', name: '表情'),
  (id: '7', slug: 'prop', name: '道具'),
  (id: '8', slug: 'other', name: '其他'),
];

/// 专题类别（crawl.py WHOS_TOPIC_CATS）。
const whosTopicCats = <({String slug, String name})>[
  (slug: '', name: '全部'),
  (slug: 'personal-topic', name: '个人精选'),
  (slug: 'uncensored-topic', name: '无码专题'),
  (slug: 'clothes-topic', name: '服装专题'),
  (slug: 'scene-topic', name: '场景专题'),
  (slug: 'story-topic', name: '情节专题'),
];

/// 排行榜子榜与周期（crawl.py list_whos_ranking）。
const whosRankingSubs = <({String slug, String name})>[
  (slug: 'frame', name: '帧榜'),
  (slug: 'video', name: '影片榜'),
  (slug: 'actress', name: '演员榜'),
];
const whosRankingPeriods = <({String slug, String name})>[
  (slug: '24h', name: '24小时'),
  (slug: '7d', name: '近7天'),
  (slug: '30d', name: '近30天'),
  (slug: 'total', name: '总榜'),
];

/// 爬取模式。
enum WhosCrawlMode { full, category, actress }

/// 一键爬取设置（用户 2026-12-03 22:24/22:26/22:27 三条口
/// 径）：模式三选一、按分类勾选、按女优、页数范围、保存路
/// 径，全部持久化，XP 窗口打开就是上次的样子。
class WhosCrawlSettings {
  const WhosCrawlSettings({
    this.siteId = 'whos',
    this.siteCats = const {},
    this.mode = WhosCrawlMode.full,
    this.includeVideos = true,
    this.rankingSubs = const {'frame', 'video', 'actress'},
    this.frameDims = const {
      'clothes',
      'location',
      'closeup',
      'pose',
      'action',
      'expression',
      'prop',
      'other',
    },
    this.topicCats = const {
      'personal-topic',
      'uncensored-topic',
      'clothes-topic',
      'scene-topic',
      'story-topic',
    },
    this.actressName = '',
    this.videoStartPage = 1,
    this.videoPageLimit = 0,
    this.actressIndexStartPage = 1,
    this.actressIndexPageLimit = 0,
    this.actressPageLimit = 0,
    this.framePageLimit = 0,
    this.topicPageLimit = 0,
    this.threadCount = 3,
    this.saveDir = '',
  });

  /// 当前站点 id（拉选清单 crawlSiteCatalog 的条目；站点
  /// 维度 2026-12-03 23:22 用户令）。'whos' = 内置第一家；
  /// 其余是苹果CMS 资源站。
  final String siteId;

  /// 苹果CMS 站按分类模式勾选的分类 type_id 集（字符串形
  /// 态）；空集 = 全部类别。只对 maccms 站有意义，按站切
  /// 换时整表替换（存在设置里、随站 id 一起进作用域）。
  final Set<String> siteCats;

  final WhosCrawlMode mode;

  /// 按分类模式：影片库是否勾选（整站全量恒含）。
  final bool includeVideos;

  /// 排行榜勾选的子榜 slug 集。
  final Set<String> rankingSubs;

  /// 帧探索勾选的维度 slug 集。
  final Set<String> frameDims;

  /// 专题勾选的类别 slug 集（'' 表示「全部」类）。
  final Set<String> topicCats;

  /// 按女优模式：女优名（索引里的原始片段形态或用户输入的
  /// 名字，拼 URL 时统一 quote）。
  final String actressName;

  /// 页数设置：起始页从 1 起；limit 0 = 不限（全量）。
  final int videoStartPage;
  final int videoPageLimit;
  final int actressIndexStartPage;
  final int actressIndexPageLimit;

  /// 每位演员的演员页页数上限（0 = 不限）；按女优模式同样
  /// 适用。
  final int actressPageLimit;

  /// 帧每维页数上限、专题每类页数上限（0 = 不限）。
  final int framePageLimit;
  final int topicPageLimit;

  /// 并发线程数（用户令「要设置线程爬取」，鸿蒙影视线已
  /// 验同款）：跑批器同时取页的工人路数。默认 3；实际生
  /// 效值走 [effectiveThreadCount] 钳制（1–10，防手滑填
  /// 出失控并发把站点打挂或把自己限流）。只决定爬多快、
  /// 不决定爬什么——不进断点账作用域（见 scopeId）。
  final int threadCount;

  int get effectiveThreadCount =>
      threadCount < 1 ? 1 : (threadCount > 10 ? 10 : threadCount);

  /// 保存路径（空 = 默认 MYTV/db）；与导入数据库设置处同
  /// 一个值、两处同账（同一个持久化键）。
  final String saveDir;

  WhosCrawlSettings copyWith({
    String? siteId,
    Set<String>? siteCats,
    WhosCrawlMode? mode,
    bool? includeVideos,
    Set<String>? rankingSubs,
    Set<String>? frameDims,
    Set<String>? topicCats,
    String? actressName,
    int? videoStartPage,
    int? videoPageLimit,
    int? actressIndexStartPage,
    int? actressIndexPageLimit,
    int? actressPageLimit,
    int? framePageLimit,
    int? topicPageLimit,
    int? threadCount,
    String? saveDir,
  }) {
    return WhosCrawlSettings(
      siteId: siteId ?? this.siteId,
      siteCats: siteCats ?? this.siteCats,
      mode: mode ?? this.mode,
      includeVideos: includeVideos ?? this.includeVideos,
      rankingSubs: rankingSubs ?? this.rankingSubs,
      frameDims: frameDims ?? this.frameDims,
      topicCats: topicCats ?? this.topicCats,
      actressName: actressName ?? this.actressName,
      videoStartPage: videoStartPage ?? this.videoStartPage,
      videoPageLimit: videoPageLimit ?? this.videoPageLimit,
      actressIndexStartPage:
          actressIndexStartPage ?? this.actressIndexStartPage,
      actressIndexPageLimit:
          actressIndexPageLimit ?? this.actressIndexPageLimit,
      actressPageLimit: actressPageLimit ?? this.actressPageLimit,
      framePageLimit: framePageLimit ?? this.framePageLimit,
      topicPageLimit: topicPageLimit ?? this.topicPageLimit,
      threadCount: threadCount ?? this.threadCount,
      saveDir: saveDir ?? this.saveDir,
    );
  }

  /// 断点账作用域：设置（模式/勾选/范围/女优）变了就是另一
  /// 本账——完成标记只在同作用域内有效（用户 22:24 口径：
  /// 不许拿旧账冒充新范围的完成标记）。保存路径不进作用域
  /// （它只决定累积库落哪，不决定爬什么）。
  String get scopeId {
    final canonical = jsonEncode({
      'site': siteId,
      'siteCats': siteCats.toList()..sort(),
      'mode': mode.name,
      'videos': includeVideos,
      'ranking': rankingSubs.toList()..sort(),
      'frames': frameDims.toList()..sort(),
      'topics': topicCats.toList()..sort(),
      'actress': actressName.trim(),
      'vStart': videoStartPage,
      'vLimit': videoPageLimit,
      'aStart': actressIndexStartPage,
      'aLimit': actressIndexPageLimit,
      'aPageLimit': actressPageLimit,
      'fLimit': framePageLimit,
      'tLimit': topicPageLimit,
    });
    return sha1.convert(utf8.encode(canonical)).toString().substring(0, 12);
  }

  Map<String, Object?> toJson() => {
    'siteId': siteId,
    'siteCats': siteCats.toList()..sort(),
    'mode': mode.name,
    'includeVideos': includeVideos,
    'rankingSubs': rankingSubs.toList()..sort(),
    'frameDims': frameDims.toList()..sort(),
    'topicCats': topicCats.toList()..sort(),
    'actressName': actressName,
    'videoStartPage': videoStartPage,
    'videoPageLimit': videoPageLimit,
    'actressIndexStartPage': actressIndexStartPage,
    'actressIndexPageLimit': actressIndexPageLimit,
    'actressPageLimit': actressPageLimit,
    'framePageLimit': framePageLimit,
    'topicPageLimit': topicPageLimit,
    'threadCount': threadCount,
    'saveDir': saveDir,
  };

  factory WhosCrawlSettings.fromJson(Map<String, Object?> json) {
    Set<String> setOf(String key, Set<String> fallback) {
      final raw = json[key];
      if (raw is List) return {for (final v in raw) '$v'};
      return fallback;
    }

    int intOf(String key, int fallback) =>
        (json[key] as num?)?.toInt() ?? fallback;
    const defaults = WhosCrawlSettings();
    return WhosCrawlSettings(
      siteId: '${json['siteId'] ?? 'whos'}',
      siteCats: setOf('siteCats', defaults.siteCats),
      mode:
          WhosCrawlMode.values.asNameMap()[json['mode']] ?? WhosCrawlMode.full,
      includeVideos: json['includeVideos'] != false,
      rankingSubs: setOf('rankingSubs', defaults.rankingSubs),
      frameDims: setOf('frameDims', defaults.frameDims),
      topicCats: setOf('topicCats', defaults.topicCats),
      actressName: '${json['actressName'] ?? ''}',
      videoStartPage: intOf('videoStartPage', 1),
      videoPageLimit: intOf('videoPageLimit', 0),
      actressIndexStartPage: intOf('actressIndexStartPage', 1),
      actressIndexPageLimit: intOf('actressIndexPageLimit', 0),
      actressPageLimit: intOf('actressPageLimit', 0),
      framePageLimit: intOf('framePageLimit', 0),
      topicPageLimit: intOf('topicPageLimit', 0),
      threadCount: intOf('threadCount', 3),
      saveDir: '${json['saveDir'] ?? ''}',
    );
  }
}

/// 页范围展开：起始页 + 上限 → 实际页码列表（total 已知时
/// 收口）。limit 0 = 到 total 为止。
List<int> pageRange({
  required int start,
  required int limit,
  required int total,
}) {
  final from = start < 1 ? 1 : start;
  if (from > total) return const [];
  final last = limit <= 0 ? total : (from + limit - 1).clamp(from, total);
  return [for (var p = from; p <= last; p++) p];
}
