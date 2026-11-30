// 女优头像多地址兜底（2026-11-29 用户令「女优头像地址能不能
// 多地址，很多头像打不开」）。
//
// 查实账（2026-11-29，母库与瘦身库同构）：actresses.avatar
// 一列一地址，32,276 位女优里 26,305 位有地址（81.5%），只
// 两家图床——v.hersav.me 20,903 条、c0.jdbstatic.com 5,401
// 条。本机经代理小样本探活两家各 3 条全 200，但单张 9–13
// 秒（hersav 的 _hd 图约 350KB 一张），真机网络更差时单地
// 址一撞死就只剩占位。更硬的一条：jdbstatic 的字节带 XOR
// 加密，普通 Image.network 解不出——旧实现里名单卡、排行
// 榜、详情页演员卡全走 Image.network，这 5,401 人的头像在
// 那些位置**必然**打不开（只有走 JavdbImage 的两处能出）。
//
// 本文件给全应用一个共用入口：
// - 候选链：上次成功地址（缓存）→ 调用方给的地址（一般是
//   库里地址）→ JavDB 同名女优头像（现成 actors 接口按名
//   匹配）→ 潮流名册同名头像（现成 actors.json 按名匹配）；
//   每条 jdbstatic 地址后紧跟一条潮流同人镜像（潮流站自有
//   回落地址口径、全量名册实测 id 与图文件同名，见
//   chaoliuMirrorAvatarUrl）。候选只来自真实取数与站方自
//   有回落口径，不拼造地址、不编不存在的镜像域名。
// - 加载走字节通道（ContentHttp 取字节 → JavDB 解密判定
//   → 魔数校验），与 JavdbImage 同一条路：jdbstatic 能解、
//   hersav 透传；取不到、字节不是图、图组件解码失败都算
//   失败，自动换下一个候选，全失败才出占位。
// - 成功地址按女优归一名字落盘缓存（独立小存储，照
//   ActressLineCache 的做法，不写共享库本体），下次直用；
//   名单卡、女优页、轮播三处共用同一份成功账与进程内字节
//   缓存——一处验证成功的地址，别处直接用，不许各处各撞
//   一次运气（2026-11-29 真机证据：同一女优在两张截图里
//   一会儿出一会儿空，就是旧实现各卡各加载、败一次就当
//   没头像）。
// - 失败分两等（同上真机证据的口径）：瞬时失败（超时、
//   连接重置、5xx、回的不是图）先同地址重试一次，还败只
//   换下一个候选、**不记黑名单**（好地址不许被一时网络抖
//   动冤杀）；硬失败（HTTP 404/410、域名解析不到、图字节
//   本身解不出图）才记 6 小时黑名单，时限内不重撞（名单
//   一翻页几百张卡，不许每次进页面都重撞真死地址）。
import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_adapter_http.dart';
import 'actress_json_fallback.dart' show normalizeActressJsonName;
import 'actress_models.dart' show RosterPerson, isLoadableAvatarUrl;
import 'actress_roster_sources.dart';
import 'javdb_api.dart';

typedef AvatarStoreRead = Future<String?> Function();
typedef AvatarStoreWrite = Future<void> Function(String value);

/// 原始字节取数（未解密）：测试注入假实现，生产走 ContentHttp。
typedef AvatarRawFetch = Future<Uint8List> Function(String url);

/// 按名头像表取数：归一名字 → 头像地址（测试注入，生产走
/// JavDB actors 接口 / 潮流名册）。
typedef AvatarNameMapFetch = Future<Map<String, String>> Function();

/// 头像字节处理：JavDB 加密字节先解密，再验图片魔数；不是
/// 图（盾页 HTML、坏字节、解密没对上）回 null，调用方据此
/// 判失败换下一个候选。
Uint8List? decodeAvatarBytes(Uint8List raw) {
  if (raw.isEmpty) return null;
  final decoded = javdbDecryptImageBytes(raw);
  return _looksLikeImage(decoded) ? decoded : null;
}

bool _looksLikeImage(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
    return true; // JPEG
  }
  if (b.length >= 4 &&
      b[0] == 0x89 &&
      b[1] == 0x50 &&
      b[2] == 0x4E &&
      b[3] == 0x47) {
    return true; // PNG
  }
  if (b.length >= 4 &&
      b[0] == 0x47 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x38) {
    return true; // GIF8
  }
  if (b.length >= 12 &&
      b[0] == 0x52 &&
      b[1] == 0x49 &&
      b[2] == 0x46 &&
      b[3] == 0x46 &&
      b[8] == 0x57 &&
      b[9] == 0x45 &&
      b[10] == 0x42 &&
      b[11] == 0x50) {
    return true; // WebP
  }
  if (b.length >= 2 && b[0] == 0x42 && b[1] == 0x4D) return true; // BMP
  return false;
}

/// 头像成功/失败账：独立小存储（SharedPreferences 一个键的
/// JSON），不写进双边共享的合并库本体。后端可注入（测试用
/// 内存后端），生产走 SharedPreferences。全部操作串行、吞
/// 错：缓存读写坏了只当没缓存，绝不挡头像显示。
class ActressAvatarStore {
  ActressAvatarStore({AvatarStoreRead? read, AvatarStoreWrite? write, this.clock})
    : _read = read ?? _prefsRead,
      _write = write ?? _prefsWrite;

  static const storageKey = 'actress_avatar_store_v1';

  /// 成功账封顶（按最近成功时间淘汰最旧的）。
  static const maxGoodEntries = 800;

  /// 黑名单封顶（按到期时间淘汰最早到期的）。
  static const maxBadEntries = 1200;

  /// 失败地址黑名单时限：6 小时内不重撞。
  static const badTtlMs = 6 * 60 * 60 * 1000;

  final AvatarStoreRead _read;
  final AvatarStoreWrite _write;

  /// 时间源（测试可注入假时钟）；为空用系统时间。
  final DateTime Function()? clock;

  Future<void> _tail = Future.value();
  Map<String, ({String url, int at})>? _good;
  Map<String, int>? _bad;

  static Future<String?> _prefsRead() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(storageKey);
  }

  static Future<void> _prefsWrite(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, value);
  }

  int get _nowMs => (clock?.call() ?? DateTime.now()).millisecondsSinceEpoch;

  Future<T> _serialized<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then<void>((_) {}, onError: (_) {});
    return run;
  }

  Future<void> _ensureLoaded() async {
    if (_good != null) return;
    _good = {};
    _bad = {};
    try {
      final raw = await _read();
      if (raw == null || raw.isEmpty) return;
      final json = jsonDecode(raw);
      if (json is! Map) return;
      final good = json['good'];
      if (good is Map) {
        for (final entry in good.entries) {
          final row = entry.value;
          if (row is Map) {
            final url = row['u']?.toString() ?? '';
            final at = (row['t'] as num?)?.toInt() ?? 0;
            if (isLoadableAvatarUrl(url)) {
              _good![entry.key.toString()] = (url: url, at: at);
            }
          }
        }
      }
      final bad = json['bad'];
      if (bad is Map) {
        for (final entry in bad.entries) {
          final until = (entry.value as num?)?.toInt() ?? 0;
          if (until > 0) _bad![entry.key.toString()] = until;
        }
      }
    } catch (_) {
      _good = {};
      _bad = {};
    }
  }

  Future<void> _persist() async {
    try {
      await _write(
        jsonEncode({
          'good': {
            for (final entry in _good!.entries)
              entry.key: {'u': entry.value.url, 't': entry.value.at},
          },
          'bad': _bad,
        }),
      );
    } catch (_) {
      // 写不进只当没缓存。
    }
  }

  /// 某位女优上次真正加载成功的地址；没有回 null。
  Future<String?> goodUrlFor(String nameKey) => _serialized(() async {
    if (nameKey.isEmpty) return null;
    await _ensureLoaded();
    return _good![nameKey]?.url;
  });

  /// 当前还在黑名单时限内的地址集合（顺手清掉已过期的）。
  Future<Set<String>> badUrls() => _serialized(() async {
    await _ensureLoaded();
    final now = _nowMs;
    _bad!.removeWhere((_, until) => until <= now);
    return {..._bad!.keys};
  });

  /// 记一次加载成功：这位女优以后直用这个地址；该地址若在
  /// 黑名单里一并摘掉（它活过来了）。
  Future<void> recordGood(String nameKey, String url) => _serialized(() async {
    if (nameKey.isEmpty || !isLoadableAvatarUrl(url)) return;
    await _ensureLoaded();
    var changed = false;
    final existing = _good![nameKey];
    if (existing == null || existing.url != url) {
      _good![nameKey] = (url: url, at: _nowMs);
      changed = true;
    }
    if (_bad!.remove(url) != null) changed = true;
    if (_good!.length > maxGoodEntries) {
      final keysByAge = _good!.entries.toList()
        ..sort((a, b) => a.value.at.compareTo(b.value.at));
      for (final stale in keysByAge.take(_good!.length - maxGoodEntries)) {
        _good!.remove(stale.key);
      }
      changed = true;
    }
    if (changed) await _persist();
  });

  /// 记一次硬失败：地址进黑名单，时限内不再试它。只许硬
  /// 失败调用（判定口径在 ActressAvatarImage 的取数层）：
  /// 瞬时失败不许记进来，免得把好地址冤杀。
  Future<void> recordBad(String url) => _serialized(() async {
    if (!isLoadableAvatarUrl(url)) return;
    await _ensureLoaded();
    _bad![url] = _nowMs + badTtlMs;
    if (_bad!.length > maxBadEntries) {
      final keysByExpiry = _bad!.entries.toList()
        ..sort((a, b) => a.value.compareTo(b.value));
      for (final stale in keysByExpiry.take(_bad!.length - maxBadEntries)) {
        _bad!.remove(stale.key);
      }
    }
    await _persist();
  });
}

/// 潮流同人镜像地址：jdbstatic 头像 `/avatars/<两码>/<stem>`
/// 与潮流演员 id 同名——潮流名册全量实测（5,408 人）：id 与
/// 图文件 stem 一致 5,038 人，其余 370 人用的是共用无名占
/// 位图（/images/actor_unknow.jpg，不走 /avatars/ 路径、不
/// 在此列）；潮流站自有回落地址就是 `$webBase/jp/av/<id>.jpg`
/// （parseChaoliuRoster 既有口径，本批实测多例回 200 真图，
/// 含 jdbstatic 直连 403 的男优同人图）。故任意一条
/// jdbstatic 头像都能配出一条**不同图床**的候选；镜像站没
/// 这张图时回的是 HTML 页（200），魔数校验会拦下、不会冒
/// 充头像。非 jdbstatic 地址或路径不对的一律回 null。
String? chaoliuMirrorAvatarUrl(String url) {
  if (!javdbIsImageUrl(url)) return null;
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return null;
  final segments = uri.pathSegments;
  if (segments.length != 3 || segments[0] != 'avatars') return null;
  final file = segments[2];
  final dot = file.lastIndexOf('.');
  if (dot <= 0) return null;
  final stem = file.substring(0, dot);
  if (stem.isEmpty) return null;
  return '${ChaoliuRosterSource.webBase}/jp/av/$stem.jpg';
}

/// 头像候选解析：候选链的组装与按名追加来源。生产单例共用
/// （JavDB/潮流按名表全进程只拉一次、多卡共享），测试可注
/// 入假的 store 与按名表。
class ActressAvatarResolver {
  ActressAvatarResolver({
    ActressAvatarStore? store,
    AvatarNameMapFetch? javdbMapFetch,
    AvatarNameMapFetch? chaoliuMapFetch,
  }) : store = store ?? ActressAvatarStore(),
       _javdbMapFetch = javdbMapFetch,
       _chaoliuMapFetch = chaoliuMapFetch;

  static final ActressAvatarResolver instance = ActressAvatarResolver();

  final ActressAvatarStore store;
  final AvatarNameMapFetch? _javdbMapFetch;
  final AvatarNameMapFetch? _chaoliuMapFetch;

  Future<Map<String, String>>? _javdbMap;
  Future<Map<String, String>>? _chaoliuMap;

  /// 首选候选：上次成功地址（未被拉黑）排第一，其后是调用
  /// 方给的地址；每条 jdbstatic 地址紧跟其潮流镜像候选
  /// （[chaoliuMirrorAvatarUrl]）；去重、只收「像能加载」
  /// 的、黑名单内的跳过（时限内不重撞——候选全被拉黑时返
  /// 回空表，组件直接出占位，等时限过了再试）。
  Future<List<String>> primaryCandidates({
    required String name,
    required List<String> urls,
  }) async {
    final bad = await store.badUrls();
    final out = <String>[];
    void add(String raw) {
      final url = raw.trim();
      if (!isLoadableAvatarUrl(url)) return;
      if (bad.contains(url)) return;
      if (!out.contains(url)) out.add(url);
      final mirror = chaoliuMirrorAvatarUrl(url);
      if (mirror != null && !bad.contains(mirror) && !out.contains(mirror)) {
        out.add(mirror);
      }
    }

    final key = normalizeActressJsonName(name);
    if (key.isNotEmpty) {
      final good = await store.goodUrlFor(key);
      if (good != null) add(good);
    }
    for (final url in urls) {
      add(url);
    }
    return out;
  }

  /// 追加候选：JavDB 同名头像在前、潮流同名头像接后（按归
  /// 一名字精确匹配，对不上不硬塞）；排除已试过的与黑名单
  /// 内的。两张按名表都是懒拉、全进程共享一份、失败回空。
  Future<List<String>> lookupCandidates(
    String name, {
    Set<String> exclude = const {},
  }) async {
    final key = normalizeActressJsonName(name);
    if (key.isEmpty) return const [];
    final bad = await store.badUrls();
    final out = <String>[];
    void add(String? raw) {
      if (raw == null) return;
      final url = raw.trim();
      if (!isLoadableAvatarUrl(url)) return;
      if (bad.contains(url) || exclude.contains(url)) return;
      if (!out.contains(url)) out.add(url);
      final mirror = chaoliuMirrorAvatarUrl(url);
      if (mirror != null &&
          !bad.contains(mirror) &&
          !exclude.contains(mirror) &&
          !out.contains(mirror)) {
        out.add(mirror);
      }
    }

    final javdb = await _javdbNameMap();
    add(javdb[key]);
    final chaoliu = await _chaoliuNameMap();
    add(chaoliu[key]);
    return out;
  }

  Future<Map<String, String>> _javdbNameMap() =>
      _javdbMap ??= _safeMap(_javdbMapFetch ?? _fetchJavdbNameMap);

  Future<Map<String, String>> _chaoliuNameMap() =>
      _chaoliuMap ??= _safeMap(_chaoliuMapFetch ?? _fetchChaoliuNameMap);

  Future<Map<String, String>> _safeMap(AvatarNameMapFetch fetch) async {
    try {
      return await fetch();
    } catch (_) {
      return const {};
    }
  }

  /// JavDB 按名表：现成 actors 接口前 3 页（与排行榜/轮播
  /// 同一取数口径），归一名字 → 头像地址，同名只留第一条。
  static Future<Map<String, String>> _fetchJavdbNameMap() async {
    final client = JavdbApiClient();
    final out = <String, String>{};
    for (var page = 1; page <= 3; page++) {
      final rows = await client.actors(page: page);
      if (rows.isEmpty) break;
      for (final actor in rows) {
        final key = normalizeActressJsonName(actor.name);
        if (key.isEmpty || !isLoadableAvatarUrl(actor.avatarUrl)) continue;
        out.putIfAbsent(key, () => actor.avatarUrl.trim());
      }
    }
    return out;
  }

  /// 潮流按名表：现成名册接口一页全量（actors.json），归一
  /// 名字 → 头像地址，同名只留第一条。
  static Future<Map<String, String>> _fetchChaoliuNameMap() async {
    final page = await ChaoliuRosterSource().fetchRosterPage(
      1,
      fetch: actressDefaultFetch(ContentHttp()),
    );
    final out = <String, String>{};
    for (final RosterPerson person in page.persons) {
      final key = normalizeActressJsonName(person.name);
      if (key.isEmpty || !isLoadableAvatarUrl(person.avatarUrl)) continue;
      out.putIfAbsent(key, () => person.avatarUrl.trim());
    }
    return out;
  }
}

/// 生产取字节：与 JavdbImage 同一条路（ContentHttp 取字节，
/// JavDB 图床带 Referer，20 秒超时）；解密判定在
/// [decodeAvatarBytes] 里做。
Future<Uint8List> _defaultRawFetch(String url) {
  return ContentHttp().getBytes(
    url,
    headers: javdbIsImageUrl(url)
        ? const {'Referer': '$javdbApiBase/'}
        : const {},
    timeout: const Duration(seconds: 20),
  );
}

/// 取回的字节解不出图（盾页 HTML、坏字节）：不是异常路
/// 径，单独标记，失败分类时按瞬时失败处理（盾是一时的）。
class _AvatarNotImage implements Exception {
  const _AvatarNotImage();
}

/// 硬失败判定：只有「地址本身没了/到不了」才算——HTTP
/// 404/410（ContentHttp 的失败文案带状态码）、域名解析失
/// 败（SocketException 的 Failed host lookup）。其余一律
/// 瞬时失败：超时、连接重置、5xx、403、回的不是图。
bool _isHardAvatarFailure(Object? error) {
  if (error == null || error is _AvatarNotImage) return false;
  if (error is SocketException) {
    return error.message.contains('Failed host lookup');
  }
  return RegExp(r'返回\s*(404|410)\b').hasMatch(error.toString());
}

/// 共用头像图：按候选链逐个试，第一个真解出图的用它并记
/// 成功账；单个候选的瞬时失败先同地址重试一次、硬失败才
/// 记黑名单（口径见文件头）；首选候选耗尽后按名字去
/// JavDB/潮流追加候选（[lookup] 关掉时不追加）；全失败
/// 显示 [placeholder]（加载中也显示它，与旧口径一致）。
/// 进程内字节缓存与 JavdbImage 同做法，按地址全应用共享。
class ActressAvatarImage extends StatefulWidget {
  const ActressAvatarImage({
    super.key,
    required this.name,
    required this.candidates,
    required this.placeholder,
    this.fit = BoxFit.cover,
    this.lookup = true,
    this.resolver,
    this.fetchBytes,
  });

  /// 女优名：成功账与按名追加候选都按它归一匹配。
  final String name;

  /// 调用方给的首选地址（一般是库里地址），可空。
  final List<String> candidates;

  /// 加载中/全失败时显示的占位（各调用点自己的样式）。
  final Widget placeholder;

  final BoxFit fit;

  /// 首选候选耗尽后要不要按名追加 JavDB/潮流候选。
  final bool lookup;

  /// 测试注入：候选解析器（带假 store/假按名表）。
  final ActressAvatarResolver? resolver;

  /// 测试注入：原始字节取数。
  final AvatarRawFetch? fetchBytes;

  static final _memoryCache = <String, Uint8List>{};
  static const _memoryCacheCap = 256;

  @override
  State<ActressAvatarImage> createState() => _ActressAvatarImageState();
}

class _ActressAvatarImageState extends State<ActressAvatarImage> {
  Uint8List? _bytes;
  String _currentUrl = '';
  List<String> _queue = const [];
  final _tried = <String>{};
  bool _primed = false;
  bool _lookupDone = false;
  int _run = 0;

  ActressAvatarResolver get _resolver =>
      widget.resolver ?? ActressAvatarResolver.instance;

  @override
  void initState() {
    super.initState();
    _restart();
  }

  @override
  void didUpdateWidget(ActressAvatarImage old) {
    super.didUpdateWidget(old);
    if (old.name != widget.name ||
        !_sameUrls(old.candidates, widget.candidates)) {
      _restart();
    }
  }

  static bool _sameUrls(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  void _restart() {
    _run++;
    _bytes = null;
    _currentUrl = '';
    _queue = const [];
    _tried.clear();
    _primed = false;
    _lookupDone = false;
    unawaited(_pump(_run));
  }

  Future<void> _pump(int run) async {
    if (!_primed) {
      _primed = true;
      final primary = await _resolver.primaryCandidates(
        name: widget.name,
        urls: widget.candidates,
      );
      if (!mounted || run != _run) return;
      _queue = [...primary];
    }
    while (_queue.isNotEmpty) {
      final url = _queue.removeAt(0);
      if (!_tried.add(url)) continue;
      _currentUrl = url;
      final cached = ActressAvatarImage._memoryCache[url];
      if (cached != null) {
        _show(run, url, cached);
        return;
      }
      final decoded = await _loadWithRetry(run, url);
      if (!mounted || run != _run) return;
      if (decoded != null) {
        _putMemory(url, decoded);
        _show(run, url, decoded);
        return;
      }
    }
    if (!_lookupDone) {
      _lookupDone = true;
      if (widget.lookup && widget.name.trim().isNotEmpty) {
        final extra = await _resolver.lookupCandidates(
          widget.name,
          exclude: _tried,
        );
        if (!mounted || run != _run) return;
        if (extra.isNotEmpty) {
          _queue = [...extra];
          unawaited(_pump(run));
          return;
        }
      }
    }
    // 候选全耗尽：占位继续显示（build 里 _bytes 为空即占位）。
  }

  /// 取一个候选地址（见文件头失败口径）：瞬时失败同地址
  /// 再试一次（短歇 600ms）；硬失败不重试、记黑名单；瞬
  /// 时失败两次都没成只回 null 换下一个候选，不记黑名单。
  Future<Uint8List?> _loadWithRetry(int run, String url) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
        if (!mounted || run != _run) return null;
      }
      Object? error;
      Uint8List? decoded;
      try {
        final raw = await (widget.fetchBytes ?? _defaultRawFetch)(url);
        decoded = decodeAvatarBytes(raw);
        if (decoded == null) error = const _AvatarNotImage();
      } catch (e) {
        error = e;
      }
      if (decoded != null) return decoded;
      if (!mounted || run != _run) return null;
      if (_isHardAvatarFailure(error)) {
        unawaited(_resolver.store.recordBad(url));
        return null;
      }
      // 瞬时失败：循环回同地址再试一次（attempt 0 → 1）。
    }
    return null;
  }

  void _show(int run, String url, Uint8List bytes) {
    if (!mounted || run != _run) return;
    unawaited(
      _resolver.store.recordGood(normalizeActressJsonName(widget.name), url),
    );
    setState(() => _bytes = bytes);
  }

  static void _putMemory(String url, Uint8List bytes) {
    final cache = ActressAvatarImage._memoryCache;
    cache[url] = bytes;
    while (cache.length > ActressAvatarImage._memoryCacheCap) {
      cache.remove(cache.keys.first);
    }
  }

  /// 图组件真解码失败（魔数过了但字节内容坏）：同地址重
  /// 取只会拿回同一份坏字节，按硬失败记黑名单、撤下，接
  /// 着试后面的候选——判定走组件错误回调，不
  /// 是只拼地址列表摆着。
  void _onDisplayError() {
    if (_bytes == null || _currentUrl.isEmpty) return;
    final url = _currentUrl;
    ActressAvatarImage._memoryCache.remove(url);
    unawaited(_resolver.store.recordBad(url));
    setState(() => _bytes = null);
    unawaited(_pump(_run));
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _bytes;
    if (bytes != null) {
      return Image.memory(
        bytes,
        fit: widget.fit,
        errorBuilder: (_, _, _) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _onDisplayError();
          });
          return SizedBox.expand(child: widget.placeholder);
        },
      );
    }
    return SizedBox.expand(child: widget.placeholder);
  }
}
