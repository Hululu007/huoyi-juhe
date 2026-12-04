/// 网盘刮削编排服务：识别 → 查缓存 → 按分型站点链逐站
/// 回退 → 字段级合并 → 成功门槛判定 → 落缓存 → 分类。
///
/// 纪律（调查 §4.5/§4.6 与用户令）：
/// - 单站限速：同站两次请求间隔不低于设置档（JavDB 2 秒
///   防封 IP）；失败重试有上限（适配器抛错才重试，查不到
///   不重试、不空打站点）；
/// - 增量刮：正记录认住不按龄过期（2026-12-04 修复
///   批：旧口径正缓存满 30 天整链重刮，用户报「过段时
///   间又被重新刮」）——只认源文件指纹：调用方给出指
///   纹（大小＋修改时间）且与记录所存指纹对不上，才
///   判源文件已变、允许重刮；指纹未知（页面路径）一
///   律认住。负缓存仍 6 小时内不重试；手动重刮
///   （force）绕过缓存；
/// - 刮成即停：合并结果封面＋标题齐（成功门槛）立刻停链，
///   不再打扰后面的站；
/// - 成人链总开关关时，番号/无码/FC2/cid/国产型直接落
///   未刮（不发任何请求），影视型不受影响。
library;

import 'dart:async';

import 'pan_scrape_adapter.dart';
import 'pan_scrape_adapters_impl.dart';
import 'pan_scrape_archive.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_models.dart';
import 'pan_scrape_settings.dart';

/// 女优头像补数（合并后按名补缺，测试注入点）。
typedef PanAvatarFiller = Future<String> Function(String name);

/// 一次刮削的结局。
class PanScrapeOutcome {
  const PanScrapeOutcome({
    required this.identity,
    required this.meta,
    required this.complete,
    required this.categoryId,
    required this.fromCache,
    required this.visitedSites,
    this.chainErrored = false,
    this.siteCategory = '',
  });

  final PanScrapeIdentity identity;

  /// 合并后的元数据；全链落空为 null。
  final PanScrapedMeta? meta;

  /// 是否刮成（成功门槛：封面＋标题齐）。
  final bool complete;

  /// 归档分类 id（pan_scrape_archive 定稿名单）。
  final String categoryId;

  /// 源站分类名（meta.genres 首项逐字，源站给才有；
  /// 记录分类展示/墙面分组以它为准，空＝源站没给、由
  /// categoryId 的本地推断补缺，2026-12-02 分类口径批）。
  final String siteCategory;

  final bool fromCache;

  /// 本次实际打过的站（记账/排障用）。
  final List<String> visitedSites;

  /// 本次链上有没有站是「抛错重试用尽」而非「查不到」：
  /// 后台队列判「终局未识别」时用——抛错不算链走完，
  /// 不能据此判广告（2026-11-29 广告处置口径）。
  final bool chainErrored;
}

class PanScrapeService {
  PanScrapeService({
    required this.settings,
    PanScrapeDeps? deps,
    Map<String, PanScrapeAdapter>? adapters,
    PanScrapeCache? cache,
    PanAvatarFiller? avatarFiller,
    Future<void> Function(Duration)? sleeper,
    int Function()? nowMs,
  }) : deps = deps ?? PanScrapeDeps(),
       adapters = adapters ?? panBuildAdapters(),
       cache =
           cache ?? PanScrapePrefsCache(maxEntries: settings.maxCacheEntries),
       _avatarFiller = avatarFiller,
       _sleeper = sleeper ?? ((d) => Future<void>.delayed(d)),
       _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final PanScrapeSettings settings;
  final PanScrapeDeps deps;
  final Map<String, PanScrapeAdapter> adapters;
  final PanScrapeCache cache;
  final PanAvatarFiller? _avatarFiller;
  final Future<void> Function(Duration) _sleeper;
  final int Function() _nowMs;

  final _lastHitMs = <String, int>{};
  final _siteLocks = <String, Future<void>>{};

  bool get _adultAllowed => settings.adultChainEnabled;

  bool _isAdultKind(PanScrapeKind kind) => kind != PanScrapeKind.film;

  /// 刮一个条目。[itemKey] 是网盘条目唯一键（providerId|
  /// 条目 id），缓存按它与识别钥匙双索引。
  /// [fileSizeBytes]/[fileModifiedMs] 是源文件当前指纹
  /// （0 = 调用方拿不到）：与正记录所存指纹都已知且对
  /// 不上时，才判源文件本体已变、放行重刮。
  Future<PanScrapeOutcome> scrape(
    PanScrapeIdentity identity, {
    required String itemKey,
    bool force = false,
    int fileSizeBytes = 0,
    int fileModifiedMs = 0,
  }) async {
    // 成人链总开关：关了就不刮成人型（不发请求、不写负
    // 缓存——开关重开后应能立即刮）。
    if (_isAdultKind(identity.kind) && !_adultAllowed) {
      return PanScrapeOutcome(
        identity: identity,
        meta: null,
        complete: false,
        categoryId: 'unidentified',
        fromCache: false,
        visitedSites: const [],
      );
    }

    if (!force) {
      // 已刮判定（2026-12-04 修复批）：正记录不再按龄过
      // 期。按条目键命中的正记录先过指纹关——记录指纹
      // 与当前文件指纹都已知且对不上，才是源文件本体
      // 变了、放行重刮；其余（相同/任一未知）一律认
      // 住。按识别钥匙命中的是同作品在别处的记录，指
      // 纹是那个文件的、不拿来比本文件，正记录直接认。
      // 负记录不是成果，仍按 6 小时时限重试。
      final itemRecord = await cache.byItem(itemKey);
      if (itemRecord != null && !itemRecord.isNegative) {
        if (!_fingerprintDiffers(
          itemRecord,
          fileSizeBytes: fileSizeBytes,
          fileModifiedMs: fileModifiedMs,
        )) {
          return _outcome(
            identity,
            itemRecord.meta,
            fromCache: true,
            visited: const [],
          );
        }
        // 指纹实锤变了：不认旧记录，往下走真链重刮。
      } else {
        final identityRecord = itemRecord == null
            ? await cache.byIdentity(identity.stableKey)
            : null;
        if (identityRecord != null && !identityRecord.isNegative) {
          return _outcome(
            identity,
            identityRecord.meta,
            fromCache: true,
            visited: const [],
          );
        }
        final negative = itemRecord ?? identityRecord;
        if (negative != null &&
            negative.isNegative &&
            _nowMs() - negative.atMs <
                settings.negativeCacheTtl.inMilliseconds) {
          return _outcome(identity, null, fromCache: true, visited: const []);
        }
      }
    }

    final chain = settings.chainFor(identity.chainKey);
    final bySite = <String, PanScrapedMeta>{};
    final visited = <String>[];
    var chainErrored = false;
    PanScrapedMeta? merged;
    for (final siteId in chain) {
      final adapter = adapters[siteId];
      if (adapter == null) continue;
      visited.add(siteId);
      final fetched = await _fetchWithRateLimit(adapter, identity);
      if (fetched.errored) chainErrored = true;
      final meta = fetched.meta;
      if (meta != null && !meta.isEmpty) {
        bySite[siteId] = meta;
        merged = PanScrapeMerger.merge(bySite, settings);
        if (_isComplete(merged)) break;
      }
    }
    merged ??= bySite.isEmpty ? null : PanScrapeMerger.merge(bySite, settings);
    if (merged != null && merged.isEmpty) merged = null;

    // 头像补缺：合并后仍缺头像的女优名，按 gFriends 等
    // 头像源补（注入了 filler 才做；补不到留空不编造）。
    if (merged != null &&
        _avatarFiller != null &&
        merged.actresses.isNotEmpty) {
      final avatars = Map<String, String>.from(merged.actressAvatars);
      var changed = false;
      for (final name in merged.actresses) {
        if (avatars.containsKey(name)) continue;
        try {
          final url = await _avatarFiller(name);
          if (url.isNotEmpty) {
            avatars[name] = url;
            changed = true;
          }
        } catch (_) {}
      }
      if (changed) {
        merged = PanScrapedMeta(
          title: merged.title,
          originalTitle: merged.originalTitle,
          cover: merged.cover,
          poster: merged.poster,
          coverNoWatermark: merged.coverNoWatermark,
          stills: merged.stills,
          overview: merged.overview,
          actresses: merged.actresses,
          actressAvatars: avatars,
          rating: merged.rating,
          releaseDate: merged.releaseDate,
          series: merged.series,
          maker: merged.maker,
          director: merged.director,
          durationMinutes: merged.durationMinutes,
          code: merged.code,
          tmdbId: merged.tmdbId,
          mediaType: merged.mediaType,
          genres: merged.genres,
          sourceSite: merged.sourceSite,
          fieldSources: merged.fieldSources,
        );
      }
    }

    // 正负结果都带上原始文件名：海报墙点卡直达靠它种条目。
    // 源文件指纹一并落账，下次判定认指纹不认时间。
    await cache.put(
      itemKey,
      identity.stableKey,
      merged,
      fileName: identity.rawName,
      sizeBytes: fileSizeBytes,
      modifiedMs: fileModifiedMs,
    );
    return _outcome(
      identity,
      merged,
      fromCache: false,
      visited: visited,
      chainErrored: chainErrored,
    );
  }

  bool _isComplete(PanScrapedMeta meta) =>
      settings.successNeedsCoverAndTitle ? meta.isComplete : !meta.isEmpty;

  /// 记录指纹与当前文件指纹是否实锤对不上：两边都已知
  /// （大小、修改时间均 > 0）且任一不同才算变了；任一
  /// 未知都判「没证据变」——未知不误杀（页面路径拿不
  /// 到指纹、老记录没存指纹，都走认住）。
  bool _fingerprintDiffers(
    PanScrapeCacheRecord record, {
    required int fileSizeBytes,
    required int fileModifiedMs,
  }) {
    if (record.sizeBytes <= 0 || record.modifiedMs <= 0) return false;
    if (fileSizeBytes <= 0 || fileModifiedMs <= 0) return false;
    return record.sizeBytes != fileSizeBytes ||
        record.modifiedMs != fileModifiedMs;
  }

  PanScrapeOutcome _outcome(
    PanScrapeIdentity identity,
    PanScrapedMeta? meta, {
    required bool fromCache,
    required List<String> visited,
    bool chainErrored = false,
  }) {
    return PanScrapeOutcome(
      identity: identity,
      meta: meta,
      complete: meta != null && _isComplete(meta),
      categoryId: panClassify(identity, meta),
      siteCategory: panSiteCategoryOf(meta),
      fromCache: fromCache,
      visitedSites: visited,
      chainErrored: chainErrored,
    );
  }

  /// 单站取数：串行化同站请求＋最小间隔＋重试上限。
  /// 返回 (meta, errored)：errored 表示本站是抛错重试用尽
  /// （与「查不到」回 null 区分，见 [PanScrapeOutcome.chainErrored]）。
  Future<({PanScrapedMeta? meta, bool errored})> _fetchWithRateLimit(
    PanScrapeAdapter adapter,
    PanScrapeIdentity identity,
  ) async {
    final siteId = adapter.id;
    final previous = _siteLocks[siteId] ?? Future<void>.value();
    final completer = Completer<void>();
    _siteLocks[siteId] = completer.future;
    await previous;
    try {
      final rate = settings.rateFor(siteId);
      final last = _lastHitMs[siteId];
      if (last != null && rate.minInterval > Duration.zero) {
        final wait = rate.minInterval.inMilliseconds - (_nowMs() - last);
        if (wait > 0) await _sleeper(Duration(milliseconds: wait));
      }
      final ctx = PanScrapeContext(
        identity: identity,
        settings: settings,
        deps: deps,
      );
      PanScrapedMeta? result;
      var errored = false;
      var attempts = 0;
      while (true) {
        attempts++;
        _lastHitMs[siteId] = _nowMs();
        try {
          result = await adapter.fetch(ctx);
          break;
        } catch (_) {
          if (attempts > rate.maxRetries) {
            result = null;
            errored = true;
            break;
          }
        }
      }
      return (meta: result, errored: errored);
    } finally {
      completer.complete();
    }
  }
}
