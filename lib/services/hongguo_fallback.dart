import 'dart:async';

import 'drama_playback.dart';
import 'drama_site_content.dart';

/// 红果兜底取流（用户 2026-12-02 令）：番茄短剧在官方链取址终局
/// 失败时，按剧名＋集序去红果网页链取同集正片作兜底线路。
///
/// 触发形态就是 20261202+4 诊断卡那一例：上游对该集五道门全回
/// 业务拒绝、核心汇成「视频取流失败」500——源侧不要这一集，番茄
/// 链再重试也造不出地址；番茄与红果同属字节系、短剧目录高度重
/// 合，红果那份目录里同剧同集往往有流，可作兜底。
///
/// 对齐口径（同名异版/集序错位是真风险，宁可不用也不播错集）：
/// * 只认标题精确匹配（归一掉空白后逐字相同），模糊命中一律不用；
/// * 多个精确同名时优先选总集数与番茄侧一致的那份详情；
/// * 集序只按下标对齐（两边目录都是从第 1 集顺序编号）；
/// * 红果网页详情只下发可看集数（2026-11-28 实测只给前 5 集），
///   目标集超出红果详情给出的集数即回 null，不编造后面的 vid。
///
/// 取流口径与红果站自身播放完全同路（HongguoContentClient）：
/// 播放页地址 → fallback-play-info 正片 main_url。playSource 的
/// 最后一档是 360p 公开直链，那是 10 秒预告片（站方口径，见
/// drama_site_content 的注释），兜底若只拿到它等于没取到正片，
/// 如实回 null 走原失败卡，不拿预告片冒充整集。
class HongguoFallbackService {
  HongguoFallbackService({DramaSiteContentClient Function()? clientFactory})
    : _clientFactory = clientFactory ?? (() => HongguoContentClient());

  static final HongguoFallbackService instance = HongguoFallbackService();

  final DramaSiteContentClient Function() _clientFactory;

  /// 已解析的红果详情（归一剧名 → 详情）：同一部剧逐集兜底时只
  /// 搜索/拉详情一次，后续集只付取流的钱。只存成功结果，失败
  /// 不缓存，下一集还能再试。
  final Map<String, DramaSiteDetail> _detailCache = {};
  final Map<String, Future<DramaSiteDetail?>> _detailInflight = {};

  static String normalizeTitle(String title) =>
      title.trim().replaceAll(RegExp(r'\s+'), '');

  /// 取第 [episodeIndex] 集（0 起）的红果兜底播放源。
  /// [expectedEpisodeCount] 是番茄侧总集数（>0 时用于同名多份
  /// 详情的对齐优先；0 = 未知，不参与挑选）。
  /// 任何一环对不上/取不到都回 null（调用方走原失败收尾），不抛错。
  Future<DramaPlaySource?> fetchEpisode({
    required String title,
    required int episodeIndex,
    int expectedEpisodeCount = 0,
  }) async {
    if (episodeIndex < 0) return null;
    final detail = await _detailFor(title, expectedEpisodeCount);
    if (detail == null) return null;
    if (episodeIndex >= detail.episodes.length) return null;
    final found = detail.episodes[episodeIndex];
    final episode = DramaSiteEpisode(
      videoId: found.videoId,
      title: found.title,
      seriesId: detail.id,
    );
    final DramaPlaySource source;
    try {
      source = await _clientFactory().playSource(episode);
    } catch (_) {
      return null;
    }
    if (!_isFullEpisodeSource(source, episode.videoId)) return null;
    return source;
  }

  /// 正片判定：主地址必须是 http(s) 真地址，且不能是 360p 公开
  /// 直链本身（那是预告片，见类头注释）。fallback-play-info 成功
  /// 时 360p 只出现在 variants 里当低清档，那是红果站自身播放的
  /// 既有口径，不在此拦。
  static bool _isFullEpisodeSource(DramaPlaySource source, String videoId) {
    final uri = Uri.tryParse(source.url);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return false;
    }
    final preview =
        '${HongguoContentClient.baseUrl}/video/public/$videoId/360p.mp4';
    if (source.url == preview) return false;
    return true;
  }

  Future<DramaSiteDetail?> _detailFor(
    String title,
    int expectedEpisodeCount,
  ) async {
    final key = normalizeTitle(title);
    if (key.isEmpty) return null;
    final cached = _detailCache[key];
    if (cached != null) return cached;
    final inflight = _detailInflight[key];
    if (inflight != null) return inflight;
    final future = _resolveDetail(title, key, expectedEpisodeCount);
    _detailInflight[key] = future;
    try {
      final detail = await future;
      if (detail != null) _detailCache[key] = detail;
      return detail;
    } finally {
      _detailInflight.remove(key);
    }
  }

  Future<DramaSiteDetail?> _resolveDetail(
    String title,
    String key,
    int expectedEpisodeCount,
  ) async {
    final client = _clientFactory();
    final List<DramaSiteItem> results;
    try {
      results = await client.search(title.trim());
    } catch (_) {
      return null;
    }
    final matches = [
      for (final item in results)
        if (normalizeTitle(item.title) == key) item,
    ];
    if (matches.isEmpty) return null;
    DramaSiteDetail? firstOk;
    for (final match in matches) {
      final DramaSiteDetail detail;
      try {
        detail = await client.detail(match.id);
      } catch (_) {
        continue;
      }
      if (detail.episodes.isEmpty) continue;
      // 详情页标题再核一次：搜索行同名但详情是另一部时不用。
      if (normalizeTitle(detail.title) != key) continue;
      firstOk ??= detail;
      if (expectedEpisodeCount > 0 &&
          detail.episodes.length == expectedEpisodeCount) {
        return detail;
      }
    }
    return firstOk;
  }
}

/// 红果兜底触发判定（纯函数，播放页 _fail 与单测共用同一口径）。
///
/// 位置口径（2026-12-02 诊断批建议 4 的落地）：现行 autoRetry 对
/// 取址定局失败连打 5 次全阶梯（约 2 秒/次、纯耗 10 秒才弹卡），
/// 其中只有 refreshSource 一步对取址失败有意义（换新地址自愈瞬
/// 时过期/限流），其余步（换备用/换变体/换解码）都得先有源才动
/// 得了，对没源的集是空转。故兜底不排在 5 次之后：给 refreshSource
/// 留一次机会，它也失败（或阶梯已被档位拦住/走完）就切红果；
/// 红果也失败直接弹卡，不再空转剩余阶梯步。
bool shouldAttemptHongguoFallback({
  /// 播放页走番茄官方链（没有站点 contentLoader）。
  required bool isFanqieChainPage,

  /// 短剧形态页（详情页/短剧 feed 的全集播放页）。
  required bool shortSeries,

  /// 本次失败发生在取址阶段（没拿到源），不是播放器/解码阶段。
  required bool addressStageFailure,

  /// 本页已经出过画面（出画后的失败不归兜底管）。
  required bool hasDisplayed,

  /// 本集在本页会话内已试过兜底（每集最多一次）。
  required bool alreadyTried,

  /// 回退阶梯的 refreshSource 步已试过（给番茄链留的自愈机会）。
  required bool refreshRetried,

  /// 阶梯按当前档位与失败分类还能再走一步。
  required bool ladderCanStillAdvance,

  /// 用户把自动回退档位设成「关」或「仅解码类」：取址失败不在
  /// 其自动处理范围内，兜底同样不自动触发，尊重设置原意。
  required bool allowedByFallbackMode,
}) {
  if (!allowedByFallbackMode) return false;
  if (!isFanqieChainPage || !shortSeries) return false;
  if (!addressStageFailure || hasDisplayed || alreadyTried) return false;
  return refreshRetried || !ladderCanStillAdvance;
}
