import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import '../cloud_drive/cloud_drive_client.dart';
import '../cloud_drive/cloud_drive_factory.dart';
import '../models/media_item.dart';
import '../models/playlet_comment.dart';
import '../models/series_detail.dart';
import '../pages/listen_mode_page.dart';
import '../pages/pics_viewer_page.dart';
import '../pages/kernel_player_page.dart';
import '../pages/reader_page.dart';
import '../pages/search_page.dart';
import '../pages/series_detail_page.dart';
import '../pages/site_browse_page.dart';
import 'drama_playback.dart';
import 'drama_site_content.dart';
import 'drama_site_search.dart';
import 'drama_sites.dart';
import 'engine_reading_store.dart';
import 'library_store.dart';
import 'midnight_gate.dart';
import 'player_kernel.dart';
import 'player_preferences.dart';
import 'reader_history.dart';
import 'episode_source_cache.dart';
import 'local_media_proxy.dart';
import 'nonvideo_play.dart';
import 'shelf_store.dart';
import 'site_health_tracking_client.dart';
import 'source_registry.dart';

/// 外站剧集的详情与播放入口：只用原始站点的详情页与播放页。
/// 详情页拿目录与标题封面，播放页拿选集与取流；评论与底部信息
/// 外站没有，不去原站接口取，返回空页，避免把外站 id 送去原站查。
/// 外站取流预加载：当前集解析完后，后台预取后面两集的播放地址，
///
/// 切到下一集时先命中缓存，不再等一次接口；预取失败直接丢弃，
///
/// 不影响当前播放。解析结果进进程内全局缓存
/// （DramaPlaySourceCache，键是站 + 视频 + 集，成功才缓存，10 分钟
/// 过期）：切到别的站、再切回来也不重新解析；退出进程即清空，不落盘。
/// 外来壳代理地址判定（可单测）：回环 host + 路径含 proxy，且不是
/// 本代理自己的会话地址（本代理地址也回环，但 owns 判定在前）。
bool isForeignProxyUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return false;
  if (uri.host != '127.0.0.1' && uri.host != 'localhost') return false;
  if (!uri.path.contains('proxy')) return false;
  return !LocalMediaProxy.instance.owns(url);
}

/// 外来壳代理地址解包（可单测）：从 127.0.0.1:9978/proxy 这类外壳代理
/// 地址里取出真正的上游地址；取不出（查询是不透明令牌、只能由蜘蛛
/// 自己的 localProxy 解析）时回空，调用方改走蜘蛛 localProxy 会话。
/// 常见形态：?url=、?u=、?target=、?src=、?link=、?playUrl=（值已解码
/// 一次，双重编码的再解一次），以及整个查询串本身就是一条 urlencoded
/// 上游地址；查询里带的 header/headers（JSON 对象）一并取出。
/// 注意：本函数只看查询形态，不判定是不是外来代理地址；生产调用方
/// 先过 isForeignProxyUrl 再调它，避免把正常带 url 参数的接口误解包。
({String target, Map<String, String> headers})? unwrapForeignProxyUrl(
  String url,
) {
  final uri = Uri.tryParse(url);
  if (uri == null || uri.query.isEmpty) return null;
  String? candidate;
  for (final key in const [
    'url',
    'u',
    'target',
    'src',
    'link',
    'playUrl',
    'playurl',
  ]) {
    final value = uri.queryParameters[key];
    if (value != null && value.isNotEmpty) {
      candidate = value;
      break;
    }
  }
  candidate ??= uri.query;
  var decoded = candidate;
  for (var i = 0; i < 2; i++) {
    if (decoded.contains('%3A') ||
        decoded.contains('%2F') ||
        decoded.contains('%3a') ||
        decoded.contains('%2f')) {
      try {
        decoded = Uri.decodeFull(decoded);
      } catch (_) {
        break;
      }
    } else {
      break;
    }
  }
  if (!decoded.startsWith('http://') && !decoded.startsWith('https://')) {
    return null;
  }
  final headers = <String, String>{};
  for (final key in const ['header', 'headers']) {
    final raw = uri.queryParameters[key];
    if (raw == null || raw.isEmpty) continue;
    try {
      final parsed = jsonDecode(raw);
      if (parsed is Map) {
        for (final entry in parsed.entries) {
          if (entry.value is String) {
            headers[entry.key.toString()] = entry.value as String;
          }
        }
      }
    } catch (_) {}
  }
  return (target: decoded, headers: headers);
}

/// 取流结果 → 播放器可播地址：逐条地址独立决策——外来壳代理地址先解包，
/// 解得出上游就走 /r/ 转发（带播放头与查询里的头，不再要求蜘蛛实现
/// localProxy）；解不出（不透明令牌）才走蜘蛛 localProxy 会话，蜘蛛没
/// 实现就报诚实错误；dict 头非空的直链经 /r/ 带上；其余直链原样。
/// 主地址与每个 variant 一起换，keyHex 与高度原样保留。
///
/// 混入验活的公开入口：推荐 feed 的混入取数在进卡前就要把已解析地址
/// 映射成播放器可直接用的地址（与详情页/播放页同一套映射，不另起逻辑）。
Future<DramaPlaySource> mapSitePlaySource(
  DramaSiteContentClient client,
  DramaPlaySource source,
) => _proxyIfNeeded(client, source);

Future<DramaPlaySource> _proxyIfNeeded(
  DramaSiteContentClient client,
  DramaPlaySource source,
) async {
  final proxy = LocalMediaProxy.instance;
  // /h/ 会话懒注册：只有遇到解不出上游的外来代理地址时才建。
  String? sessionUrl;
  Future<String> handlerSessionUrl() async {
    if (sessionUrl != null) return sessionUrl!;
    if (client is! LocalProxyCapable) {
      throw StateError('该站未实现本地代理，无法转接壳代理地址');
    }
    final capable = client as LocalProxyCapable;
    sessionUrl = await proxy.registerHandler(
      handler: (requestUri) async {
        final result = await capable.localProxy(requestUri);
        if (result == null) {
          throw StateError('该站未实现本地代理');
        }
        return result;
      },
    );
    return sessionUrl!;
  }

  Future<String> mapOne(String url) async {
    if (isForeignProxyUrl(url)) {
      final unwrapped = unwrapForeignProxyUrl(url);
      if (unwrapped != null) {
        final headers = {...unwrapped.headers, ...source.headers};
        return proxy.register(targetUrl: unwrapped.target, headers: headers);
      }
      final session = await handlerSessionUrl();
      final query = Uri.parse(url).query;
      return query.isEmpty ? session : '$session?$query';
    }
    if (source.headers.isNotEmpty && url.startsWith('http')) {
      return proxy.register(targetUrl: url, headers: source.headers);
    }
    return url;
  }

  // 漫画 pics://：把每张图也过一遍 mapOne——站方给的 Referer/UA
  // （如 kuaikan）本来只存在 source.headers 里，之前 parsePicsUrls
  // 只取 url 把头丢光，PicsViewerPage 拿裸 URL 直连 CDN，遇防盗链
  // 就 403/限速。有头时 mapOne 把图包进本地代理 9978（头随会话存），
  // 无头时原样返回，行为不变。
  if (source.url.startsWith('pics://')) {
    final picUrls = parsePicsUrls(source.url);
    final mapped = <String>[];
    for (final picUrl in picUrls) {
      mapped.add(await mapOne(picUrl));
    }
    return DramaPlaySource(
      url: 'pics://${mapped.join('&&')}',
      keyHex: source.keyHex,
      headers: source.headers,
      forceMpv: source.forceMpv,
      originalUrl: source.originalUrl.isNotEmpty
          ? source.originalUrl
          : source.url,
    );
  }

  final mappedUrl = await mapOne(source.url);
  final variants = <DramaPlayVariant>[];
  for (final variant in source.variants) {
    variants.add(
      DramaPlayVariant(
        name: variant.name,
        url: await mapOne(variant.url),
        keyHex: variant.keyHex,
        height: variant.height,
      ),
    );
  }
  return DramaPlaySource(
    url: mappedUrl,
    keyHex: source.keyHex,
    headers: source.headers,
    variants: variants,
    forceMpv: source.forceMpv,
    originalUrl: source.originalUrl.isNotEmpty
        ? source.originalUrl
        : source.url,
  );
}

List<SourceEntry> engineSwitchCandidates(
  List<SourceEntry> entries, {
  Set<ContentType>? types,
}) {
  return [
    for (final entry in entries)
      if (entry.enabled &&
          (types == null || types.contains(entry.contentType)) &&
          (entry.kind == SourceKind.pyImport ||
              entry.kind == SourceKind.jarImport ||
              entry.kind == SourceKind.jsImport ||
              entry.kind == SourceKind.xbpqImport ||
              entry.kind == SourceKind.legadoImport ||
              entry.extra['remoteConfigId'] != null))
        entry,
  ];
}

/// 核心阅读站的换源候选行（纯函数）：核心阅读站不在登记表里，
/// 只有 id——按 [coreReadingKinds] 的类型与 [coreReadingSiteNames]
/// 的显示名合成一行登记行同形的条目，让换源组表能把内置源与
/// 导入源一视同仁。`readingCore` 标记供取客户端时走阅读工厂
/// （与全局搜索站表 globalSearchTargets 的同款口径）。
SourceEntry coreReadingSwitchEntry(String siteId) {
  final kind = coreReadingKinds[siteId] ?? 'novel';
  return SourceEntry(
    id: siteId,
    name: coreReadingSiteNames[siteId] ?? siteId,
    kind: SourceKind.builtinDrama,
    extra: {'contentType': kind, 'readingCore': true},
  );
}

/// 分区换源候选单点（2026-12-02 用户定版「各区域的源都可以
/// 切换、各有各的源都在各自区域」）：一个区的可切换名单 =
/// 登记表候选（[engineSwitchCandidates]，按 contentType 过滤）
/// ＋核心阅读站里类型属于本区的站（按 [coreReadingKinds] 过
/// 滤，含各区内置成人源）。归属只读类型字段，两路同口径；
/// 列表显示与切换候选共用本函数，不许再各写一套。
/// 成人源不在这里过滤：与登记行一样，名字带 🔞 的行在
/// [showEngineSourceSwitch] 里统一走 MidnightGate 既有规则
/// （门开照列、门关不列，不绕锁也不在这里硬藏）。
/// 同 id 时登记行优先（核心站 id 与登记行撞名时登记行是
/// 用户可见的那一行，如红果听书与红果短剧分属两路、类型
/// 不同、不会同时进同一区名单，此处只防同区撞 id）。
List<SourceEntry> zoneSwitchCandidates(
  List<SourceEntry> entries, {
  Set<ContentType>? types,
}) {
  final out = engineSwitchCandidates(entries, types: types);
  final seen = {for (final entry in out) entry.id};
  for (final siteId in coreReadingSiteIds) {
    if (seen.contains(siteId)) continue;
    final type = ContentTypeLabel.fromKey(
      coreReadingKinds[siteId] ?? 'novel',
    );
    if (types != null && !types.contains(type)) continue;
    out.add(coreReadingSwitchEntry(siteId));
  }
  return out;
}

class _SwitchHit {
  const _SwitchHit({
    required this.siteId,
    required this.siteName,
    required this.item,
    this.readingCore = false,
  });

  final String siteId;
  final String siteName;
  final DramaSiteItem item;

  /// 命中站是核心阅读站：取客户端走阅读工厂（hongguo 这类
  /// 与视频站撞 id 的站，登记表解析会抢先拿到视频客户端）。
  final bool readingCore;
}

Future<void> showEngineSourceSwitch(
  BuildContext context, {
  required String title,
  required int currentIndex,
  required String currentSiteId,
  Set<ContentType> types = const {ContentType.mixed},
}) async {
  await MidnightGate.ensureLoaded();
  if (!context.mounted) return;
  final gateOpen = MidnightGate.activated.value;
  // 候选走分区单点 zoneSwitchCandidates：登记行＋本区核心
  // 阅读站（含内置成人源）一并进名单；成人过滤仍是下面这条
  // 既有规则（按名走 MidnightGate），两路同口径。
  final candidates =
      zoneSwitchCandidates(SourceRegistry.instance.custom, types: types)
          .where((entry) => entry.id != currentSiteId)
          .where((entry) => gateOpen || !MidnightGate.isAdultName(entry.name))
          .toList();
  // 本区没有其他可换的源就不弹（2026-12-01 用户定版）：不弹
  // 只剩「没有其他可换源的导入站」占位字的空弹窗，点按无反应。
  if (candidates.isEmpty) return;
  final hits = await showDialog<List<_SwitchHit>>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: const Text('换源'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.search),
              title: Text('原始版搜索：$title'),
              subtitle: const Text('去原始版（番茄）搜同名书'),
              onTap: () {
                Navigator.pop(dialogContext);
                Navigator.push(
                  context,
                  MaterialPageRoute<void>(
                    builder: (_) => SearchPage(initialQuery: title),
                  ),
                );
              },
            ),
            const Divider(height: 1),
            Flexible(
              child: FutureBuilder<List<_SwitchHit>>(
                future: Future.wait(
                  candidates.map((entry) async {
                    try {
                      // 核心阅读站走阅读工厂（与 openDramaSiteItem
                      // 的 readingCore 同款：撞 id 时登记表解析会
                      // 抢先拿到视频客户端）；其余走登记表解析。
                      final client = entry.extra['readingCore'] == true
                          ? readingSiteContentClient(entry.id)
                          : await SourceRegistry.instance.clientFor(entry.id);
                      if (client == null) return null;
                      final results = await client
                          .search(title)
                          .timeout(const Duration(seconds: 15));
                      if (results.isEmpty) return null;
                      return _SwitchHit(
                        siteId: entry.id,
                        siteName: entry.name,
                        item: results.first,
                        readingCore: entry.extra['readingCore'] == true,
                      );
                    } catch (_) {
                      return null;
                    }
                  }),
                ).then((rows) => rows.whereType<_SwitchHit>().toList()),
                builder: (context, snapshot) {
                  if (!snapshot.hasData) {
                    return const SizedBox(
                      height: 120,
                      child: Center(child: CircularProgressIndicator()),
                    );
                  }
                  final rows = snapshot.data!;
                  if (rows.isEmpty) {
                    return const Text('其他站没有搜到同名内容');
                  }
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    itemBuilder: (_, i) {
                      final hit = rows[i];
                      return ListTile(
                        title: Text(hit.item.title),
                        subtitle: Text(hit.siteName),
                        onTap: () => Navigator.pop(dialogContext, [hit]),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (hits == null || hits.isEmpty) return;
  final picked = hits.first;
  if (!context.mounted) return;
  await openDramaSitePlayback(
    context,
    siteId: picked.siteId,
    seriesId: picked.item.id,
    title: picked.item.title,
    cover: picked.item.cover,
    startIndex: currentIndex,
    readingCore: picked.readingCore,
  );
}

Future<void> openDramaSitePlayback(
  BuildContext context, {
  required String siteId,
  required String seriesId,
  required String title,
  required String cover,
  List<Chapter>? episodes,
  int startIndex = 0,
  SeriesDetail? initialDetail,

  /// 核心阅读站：客户端走阅读工厂，不走登记表解析（与
  /// [openDramaSiteItem] 的同名参数同款，hongguo 这类撞 id
  /// 的站登记表解析会抢先拿到视频客户端）。换源命中核心
  /// 阅读站时由 showEngineSourceSwitch 传入。
  bool readingCore = false,
}) async {
  // （2026-11-30 游戏整套删除：原影视区看片扣 20 元宝的收费点
  // 随游戏一并摘除，开播不再扣费、不再拦截。）
  final client = readingCore
      ? (readingSiteContentClient(siteId) ??
            await SourceRegistry.instance.clientFor(siteId))
      : await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  if (client == null) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('该站源当前不可用')));
    return;
  }
  final entry = SourceRegistry.instance.customById(siteId);
  // 播放页收藏与详情页收藏同规则：按站点登记的内容类型定架子，
  // 未登记的站按当前内容定（视频 video、音频 audio）。
  String shelfKind(String fallback) =>
      entry == null ? fallback : engineShelfKindFor(entry.contentType);
  // 声明类型感知分流（2026-12-03）：阅读站（核心站与登记的第三
  // 方源同口径）的取流形态由站类型定，不只看地址后缀——听书站
  // 回 m3u8/无扩展名直链、小说站回 http 正文、漫画站回图片列时，
  // 只看地址会被判成 video 送进视频播放器，原生阅读/播放面进
  // 不去。判定单点见 readingKindForSite。
  final declaredKind = readingKindForSite(siteId, entry, client: client);
  DramaSiteDetail? cachedDetail;
  Future<DramaSiteDetail> loadSiteDetail() async {
    cachedDetail ??= await client.detail(seriesId);
    return cachedDetail!;
  }

  var resolvedEpisodes = episodes;
  if (resolvedEpisodes == null) {
    try {
      final loaded = await loadSiteDetail();
      resolvedEpisodes = [
        for (final episode in loaded.episodes)
          Chapter(
            itemId: episode.videoId,
            title: episode.title,
            volumeName: '',
          ),
      ];
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              '目录加载失败：${error is StateError ? error.message : error}',
            ),
          ),
        );
      }
      return;
    }
  }
  if (resolvedEpisodes.isEmpty) return;
  final safeIndex = startIndex.clamp(0, resolvedEpisodes.length - 1);
  final chapters = resolvedEpisodes;

  Future<DramaPlaySource> resolveSource(Chapter chapter) async {
    final episode = DramaSiteEpisode(
      videoId: chapter.itemId,
      title: chapter.title,
      seriesId: seriesId,
    );
    // 解析结果跨页缓存（站 + 视频 + 集）：切到别的站、再切回来时，
    // openDramaSitePlayback 会重建、但缓存是进程内全局的，命中就不
    // 再跑 client.playSource；只缓存解析成功的原始地址，代理映射与
    // 头信息每次都重走 _proxyIfNeeded，不会丢。
    final raw = await DramaPlaySourceCache.instance.resolve(
      siteId: siteId,
      seriesId: seriesId,
      videoId: episode.videoId,
      loader: () => client.playSource(episode),
    );
    final source = await _proxyIfNeeded(client, raw);
    // 下 2 集预取的下标直接用已拿到的目录（chapters）：之前这里
    // 又调了一次 loadSiteDetail()，详情页进来时目录明明已经传进
    // 来了（episodes 参数），等于每打开一本书就把目录（小说站是整
    // 本书的章节表）白抓一遍。loadSiteDetail 只在没传目录时才走。
    final found = chapters.indexWhere((c) => c.itemId == episode.videoId);
    if (found >= 0) {
      for (var i = 1; i <= 2; i++) {
        final next = found + i;
        if (next >= chapters.length) break;
        final nextChapter = chapters[next];
        final nextEpisode = DramaSiteEpisode(
          videoId: nextChapter.itemId,
          title: nextChapter.title,
          seriesId: seriesId,
        );
        DramaPlaySourceCache.instance.prefetch(
          siteId: siteId,
          seriesId: seriesId,
          videoId: nextEpisode.videoId,
          loader: () => client.playSource(nextEpisode),
        );
      }
    }
    return source;
  }

  void saveIndex(int index) {
    unawaited(EngineReadingStore.instance.saveIndex(siteId, seriesId, index));
  }

  void addToShelf({String kind = 'book'}) {
    final item = MediaItem(
      id: 'engine:$siteId:$seriesId',
      title: title,
      cover: cover,
      author: '',
      badge: siteId.startsWith('localdb:') ? '本地库' : '',
      ep: '',
      kind: kind,
      source: 'engine:$siteId',
      seriesId: seriesId,
    );
    unawaited(
      ShelfStore.instance.add(item).then((_) {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('已加入书架')));
        }
      }),
    );
  }

  DramaPlaySource first;
  try {
    first = await resolveSource(chapters[safeIndex]);
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('取流失败：${error is StateError ? error.message : error}'),
        ),
      );
    }
    return;
  }
  if (!context.mounted) return;
  switch (classifyPlayForDeclaredKind(first.url, declaredKind)) {
    case PlayUrlKind.novel:
      final engineBookId = 'engine:$siteId:$seriesId';
      var readerStart = safeIndex;
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).load(engineBookId);
        final chapterId = saved?['chapterId']?.toString();
        final episode = num.tryParse(saved?['episode']?.toString() ?? '');
        var historyIndex = chapterId == null
            ? -1
            : chapters.indexWhere((c) => c.itemId == chapterId);
        if (historyIndex < 0 && episode != null && episode.isFinite) {
          historyIndex = episode.toInt().clamp(0, chapters.length - 1).toInt();
        }
        if (historyIndex > readerStart) readerStart = historyIndex;
      } catch (_) {}
      if (!context.mounted) return;
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ReaderPage(
            bookId: engineBookId,
            title: title,
            cover: cover,
            chapters: chapters,
            startIndex: readerStart,
            localOnly: true,
            // 正文取数：novel:// 契约形态直解（既有主路）；声明小说
            // 站回 http 正文页/纯文本时由 novelChapterText 取回归一，
            // 不再因地址形态不对被甩去视频播放器。
            chapterLoader: (chapter) async =>
                novelChapterText((await resolveSource(chapter)).url),
            shelfItem: MediaItem(
              id: engineBookId,
              title: title,
              cover: cover,
              author: '',
              badge: '',
              ep: '',
              kind: 'book',
              source: 'engine:$siteId',
              seriesId: seriesId,
            ),
            onSwitchSource: (index) => showEngineSourceSwitch(
              context,
              title: title,
              currentIndex: index,
              currentSiteId: siteId,
              types: {ContentType.novel, ContentType.mixed},
            ),
          ),
        ),
      );
      try {
        final saved = await ReaderHistory(
          LibraryStore.instance,
        ).load(engineBookId);
        final chapterId = saved?['chapterId']?.toString();
        final episode = num.tryParse(saved?['episode']?.toString() ?? '');
        var historyIndex = chapterId == null
            ? -1
            : chapters.indexWhere((c) => c.itemId == chapterId);
        if (historyIndex < 0 && episode != null && episode.isFinite) {
          historyIndex = episode.toInt().clamp(0, chapters.length - 1).toInt();
        }
        if (historyIndex >= 0) saveIndex(historyIndex);
      } catch (_) {}
    case PlayUrlKind.pics:
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => PicsViewerPage(
            seriesTitle: title,
            episodes: chapters,
            startIndex: safeIndex,
            // 图片列取数：pics:// 契约形态走既有解析；声明漫画站
            // 回 JSON 数组/&& 拼接/单图地址时由 picsUrlsForChapter
            // 归一，归一为空（网页地址等不猜图）给诚实报错。
            resolve: (chapter) async {
              final urls = picsUrlsForChapter(
                (await resolveSource(chapter)).url,
              );
              if (urls.isEmpty) {
                throw StateError('该章节图片地址为空或格式不支持');
              }
              return urls;
            },
            onIndexChanged: saveIndex,
            onAddToShelf: () => addToShelf(kind: 'manga'),
            onSwitchSource: (index) => showEngineSourceSwitch(
              context,
              title: title,
              currentIndex: index,
              currentSiteId: siteId,
              types: {ContentType.comic, ContentType.mixed},
            ),
          ),
        ),
      );
    case PlayUrlKind.audio:
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => ListenModePage(
            seriesTitle: title,
            coverUrl: cover,
            episodes: chapters,
            initialIndex: safeIndex,
            // 跳过片头/片尾按作品账：与阅读链同一身份约定。
            skipBookId: 'engine:$siteId:$seriesId',
            onAddToShelf: () => addToShelf(kind: shelfKind('audio')),
            // 听书区切换入口补齐（2026-12-02 用户定版）：阅读器/
            // 漫画查看器早有换源钮，听书播放页此前没接——同口径
            // 补上，候选走分区单点（听书区源，含内置听书源）。
            onSwitchSource: (index) => showEngineSourceSwitch(
              context,
              title: title,
              currentIndex: index,
              currentSiteId: siteId,
              types: {ContentType.audio, ContentType.mixed},
            ),
            resolveSource: (chapter) async {
              final source = await resolveSource(chapter);
              return EpisodeSource(source.url, source.keyHex);
            },
          ),
        ),
      );
    case PlayUrlKind.video:
      // 镜像批件③：首集源带 forceMpv（网盘光盘镜像/ISO/VOB）时
      // 强制 MPV 起播；只有真改道（用户所选核不是 MPV）才出声
      // 提示，不许无声换核。普通源恒按用户所选核起播、无回退。
      final forcedKernel = first.forceMpv ? PlaybackKernel.mpv : null;
      if (forcedKernel != null &&
          effectivePlaybackKernel(PlayerPreferences.kernel.value) !=
              PlaybackKernel.mpv) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('该文件需用 MPV 内核播放，已自动切换')),
        );
      }
      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (_) => KernelPlayerPage(
            bookId: seriesId,
            sourceScopeId: siteId,
            kind: 'video',
            title: title,
            cover: cover,
            eps: chapters,
            startIndex: safeIndex,
            shortSeries: true,
            forceKernel: forcedKernel,
            onAddToShelf: () => addToShelf(kind: shelfKind('video')),
            initialSeriesDetail: initialDetail,
            seriesLoader: initialDetail == null
                ? null
                : (_) async => initialDetail,
            contentLoader: (chapter) async {
              final source = await resolveSource(chapter);
              return source.toResponse();
            },
          ),
        ),
      );
  }
}

/// 站的阅读类型判定（'novel'/'comic'/'audio'，非阅读站回 null）。
/// 身份认已解析出的客户端与登记行，不认裸 id：核心阅读站的客户端
/// （[CoreReadingContentClient]，健康打点包装层先剥掉）认核心表；
/// 其余站有登记行时只认登记的 contentType（登记即该站的身份）。
/// 裸 id 查核心表会把 hongguo 这类撞 id 的短剧站误判成听书站
/// （同名核心听书站存在、但本次解析出的是视频客户端），故不查。
/// 播放分流（声明类型感知）与详情漏斗（阅读站不走影视风味）
/// 共用这一处判定。
String? readingKindForSite(
  String siteId,
  SourceEntry? entry, {
  DramaSiteContentClient? client,
}) {
  var resolved = client;
  while (resolved is SiteHealthTrackingClient) {
    resolved = resolved.inner;
  }
  if (resolved is CoreReadingContentClient) {
    return coreReadingKinds[siteId];
  }
  if (entry != null) {
    return switch (entry.contentType) {
      ContentType.novel => 'novel',
      ContentType.comic => 'comic',
      ContentType.audio => 'audio',
      _ => null,
    };
  }
  return null;
}

String engineShelfKindFor(ContentType type) {
  switch (type) {
    case ContentType.video:
      return 'video';
    case ContentType.comic:
      return 'manga';
    case ContentType.audio:
      return 'audio';
    case ContentType.music:
      return 'audio';
    default:
      return 'book';
  }
}

/// 影视区详情页分类标签点按（照原始版 fqapp：点标签 → 进标签分类
/// 列表 → 只出带这个标签的电影）：
/// * 先按标签名在本站分类里找分类 id（[findSiteCategoryIdForName]），
///   找到进本站浏览页并选中该分类，走站 `catalog` 接口拉目录；
/// * 找不到（标签不是站分类、或取分类失败、或站客户端取不到）退到
///   站源搜索，以标签为关键词只搜本站，不出空白页。
/// [client] 为空时走登记表现取；站名只作浏览页标题。
Future<void> openFilmCategoryTag(
  BuildContext context, {
  required String siteId,
  required String siteName,
  required DramaSiteContentClient? client,
  required String tag,
}) async {
  final resolvedClient =
      client ?? await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  String? categoryId;
  if (resolvedClient != null) {
    try {
      categoryId = await findSiteCategoryIdForName(resolvedClient, tag);
    } catch (_) {
      categoryId = null;
    }
  }
  if (!context.mounted) return;
  if (categoryId != null && categoryId.isNotEmpty) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SiteBrowsePage(
          siteId: siteId,
          siteName: siteName,
          client: resolvedClient,
          initialCategoryId: categoryId,
        ),
      ),
    );
    return;
  }
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SearchPage(
        initialQuery: tagSearchQuery(tag),
        initialCategory: SearchCategory.sites,
        initialSiteIds: {siteId},
      ),
    ),
  );
}

/// 片库网格点按是否走「网盘文件夹下钻」分支（纯判定，可单测）：
/// 网盘站（siteId 以 `cloud:` 开头）的条目里，文件夹条目 id 带
/// `folder:` 前缀——这类条目没有详情/播放，点按应进钉死在该
/// 文件夹上的浏览页下钻，而不是走 detail（现状会报错）。
bool isCloudFolderDrillDown(String siteId, DramaSiteItem item) =>
    siteId.startsWith('cloud:') &&
    CloudDriveContentClient.isFolderItemId(item.id);

Future<void> openDramaSiteItem(
  BuildContext context,
  String siteId,
  DramaSiteItem item, {

  /// 核心阅读站的结果：客户端走阅读工厂，不走登记表解析——`hongguo`
  /// 这个 id 视频站与听书站撞名，登记表解析会抢先拿到视频客户端。
  bool readingCore = false,
}) async {
  final client = readingCore
      ? (readingSiteContentClient(siteId) ??
            await SourceRegistry.instance.clientFor(siteId))
      : await SourceRegistry.instance.clientFor(siteId);
  if (!context.mounted) return;
  if (client == null) return;
  // 网盘文件夹下钻：文件夹条目不走详情/扣费，进钉死在该文件夹
  // 上的浏览页（rooted 客户端），标题用文件夹名，分类直接选中
  // 该文件夹；文件夹里的文件条目再点按走回本函数正常详情链。
  if (isCloudFolderDrillDown(siteId, item)) {
    final providerId = siteId.substring('cloud:'.length);
    final folderId = CloudDriveContentClient.folderCategoryOf(item.id);
    final rooted = CloudDriveFactory.rootedClient(
      providerId,
      folderId,
      rootFolderName: item.title,
    );
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SiteBrowsePage(
          siteId: siteId,
          siteName: item.title,
          client: rooted,
          initialCategoryId:
              '${CloudDriveContentClient.folderItemPrefix}$folderId',
        ),
      ),
    );
    return;
  }
  // 引擎站目录项下钻（TVBox 的 vod_tag=folder，如 whos 演员索引
  // 里的演员）：点开是把本项 id 当分类再走 catalog 出卡片列表
  // （演员→她的作品卡），不是作品详情——进下钻页出网格，
  // 网格里点普通作品再走回本函数正常详情链。
  if (item.isFolder) {
    await Navigator.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SiteFolderPage(
          siteId: siteId,
          folderId: item.id,
          title: item.title,
          client: client,
        ),
      ),
    );
    return;
  }
  final entry = SourceRegistry.instance.customById(siteId);
  // 阅读类型判定（与播放分流共用单点）：小说/漫画/听书站（含核
  // 心站与登记的第三方源）详情不走影视风味——见下方
  // siteDetailLoader 处的门。music 等其余类型不算阅读站，
  // 保持现状。
  final siteReadingKind = readingKindForSite(siteId, entry, client: client);
  // 阅读站（小说/漫画/听书）详情 extra 是空的，相关推荐没有分类
  // 信号，兜底等于白抓两次上游；影视站保持老行为。
  final isReadingSite = entry == null
      ? coreReadingKinds[siteId] == 'novel' ||
            coreReadingKinds[siteId] == 'comic' ||
            coreReadingKinds[siteId] == 'audio'
      : entry.contentType != ContentType.video &&
            entry.contentType != ContentType.mixed;
  final isEngineSite =
      siteId.startsWith('localdb:') ||
      coreReadingSiteIds.contains(siteId) ||
      (entry != null &&
          entry.kind != SourceKind.customMaccms &&
          entry.kind != SourceKind.builtinDrama);
  // （2026-11-30 游戏整套删除：原进详情页扣 20 元宝的收费点
  // 随游戏一并摘除，详情页直接打开。）
  DramaSiteDetail? cachedDetail;
  Future<DramaSiteDetail> loadSiteDetail() async {
    cachedDetail ??= await client.detail(item.id);
    return cachedDetail!;
  }

  final initialDetail = SeriesDetail(
    seriesId: item.id,
    title: item.title,
    cover: item.cover,
    episodeLabel: item.remark,
  );
  await Navigator.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => SeriesDetailPage(
        seriesId: item.id,
        kind: 'video',
        title: item.title,
        cover: item.cover,
        engineSiteId: isEngineSite ? siteId : '',
        shelfKind: entry == null
            ? switch (coreReadingKinds[siteId]) {
                'comic' => 'manga',
                'audio' => 'audio',
                'novel' => 'book',
                _ => 'video',
              }
            : engineShelfKindFor(entry.contentType),
        initialDetail: initialDetail,
        directoryLoader: (id) async {
          final loaded = await loadSiteDetail();
          return [
            [
              for (final episode in loaded.episodes)
                Chapter(
                  itemId: episode.videoId,
                  title: episode.title,
                  volumeName: '',
                ),
            ],
          ];
        },
        // 影视区详情三区（简介 / 线路 / 剧照）的数据源：与目录加载器共用
        // 同一份缓存站详情，不多请求一次。
        // 阅读站（小说/漫画/听书，核心站与第三方源同口径）不传：
        // siteDetailLoader 非空即影视风味——顶部钉视频内联播放器、
        // 选集走内联播，章节载荷被当视频播必然失败，原生阅读器/
        // 漫画查看器/听书播放页从详情页进不去（2026-12-03 三区第
        // 三方源适配定案）。不传时详情页走既有非影视风味：底栏播
        // 放钮＋选集经 onPlaySelection 回到 openDramaSitePlayback，
        // 按站类型进对应原生面。影视站行为逐字不变。
        siteDetailLoader: siteReadingKind != null
            ? null
            : (id) async {
                final loaded = await loadSiteDetail();
                return FilmSiteDetail(
                  synopsis: loaded.synopsis,
                  extra: loaded.extra,
                  stills: loaded.stills,
                );
              },
        commentLoader: (_) async => const PlayletCommentPage(),
        // 影视区非 JAV 回填：同站同名搜索（详情页提不出番号时按
        // 标题在本站搜同名条目补空缺资料）。
        siteSearchLoader: (query) => client.search(query),
        // 影视区内联播放器的取流：与整页播放器同一套站客户端取流
        // （client.playSource + 本地代理转接），内联会话的取流缓存
        // 按集去重，不重复请求。
        contentLoader: (itemId, tab) async {
          final episode = DramaSiteEpisode(
            videoId: itemId,
            title: '',
            seriesId: item.id,
          );
          final raw = await client.playSource(episode);
          final source = await _proxyIfNeeded(client, raw);
          return source.toResponse();
        },
        // 影视区相关推荐：与目录加载器共用同一份缓存站详情，不多请求
        // 一次；先按详情分类匹配同分类，取不到退本站首页。
        relatedLoader: (id) async {
          final loaded = await loadSiteDetail();
          return loadSiteRelatedItems(
            client,
            loaded,
            item.id,
            allowCatalogFallback: !isReadingSite,
          );
        },
        // 影视区相关推荐（第二块“相关推荐”）：本站首页目录；详情页里
        // 排除推荐视频区已展示的条目与当前这部。阅读站不传（详情 extra
        // 是空的，首页兜底对“相关”毫无意义，还多抓一次上游）。
        homeRelatedLoader: isReadingSite
            ? null
            : (id) async {
                final page = await client.catalog('all', 1);
                return page.items;
              },
        onOpenRelatedFilm: (related) =>
            openDramaSiteItem(context, siteId, related),
        // 影视区分类标签点按：站名取注册名（定制站）/ 站表名（内置站），
        // 查不到的站直接用站号作标题，不编假名。
        onFilmCategoryTap: (tag) => openFilmCategoryTag(
          context,
          siteId: siteId,
          siteName: entry?.name.isNotEmpty == true
              ? entry!.name
              : (allDramaSites.any((s) => s.id == siteId)
                    ? dramaSiteById(siteId).name
                    : siteId),
          client: client,
          tag: tag,
        ),
        onPlaySelection: (index, episodes, detail) => openDramaSitePlayback(
          context,
          siteId: siteId,
          seriesId: item.id,
          title: item.title,
          cover: item.cover,
          episodes: episodes,
          startIndex: index,
          initialDetail: detail,
        ),
      ),
    ),
  );
}
