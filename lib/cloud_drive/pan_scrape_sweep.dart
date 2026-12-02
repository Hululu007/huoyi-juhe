/// 刮削记录代次清扫（2026-12-01 刮削重做批，用户令
/// 「刮错的删掉重来」收窄口径）：规则升级后，旧代次记
/// 录逐条审计——刮好的保留、误判的按类别作废。
///
/// 作废范围（只这三类，其余一律保留盖新代次）：
/// 1. **无证据默认类型记录**：影视型正记录，旧规则曾给
///    它电视剧/电影标签（靠文件名弱猜测：裸集号、裸尾
///    数、有剧名即电影），新规则（证据制）给不出同一标
///    签、且记录没有任何站点识别证据（无 TMDB 编号、
///    无站点媒体类型）→ 整条失效，进重刮队列按新规重
///    刮；
/// 2. **容器/分类夹伪作品**：原始名是容器/分类夹名
///    （「全部」「高清有码」这类）的正记录 → 删记录，
///    不重刮成作品（队列入队筛已拦同名文件夹，删掉就
///    不会再回来）；
/// 3. **瞎猜年份**：影视型正记录，发行年份恰与文件名
///    里抠出的年份相同、又无站点证据佐证 → 只清发行日
///    字段（按新规由站点数据重取），记录本体保留。
///
/// 保留口径（反证面）：番号＋站点识别正路刮成的成人记
/// 录（有码/无码/FC2/素人 cid/国产/自拍——分型本身就
/// 是证据）、负记录（没刮到不是作品、由负缓存 TTL 管
/// 退场）、已有站点证据的影视记录，记录与指纹一概不
/// 动，只盖当代代次。
///
/// 红线：本清扫只读写刮削缓存（记录/账本）与队列的已
/// 办指纹账（经 [onInvalidated] 回调），没有任何网盘
/// 文件操作入口——删的全是刮削记录，绝不动用户网盘
/// 里的媒体文件；自动整理已移动的文件也不回退。
library;

import 'cloud_title_parse.dart';
import 'pan_scrape_archive.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_models.dart';

/// 一轮清扫的账。
class PanScrapeSweepReport {
  const PanScrapeSweepReport({
    this.scanned = 0,
    this.alreadyCurrent = 0,
    this.kept = 0,
    this.negativesKept = 0,
    this.invalidatedNoEvidence = 0,
    this.invalidatedUnauditable = 0,
    this.containerDeleted = 0,
    this.yearCleared = 0,
  });

  /// 审到的记录总数。
  final int scanned;

  /// 本就是当代代次、跳过未审的（自动清扫口径；手动
  /// 强制清扫时为 0）。
  final int alreadyCurrent;

  /// 审计后保留并盖新代次的正记录。
  final int kept;

  /// 保留的负记录（没刮到，不算作品）。
  final int negativesKept;

  /// 作废①：无证据默认电视剧/电影标签。
  final int invalidatedNoEvidence;

  /// 作废①附带：影视型正记录但无原始名可审计（老存档
  /// 没存文件名），无法证明标签有证据 → 同样失效重刮。
  final int invalidatedUnauditable;

  /// 作废②：容器/分类夹伪作品（删记录、不重刮）。
  final int containerDeleted;

  /// 作废③：只清了瞎猜年份字段、记录保留的。
  final int yearCleared;

  /// 本轮失效/删除的总数（这些条目会经队列指纹失效
  /// 回到重刮队列，容器夹除外——入队筛拦着不会再入）。
  int get invalidated =>
      invalidatedNoEvidence + invalidatedUnauditable + containerDeleted;

  @override
  String toString() =>
      'PanScrapeSweepReport(scanned=$scanned, alreadyCurrent=$alreadyCurrent, '
      'kept=$kept, negativesKept=$negativesKept, '
      'invalidatedNoEvidence=$invalidatedNoEvidence, '
      'invalidatedUnauditable=$invalidatedUnauditable, '
      'containerDeleted=$containerDeleted, yearCleared=$yearCleared)';
}

/// 旧规则（2026-12-01 重做前）的影视分类分支，冻结在
/// 此只供清扫比对「这条记录当年为什么会被标成电视
/// 剧/电影」——生产分类一律走 [panClassify] 新口径，
/// 不许别处引用本函数。
String panLegacyFilmCategory(PanScrapeIdentity identity, PanScrapedMeta meta) {
  final name = '${identity.rawName} ${meta.title}';
  if (RegExp(r'动漫|动画|anime|番剧|剧场版', caseSensitive: false)
      .hasMatch(name)) {
    return 'anime';
  }
  if (RegExp(r'纪录片|纪录|documentary|bbc|国家地理|discovery',
          caseSensitive: false)
      .hasMatch(name)) {
    return 'documentary';
  }
  if (RegExp(r'综艺|真人秀|脱口秀|variety', caseSensitive: false)
      .hasMatch(name)) {
    return 'variety';
  }
  final parsed = identity.parsed;
  if (parsed != null && (parsed.season != null || parsed.episode != null)) {
    return 'tv';
  }
  if (meta.tmdbId > 0) return 'movie';
  if (parsed != null && parsed.seriesTitle.isNotEmpty) return 'movie';
  return 'unidentified';
}

/// 记录有没有「站点识别」证据：TMDB 编号或站点直给的
/// 媒体类型。都没有，说明它的类型标签只能来自文件名
/// 猜测。
bool _hasSiteEvidence(PanScrapedMeta meta) =>
    meta.tmdbId > 0 || meta.mediaType.isNotEmpty;

/// 由记录重建识别结果：有原始文件名走现行识别器（与
/// 生产同一套）；没有文件名时按稳定钥匙回退（番号/cid
/// 钥匙本身即证据形态）；影视钥匙无名不可审计回 null。
PanScrapeIdentity? _identityOf(PanScrapeCacheRecord record) {
  if (record.fileName.isNotEmpty) return panIdentify(record.fileName);
  final key = record.identityKey;
  if (key.startsWith('code:')) {
    final value = key.substring(5);
    if (value.isEmpty) return null;
    return panIdentify(value);
  }
  if (key.startsWith('cid:')) {
    final value = key.substring(4);
    if (value.isEmpty) return null;
    return PanScrapeIdentity(
      kind: PanScrapeKind.cid,
      rawName: '',
      cid: value,
    );
  }
  return null;
}

/// 跑一轮代次清扫。[force] 为 false 时只审旧代次记录
/// （升级自动清扫）；true 时全量重审（设置里的手动入
/// 口「清刮错的并重刮」）。[onInvalidated] 在每条记录
/// 被删时回调其条目键——队列据此清已办指纹，让条目
/// 回到重刮队列（容器夹记录也回调：指纹清掉后入队筛
/// 会拦住同名文件夹，不会再刮成作品）。
Future<PanScrapeSweepReport> panSweepScrapeRecords({
  required PanScrapeCache cache,
  bool force = false,
  void Function(String itemKey)? onInvalidated,
}) async {
  final records = await cache.allRecords();
  var scanned = 0;
  var alreadyCurrent = 0;
  var kept = 0;
  var negativesKept = 0;
  var invalidatedNoEvidence = 0;
  var invalidatedUnauditable = 0;
  var containerDeleted = 0;
  var yearCleared = 0;

  final itemKeys = records.keys.toList()..sort();
  for (final itemKey in itemKeys) {
    final record = records[itemKey]!;
    scanned++;
    if (!force && record.gen >= panScrapeRulesGeneration) {
      alreadyCurrent++;
      continue;
    }
    final meta = record.meta;
    if (meta == null) {
      // 负记录不是作品：保留，盖新代次（退场由负缓存
      // TTL 管，强删只会让队列白白重打站点）。
      negativesKept++;
      await cache.replaceRecord(
        itemKey,
        record.withMetaAndGen(null, panScrapeRulesGeneration),
      );
      continue;
    }

    // 无番号国产（dom: 钥匙）是厂牌/自拍证据自洽的成
    // 人正路记录：钥匙形态本身即判据，保留。
    if (record.identityKey.startsWith('dom:')) {
      kept++;
      await cache.replaceRecord(
        itemKey,
        record.withMetaAndGen(meta, panScrapeRulesGeneration),
      );
      continue;
    }

    final identity = _identityOf(record);
    if (identity == null) {
      // 影视型正记录又无名可审：标签证据无从证明，按
      // 无证据口径失效重刮（重刮会带新文件名落账）。
      invalidatedUnauditable++;
      await cache.remove(itemKey);
      onInvalidated?.call(itemKey);
      continue;
    }

    // 成人分型（番号/cid/国产/自拍）：分型靠番号形态
    // 与站点识别，是正路证据，保留不动。
    if (identity.kind != PanScrapeKind.film) {
      kept++;
      await cache.replaceRecord(
        itemKey,
        record.withMetaAndGen(meta, panScrapeRulesGeneration),
      );
      continue;
    }

    // ---- 以下只剩影视型正记录 ----

    // 作废②：容器/分类夹伪作品。
    if (record.fileName.isNotEmpty &&
        panIsContainerFolderName(record.fileName)) {
      containerDeleted++;
      await cache.remove(itemKey);
      onInvalidated?.call(itemKey);
      continue;
    }

    // 作废①：旧标签（电视剧/电影）来自文件名弱猜测、
    // 新规则给不出同一标签、且无站点证据。
    final legacy = panLegacyFilmCategory(identity, meta);
    if ((legacy == 'tv' || legacy == 'movie') && !_hasSiteEvidence(meta)) {
      final next = panClassify(identity, meta);
      if (next != legacy) {
        invalidatedNoEvidence++;
        await cache.remove(itemKey);
        onInvalidated?.call(itemKey);
        continue;
      }
    }

    // 作废③：瞎猜年份只清字段。判据：发行年份与文件
    // 名里抠出的年份一字不差、且无站点证据佐证这个年
    // 份来自站点（有 TMDB 编号/媒体类型的年份是站点
    // 给的，不在此列）。
    final nameYear = yearFromText(record.fileName);
    if (nameYear != null &&
        meta.releaseDate.length >= 4 &&
        meta.releaseDate.substring(0, 4) == nameYear &&
        !_hasSiteEvidence(meta)) {
      yearCleared++;
      await cache.replaceRecord(
        itemKey,
        record.withMetaAndGen(
          _metaWithReleaseDate(meta, ''),
          panScrapeRulesGeneration,
        ),
      );
      continue;
    }

    kept++;
    await cache.replaceRecord(
      itemKey,
      record.withMetaAndGen(meta, panScrapeRulesGeneration),
    );
  }

  return PanScrapeSweepReport(
    scanned: scanned,
    alreadyCurrent: alreadyCurrent,
    kept: kept,
    negativesKept: negativesKept,
    invalidatedNoEvidence: invalidatedNoEvidence,
    invalidatedUnauditable: invalidatedUnauditable,
    containerDeleted: containerDeleted,
    yearCleared: yearCleared,
  );
}

/// 换发行日字段的元数据副本（模型无 copyWith，逐字段
/// 搬运，与服务层头像补缺的搬运口径一致）。
PanScrapedMeta _metaWithReleaseDate(PanScrapedMeta meta, String releaseDate) {
  return PanScrapedMeta(
    title: meta.title,
    originalTitle: meta.originalTitle,
    cover: meta.cover,
    poster: meta.poster,
    coverNoWatermark: meta.coverNoWatermark,
    stills: meta.stills,
    overview: meta.overview,
    actresses: meta.actresses,
    actressAvatars: meta.actressAvatars,
    rating: meta.rating,
    releaseDate: releaseDate,
    series: meta.series,
    maker: meta.maker,
    director: meta.director,
    durationMinutes: meta.durationMinutes,
    code: meta.code,
    tmdbId: meta.tmdbId,
    mediaType: meta.mediaType,
    genres: meta.genres,
    sourceSite: meta.sourceSite,
    fieldSources: meta.fieldSources,
  );
}
