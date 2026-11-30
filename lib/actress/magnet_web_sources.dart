import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../cloud_drive/cloud_115_offline.dart';
import 'actress_adapter_http.dart';
import 'actress_adapter_models.dart';
import 'actress_models.dart';
import 'javdb_api.dart';

/// 在线磁力补位（2026-11-30，镜像火蚁同名机制）：详情页磁
/// 力区在本地库（含挂载/导入）没磁力、JavDB 接口路又断着时
/// 缺的在线来源——按番号去磁力站现查现补。口径与全 App 补
/// 全链一致：只在打开某部详情时按需查这一部（不后台扫）、
/// 查到落盘复用不每次重查、失败静默但留落盘日志、查不到
/// 保持空区不编造。
///
/// 站点名单逐站实证制（报告 xiuxian_magnet_web2_20261130/
/// REPORT.md）：
/// - javpk（javpk.com）：真磁力站。搜索必须带首页表单的隐
///   藏令牌（code+hash，裸搜回空页）；文章页磁力表里磁力
///   以 base64 藏在链接 id 里。SSIS-123 实证 28 条、
///   NNOD-001 实证 9 条，全部哈希完整。
/// - 1wk（1wk.top）：与 javpk 同系的番号查询站（javlist
///   系），搜索同为隐藏令牌制；搜索直达作品详情页 /c/<令
///   牌>，详情页磁力表与 javpk 同构（Magnet-cont、base64
///   藏链），SSIS-123 实证 28 条、NNOD-001 实证 9 条；详
///   情页另带 DMM 真剧照（「预览图片」区），兼作剧照补位
///   源（见 [onewkStillsForCode]）。页面正文藏在 atob
///   base64 块里，取数后必须先解码再解析。
/// - hotbt（hotbt.org）：2026-11-30 按用户令复验，**不过、未
///   入名单**。该站是通用 BT 热门排行聚合站、不是番号磁力
///   库：无按番号搜索接口（data.php 仅日/周/月三榜、页面搜
///   索框只过滤已加载榜单、翻页密钥靠「分享给 5 个好友」
///   任务墙、补位链带不了），SSIS-123 与 NNOD-001 在三榜
///   第一页 150 条中均 0 条。该站日后开放真番号搜索再重验。
/// 新站要进名单，先按同一标准实证再加进 [magnetWebSources]。

/// 可注入取数（测试用）：给 URL 回响应文本。
typedef MagnetWebFetch = Future<String> Function(String url);

/// 在线补位到的一条磁力：链接本体 + 出处（来源标注随条目
/// 走，详情页磁力区逐条显示）。
class MagnetWebHit {
  const MagnetWebHit({
    required this.sourceId,
    required this.sourceLabel,
    required this.link,
  });

  /// 来源站 id（'javpk' / 'onewk'）。
  final String sourceId;

  /// 来源展示名（'JavPK' / '1wk'）。
  final String sourceLabel;
  final MagnetLink link;

  Map<String, dynamic> toJson() => {
    's': sourceId,
    'l': sourceLabel,
    'n': link.name,
    'u': link.url,
    'z': link.sizeLabel,
    'd': link.date,
    't': link.tags,
  };

  factory MagnetWebHit.fromJson(Map<String, dynamic> json) => MagnetWebHit(
    sourceId: (json['s'] as String?) ?? '',
    sourceLabel: (json['l'] as String?) ?? '',
    link: MagnetLink(
      name: (json['n'] as String?) ?? '',
      url: (json['u'] as String?) ?? '',
      sizeLabel: (json['z'] as String?) ?? '',
      date: (json['d'] as String?) ?? '',
      tags: [
        for (final row in (json['t'] as List?) ?? const [])
          if (row != null && row.toString().isNotEmpty) row.toString(),
      ],
    ),
  );
}

/// 一个已实证磁力站的取数路：给取数函数与番号，回这个站
/// 给这部的全部磁力（链接形态与详情页 JavDB 磁力同形）。
/// 查不到回空；真失败抛错（服务层记日志后按落空处理）。
typedef MagnetWebSourceRun =
    Future<List<MagnetLink>> Function(MagnetWebFetch fetch, String code);

class MagnetWebSource {
  const MagnetWebSource({
    required this.id,
    required this.label,
    required this.run,
  });

  final String id;
  final String label;
  final MagnetWebSourceRun run;
}

/// 已实证接入的磁力站名单（顺序即合并优先序）。
final magnetWebSources = <MagnetWebSource>[
  MagnetWebSource(id: 'javpk', label: 'JavPK', run: javpkMagnetsForCode),
  MagnetWebSource(id: 'onewk', label: '1wk', run: onewkMagnetsForCode),
];

/// 补位失败落盘日志（照 import_debug 先例）：只记站/番号/
/// 失败摘要，不记令牌。写日志本身失败静默。测试可注入
/// [magnetWebLogSink] 截获。
void Function(String line)? magnetWebLogSink;

Future<void> magnetWebFailureLog(String line) async {
  final sink = magnetWebLogSink;
  if (sink != null) {
    sink(line);
    return;
  }
  try {
    final dir = await getApplicationDocumentsDirectory();
    final file = File('${dir.path}/magnet_web_debug.log');
    await file.writeAsString(
      '${DateTime.now().toIso8601String()} $line\n',
      mode: FileMode.append,
    );
  } catch (_) {
    // 日志写不进去也保持静默：补位链的失败处理不许再生事。
  }
}

/// 默认取数：桌面 UA 直连（与 JavDB 网页路同一套头）。
Future<String> _defaultFetch(String url) {
  return ContentHttp()
      .get(
        url,
        headers: {
          'User-Agent':
              'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
              'AppleWebKit/537.36 (KHTML, like Gecko) '
              'Chrome/126.0 Safari/537.36',
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'zh-TW,zh;q=0.9,en;q=0.8',
        },
      )
      .timeout(const Duration(seconds: 25));
}

/// 在线磁力客户端：名单内各站都查、结果按 infohash 合并
/// 去重（先到先得，名单序即优先序）。单站失败只记日志、
/// 不拖垮别站与整链；整链永不抛错。
class MagnetWebClient {
  MagnetWebClient({MagnetWebFetch? fetch, List<MagnetWebSource>? sources})
    : _fetch = fetch ?? _defaultFetch,
      _sources = sources ?? magnetWebSources;

  final MagnetWebFetch _fetch;
  final List<MagnetWebSource> _sources;

  Future<List<MagnetWebHit>> searchAll(String code) async {
    final query = code.trim();
    if (query.isEmpty) return const [];
    final perSource = await Future.wait([
      for (final source in _sources) _runSource(source, query),
    ]);
    final seen = <String>{};
    final hits = <MagnetWebHit>[];
    for (var i = 0; i < _sources.length; i++) {
      for (final link in perSource[i]) {
        final hash = pan115InfoHashOf(link.url);
        if (hash.isEmpty || !seen.add(hash)) continue;
        hits.add(
          MagnetWebHit(
            sourceId: _sources[i].id,
            sourceLabel: _sources[i].label,
            link: link,
          ),
        );
      }
    }
    return hits;
  }

  Future<List<MagnetLink>> _runSource(
    MagnetWebSource source,
    String code,
  ) async {
    try {
      return await source
          .run(_fetch, code)
          .timeout(const Duration(seconds: 60));
    } catch (error) {
      unawaited(
        magnetWebFailureLog('webmagnet ${source.id} code=$code err=$error'),
      );
      return const [];
    }
  }
}

/// 补位服务（按需口径）：唯一获取入口是详情页打开时调
/// [resolveOnOpen]。正结果落盘复用、不再重查；落空/失败设
/// 重试下限（3 天内不重查同一番号）；同番号在途去重。全
/// 部操作吞错——补位永不挡详情页。
class WebMagnetSupplement {
  WebMagnetSupplement({
    MagnetWebClient? client,
    Future<SharedPreferences> Function()? prefsLoader,
    DateTime Function()? now,
  }) : _client = client ?? MagnetWebClient(),
       _prefsLoader = prefsLoader ?? SharedPreferences.getInstance,
       _now = now ?? DateTime.now;

  /// 生产单例（详情页共用一份缓存）。
  static final WebMagnetSupplement instance = WebMagnetSupplement();

  static const _prefsKey = 'magnet_web_supplement_v1';
  static const _maxRecords = 1000;
  static const _retryWindow = Duration(days: 3);

  final MagnetWebClient _client;
  final Future<SharedPreferences> Function() _prefsLoader;
  final DateTime Function() _now;

  final Map<String, List<MagnetWebHit>> _hits = {};
  final Map<String, int> _failAtMs = {};
  final Map<String, Future<List<MagnetWebHit>>> _inFlight = {};
  bool _loaded = false;
  Future<void>? _loading;

  Future<void> _ensureLoaded() {
    if (_loaded) return Future.value();
    return _loading ??= () async {
      try {
        final prefs = await _prefsLoader();
        final raw = prefs.getString(_prefsKey);
        if (raw != null && raw.isNotEmpty) {
          final doc = jsonDecode(raw);
          if (doc is Map) {
            final hits = doc['hits'];
            if (hits is Map) {
              for (final entry in hits.entries) {
                final rows = entry.value;
                if (rows is List) {
                  final parsed = [
                    for (final row in rows)
                      if (row is Map)
                        MagnetWebHit.fromJson(Map<String, dynamic>.from(row)),
                  ]..removeWhere((hit) => hit.link.url.isEmpty);
                  if (parsed.isNotEmpty) {
                    _hits[entry.key.toString()] = parsed;
                  }
                }
              }
            }
            final fails = doc['fails'];
            if (fails is Map) {
              for (final entry in fails.entries) {
                final at = (entry.value as num?)?.toInt();
                if (at != null) _failAtMs[entry.key.toString()] = at;
              }
            }
          }
        }
      } catch (_) {
        // 缓存读不到只当没有缓存，补位照常现查。
      }
      _loaded = true;
      _loading = null;
    }();
  }

  Future<void> _save() async {
    try {
      if (_hits.length > _maxRecords) {
        final keys = _hits.keys.toList()..sort((a, b) => a.compareTo(b));
        for (final old in keys.take(_hits.length - _maxRecords)) {
          _hits.remove(old);
        }
      }
      final prefs = await _prefsLoader();
      await prefs.setString(
        _prefsKey,
        jsonEncode({
          'hits': {
            for (final entry in _hits.entries)
              entry.key: [for (final hit in entry.value) hit.toJson()],
          },
          'fails': _failAtMs,
        }),
      );
    } catch (_) {
      // 写不进只丢这轮缓存，不挡任何事。
    }
  }

  bool _failIsFresh(String key) {
    final at = _failAtMs[key];
    if (at == null) return false;
    return _now().millisecondsSinceEpoch - at < _retryWindow.inMilliseconds;
  }

  /// 打开详情时按需补这一部：缓存命中直接回；失败未到期
  /// 回空不重查；其余现查名单各站、合并去重后落盘回传。
  Future<List<MagnetWebHit>> resolveOnOpen(String codeDisplay) async {
    final key = canonicalAvCodeKey(codeDisplay);
    if (key.isEmpty) return const [];
    await _ensureLoaded();
    final cached = _hits[key];
    if (cached != null) return cached;
    if (_failIsFresh(key)) return const [];
    final running = _inFlight[key];
    if (running != null) return running;
    final future = _resolve(key, codeDisplay);
    _inFlight[key] = future;
    try {
      return await future;
    } finally {
      _inFlight.remove(key);
    }
  }

  Future<List<MagnetWebHit>> _resolve(String key, String codeDisplay) async {
    List<MagnetWebHit> hits;
    try {
      hits = await _client.searchAll(codeDisplay);
    } catch (_) {
      hits = const [];
    }
    if (hits.isNotEmpty) {
      _hits[key] = hits;
      _failAtMs.remove(key);
    } else {
      _failAtMs[key] = _now().millisecondsSinceEpoch;
    }
    await _save();
    return hits;
  }
}

// ---------------------------------------------------------------------------
// 磁力表解析（javpk 文章页与 1wk 详情页同构，共用一份）
// ---------------------------------------------------------------------------

final _magnetSizePattern = RegExp(
  r'\[(\d+(?:\.\d+)?)\s*(GiB|GB|MiB|MB|TiB|TB)\]',
  caseSensitive: false,
);
final _magnetDatePattern = RegExp(
  r'\[(\d{4})-(\d{2})-(\d{2})(?:\d{2}:\d{2})?\]',
);

/// 磁力表解析（纯函数）：磁力藏在 `<table id="Magnet-cont">`
/// 各行链接的 id 里（base64 编码、内含 &amp; 转义），解码
/// 还原后逐条验真（magnet 前缀 + infohash 完整才收）。名
/// 字里的 [大小][日期] 拆进 sizeLabel/date，行内标记（字
/// 幕/高清等）进 tags。
List<MagnetLink> magnetContLinksOf(String html) {
  final table = RegExp(
    r'<table id="Magnet-cont"[^>]*>([\s\S]*?)</table>',
  ).firstMatch(html);
  if (table == null) return const [];
  final links = <MagnetLink>[];
  final seen = <String>{};
  for (final row in RegExp(
    r'<tr>([\s\S]*?)</tr>',
  ).allMatches(table.group(1)!)) {
    final body = row.group(1)!;
    final anchor = RegExp(
      r'<a id="([A-Za-z0-9+/=]{40,})"[^>]*>([\s\S]*?)</a>',
    ).firstMatch(body);
    if (anchor == null) continue;
    final magnet = _decodeMagnet(anchor.group(1)!);
    if (magnet == null) continue;
    final hash = pan115InfoHashOf(magnet);
    if (hash.isEmpty || !seen.add(hash)) continue;
    var name = javdbHtmlUnescape(
      anchor.group(2)!.replaceAll(RegExp(r'<[^>]+>'), ''),
    ).replaceAll(RegExp('[\\u200B\\u200C\\u200D\\uFEFF]'), '').trim();
    var sizeLabel = '';
    final size = _magnetSizePattern.firstMatch(name);
    if (size != null) {
      sizeLabel = '${size.group(1)}${size.group(2)}';
      name = name.replaceFirst(size.group(0)!, '');
    }
    var date = '';
    final dateMatch = _magnetDatePattern.firstMatch(name);
    if (dateMatch != null) {
      date = '${dateMatch.group(1)}${dateMatch.group(2)}${dateMatch.group(3)}';
      name = name.replaceFirst(dateMatch.group(0)!, '');
    }
    name = name.replaceAll(RegExp(r'\[\s*\]'), '').trim();
    if (name.isEmpty) name = javdbHtmlUnescape(anchor.group(2)!).trim();
    final tags = <String>[];
    final afterAnchor = body.substring(anchor.end);
    for (final span in RegExp(
      r'<span[^>]*>([^<]*)</span>',
    ).allMatches(afterAnchor)) {
      final tag = javdbHtmlUnescape(span.group(1)!).trim();
      if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
    }
    // 标记也可能在链接前的格子里（1wk 详情页实测：字幕/高
    // 清标记在行首格的 MagnetSpan 里），一并收。
    final beforeAnchor = body.substring(0, anchor.start);
    for (final span in RegExp(
      r'<span[^>]*>([^<]*)</span>',
    ).allMatches(beforeAnchor)) {
      final tag = javdbHtmlUnescape(span.group(1)!).trim();
      if (tag.isNotEmpty && !tags.contains(tag)) tags.add(tag);
    }
    links.add(
      MagnetLink(name: name, url: magnet, sizeLabel: sizeLabel, date: date, tags: tags),
    );
  }
  return links;
}

/// base64 解码 + 转义还原 + 验真：不是完整磁力回 null。
String? _decodeMagnet(String encoded) {
  try {
    var source = encoded.trim();
    while (source.length % 4 != 0) {
      source += '=';
    }
    final decoded = utf8
        .decode(base64Decode(source), allowMalformed: true)
        .replaceAll('&amp;', '&')
        .trim();
    if (!decoded.toLowerCase().startsWith('magnet:?xt=urn:btih:')) {
      return null;
    }
    if (pan115InfoHashOf(decoded).isEmpty) return null;
    return decoded;
  } catch (_) {
    return null;
  }
}

/// 搜索令牌抽取（javpk 与 1wk 同制）：搜索表单里的隐藏
/// 令牌（code+hash），裸搜回空结果页。抽不到回 null。
({String code, String hash})? magnetSearchTokenOf(String html) {
  final code = RegExp(r'name="code"\s+value="(\d+)"').firstMatch(html);
  final hash = RegExp(r'name="hash"\s+value="([0-9a-fA-F]+)"').firstMatch(html);
  if (code == null || hash == null) return null;
  return (code: code.group(1)!, hash: hash.group(1)!);
}

// ---------------------------------------------------------------------------
// JavPK（javpk.com）取数路
// ---------------------------------------------------------------------------

const javpkBaseUrl = 'https://javpk.com';

/// 搜索结果页里认亲：卡片标题以 [番号] 打头，番号等价键
/// 命中查询才认（近似番号不冒充）；回文章路径，认不到回
/// null。
String? javpkArticlePathOf(String searchHtml, String code) {
  final anchor = RegExp(
    r'''<a[^>]+href="(/article/[^"]+\.html)"[^>]*>([\s\S]*?)</a>''',
  );
  for (final match in anchor.allMatches(searchHtml)) {
    // 同一篇文章有图片链接（无文字）在前、标题链接在后，
    // 不能按路径预去重——逐个链接验标题里的 [番号]。
    final text = javdbHtmlUnescape(
      match.group(2)!.replaceAll(RegExp(r'<[^>]+>'), ''),
    ).trim();
    final bracket = RegExp(
      r'^\[\s*([A-Za-z0-9][A-Za-z0-9-]*)\s*\]',
    ).firstMatch(text);
    if (bracket == null) continue;
    if (avCodeKeysOverlap(bracket.group(1)!, code)) return match.group(1)!;
  }
  return null;
}

/// JavPK 按番号取磁力全程：首页取令牌 → 带令牌搜索认亲
/// → 文章页解磁力表。任一步落空回空（搜索/文章取不到属
/// 「没这部」；令牌抽不到是站方改版、抛错让服务层记日志）。
Future<List<MagnetLink>> javpkMagnetsForCode(
  MagnetWebFetch fetch,
  String code,
) async {
  final home = await fetch('$javpkBaseUrl/');
  final token = magnetSearchTokenOf(home);
  if (token == null) {
    throw StateError('javpk search token missing');
  }
  final searchUrl =
      '$javpkBaseUrl/search.php?s=${Uri.encodeQueryComponent(code)}'
      '&code=${token.code}&hash=${token.hash}';
  final searchHtml = await fetch(searchUrl);
  final path = javpkArticlePathOf(searchHtml, code);
  if (path == null) return const [];
  final articleHtml = await fetch('$javpkBaseUrl$path');
  return magnetContLinksOf(articleHtml);
}

// ---------------------------------------------------------------------------
// 1wk（1wk.top）取数路：磁力 + 剧照
// ---------------------------------------------------------------------------

const onewkBaseUrl = 'https://1wk.top';

/// 1wk 页面正文藏在 atob("…") 的 base64 块里（页头/导航/
/// 列表/详情全是 JS 解码后拼装），取到的原始 HTML 必须先
/// 把这些块解开拼回正文再解析。解码口径与站方 JS 一致：
/// base64 → UTF-8 文本。
String onewkDecodePayloads(String html) {
  final buffer = StringBuffer(html);
  for (final match in RegExp(
    r'atob\("([A-Za-z0-9+/=]+)"\)',
  ).allMatches(html)) {
    try {
      buffer.write('\n');
      buffer.write(utf8.decode(base64Decode(match.group(1)!)));
    } catch (_) {
      // 单块解不开就跳过，不拖垮整页解析。
    }
  }
  return buffer.toString();
}

/// 搜索结果里认亲：卡片（post grid）逐张验——卡片内（标
/// 题/封面地址）抽到的番号形与目标番号等价（avCodesMatch，
/// SSIS-00123 与 SSIS-123 同片互认）才认。认不到回 null：
/// 绝不拿「全页唯一路径」兜底借别片的详情（番号对不上就
/// 是没这部，借错片磁力比没有更糟）。回详情路径 /c/<令牌>。
String? onewkDetailPathOf(String searchHtml, String code) {
  if (canonicalAvCodeKey(code).isEmpty) return null;
  final cardAnchor = RegExp(
    r'''<a[^>]+href="(/c/[A-Za-z0-9+/=_-]+)"[^>]*>([\s\S]*?)</a>''',
  );
  final tokenPattern = RegExp(r'[A-Za-z]{2,}-?\d{2,}');
  for (final match in cardAnchor.allMatches(searchHtml)) {
    final body = javdbHtmlUnescape(match.group(2)!);
    for (final token in tokenPattern.allMatches(body)) {
      if (avCodesMatch(token.group(0)!, code)) return match.group(1)!;
    }
  }
  return null;
}

/// 详情页剧照解析（纯函数）：「预览图片」区里站方声明的
/// DMM 样品图（pics.dmm.co.jp / awsimgsrc.dmm.co.jp 的
/// jp-<序号> 图），按序号排序去重。只认这一区的 DMM 图
/// ——封面（myavimg）与相关推荐的卡图不混入。
List<String> onewkStillsOf(String detailHtml) {
  final marker = detailHtml.indexOf('预览图片');
  if (marker < 0) return const [];
  final region = detailHtml.substring(marker);
  final pattern = RegExp(
    r'https?://(?:pics\.dmm\.co\.jp|awsimgsrc\.dmm\.co\.jp)/[^\s\x22\x27<>]+?jp-(\d+)\.jpg',
  );
  final byIndex = <int, String>{};
  for (final match in pattern.allMatches(region)) {
    final index = int.tryParse(match.group(1)!);
    if (index == null) continue;
    byIndex.putIfAbsent(index, () => match.group(0)!);
  }
  final keys = byIndex.keys.toList()..sort();
  return [for (final key in keys) byIndex[key]!];
}

/// 1wk 详情页一次取全程（搜索 → 认亲 → 详情页解码正文）：
/// 磁力与剧照共用这一程，各取所需。任一步落空回 null
/// （令牌抽不到是站方改版、抛错让上层记日志）。
Future<String?> _onewkDetailHtml(MagnetWebFetch fetch, String code) async {
  final searchPage = onewkDecodePayloads(await fetch('$onewkBaseUrl/search.php'));
  final token = magnetSearchTokenOf(searchPage);
  if (token == null) {
    throw StateError('onewk search token missing');
  }
  final searchUrl =
      '$onewkBaseUrl/search.php?s=${Uri.encodeQueryComponent(code)}'
      '&code=${token.code}&hash=${token.hash}';
  final searchHtml = onewkDecodePayloads(await fetch(searchUrl));
  final path = onewkDetailPathOf(searchHtml, code);
  if (path == null) return null;
  return onewkDecodePayloads(await fetch('$onewkBaseUrl$path'));
}

/// 1wk 按番号取磁力：详情页磁力表与 javpk 同构，共用解析。
Future<List<MagnetLink>> onewkMagnetsForCode(
  MagnetWebFetch fetch,
  String code,
) async {
  final detail = await _onewkDetailHtml(fetch, code);
  if (detail == null) return const [];
  return magnetContLinksOf(detail);
}

/// 1wk 按番号取剧照（剧照补位链尾部来源）：详情页「预览
/// 图片」区的 DMM 真剧照；没这部/没剧照回空。
Future<List<String>> onewkStillsForCode(
  MagnetWebFetch fetch,
  String code,
) async {
  final detail = await _onewkDetailHtml(fetch, code);
  if (detail == null) return const [];
  return onewkStillsOf(detail);
}

/// 剧照补位生产入口（详情页剧照链尾调用）：默认取数现查
/// 1wk；整链吞错回空、失败记日志——补图永不挡页。
Future<List<String>> onewkStillsSupplement(String code) async {
  try {
    return await onewkStillsForCode(_defaultFetch, code)
        .timeout(const Duration(seconds: 60));
  } catch (error) {
    unawaited(magnetWebFailureLog('onewk stills code=$code err=$error'));
    return const [];
  }
}
