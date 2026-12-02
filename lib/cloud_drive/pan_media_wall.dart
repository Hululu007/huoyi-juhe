/// 网盘媒体库海报墙（呈现层）：把刮削缓存里的成果本身组
/// 成媒体库式界面——hero 大图轮播＋继续观看＋「最近更新」
/// ＋按归档分类分组＋国家/年代段（2026-12-01 改版按 Emby
/// 式分类组织补）＋未识别兜底组；内容行是横版 16:9 卡
/// （向星辰115 TV 海报墙看齐）。数据只读刮削缓存
/// （[PanScrapeCache.allRecords]），不触发任何刮削/移动，
/// 队列、缓存写逻辑、广告处置、网盘接口一律不在本文件。
///
/// 分组口径与页面文件夹视图同一套：分类判定复用
/// [panClassify]（12 类定稿），识别结果由记录的稳定钥
/// 匙（identityKey）＋meta 重建（film 型把年份/季号从钥
/// 匙拆回，电视剧判定不丢）；记录另存原始文件名
/// （fileName），只供点卡直达种条目，不参与分类判定。
library;

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../widgets/home/home_media_card.dart';
import '../widgets/home/home_shelf.dart';
import 'cloud_filename.dart';
import 'pan_scrape_ad_disposal.dart' show panAdCollectionLabel;
import 'pan_scrape_archive.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_identify.dart';
import 'pan_scrape_models.dart';

/// 正记录但分类判不出的组 id（与负记录的「未识别」分开：
/// 这组是刮到了、只是归不进 12 类）。
const panMediaWallOtherGroupId = '__other';
const panMediaWallOtherGroupLabel = '其他';

/// 海报墙一条（刮削成果的呈现模型）。
class PanMediaWallEntry {
  const PanMediaWallEntry({
    required this.itemKey,
    required this.providerId,
    required this.itemId,
    required this.identityKey,
    required this.categoryId,
    this.siteCategory = '',
    required this.title,
    required this.cover,
    required this.backdrop,
    required this.rating,
    required this.year,
    required this.atMs,
    required this.scraped,
    required this.isFolder,
    this.meta,
    this.fileName = '',
  });

  /// 缓存条目键（网盘id|条目id），强刮与处置匹配认它。
  final String itemKey;
  final String providerId;

  /// 条目 id（与文件夹视图 DramaSiteItem.id 同形）。
  final String itemId;
  final String identityKey;

  /// 归档分类 id（panClassify 口径）；负记录为 unidentified。
  final String categoryId;

  /// 源站分类名（meta.genres 首项逐字；源站给了才有）。
  /// 墙面分组以它为准：有源站分类的记录按源站名成组，
  /// 没有的才按本地 categoryId 分组（2026-12-02 分类口
  /// 径批）。源站分组的组 id 形如 `site:<名>`。
  final String siteCategory;

  /// 卡面标题：刮到的真标题优先，没刮到/没标题回落识别
  /// 钥匙里的番号/cid/片名键（原文件名不在缓存里，这是
  /// 兜底组能给出的最真标签，绝不编造）。
  final String title;

  /// 卡面图（竖海报优先，与页面展示副本同一口径）。
  final String cover;

  /// hero 背图（横封面优先）。
  final String backdrop;

  /// 评分原文（meta 真值）；空＝无评分，hero 不显角标。
  final String rating;

  /// 年份（发行日/年份字段前 4 位数字）；无则空、行内不显。
  final String year;

  /// 落缓存时间（排序键：最近更新/hero 都按它倒序）。
  final int atMs;

  /// 是否有刮削成果（负缓存为 false，进未识别兜底组）。
  final bool scraped;

  final bool isFolder;
  final PanScrapedMeta? meta;

  /// 原始文件名（刮削记录带出）：点卡直达时给引擎种条目
  /// 用；老记录为空串，点卡时如实提示、不硬跳。
  final String fileName;
}

/// 一组横滑（分类组）。
class PanMediaWallGroup {
  const PanMediaWallGroup({
    required this.id,
    required this.label,
    required this.entries,
  });

  final String id;
  final String label;
  final List<PanMediaWallEntry> entries;
}

/// 继续观看一条（来自既有播放历史：看过、没看完的网盘
/// 条目，点开走既有打开链、播放器按历史自动续播）。
class PanContinueWatchingEntry {
  const PanContinueWatchingEntry({
    required this.itemKey,
    required this.providerId,
    required this.itemId,
    required this.title,
    required this.cover,
    required this.episodeIndex,
    required this.positionSec,
    required this.durationSec,
    required this.timeMs,
    this.fileName = '',
  });

  final String itemKey;
  final String providerId;

  /// 条目 id（与播放历史里的 id 同形：cloud:<网盘>:<文件>）。
  final String itemId;
  final String title;
  final String cover;

  /// 集下标（历史里的 episode）；单片/未知为 null。
  final int? episodeIndex;
  final double positionSec;
  final double durationSec;
  final int timeMs;

  /// 原始文件名（从刮削记录借；借不到为空串，点卡口径
  /// 与墙条目一致：没文件名不直达、留在墙面给原因）。
  final String fileName;

  double get progress =>
      durationSec > 0 ? (positionSec / durationSec).clamp(0, 1) : 0;
}

/// 组墙结果。
class PanMediaWallData {
  const PanMediaWallData({
    required this.hero,
    required this.recent,
    required this.groups,
    required this.unidentified,
    required this.ads,
    required this.scrapedCount,
    this.continueWatching = const [],
    this.countries = const [],
    this.years = const [],
  });

  final List<PanMediaWallEntry> hero;

  /// 继续观看（hero 之后、最近加入之前，Yumilo 三段式）。
  final List<PanContinueWatchingEntry> continueWatching;
  final List<PanMediaWallEntry> recent;
  final List<PanMediaWallGroup> groups;

  /// 国家段（Emby 式分类组织，2026-12-01 媒体墙改版）：
  /// 由 [panWallCountryOf] 按类型/站点/标题文字推导，推
  /// 导不出的条目不进任何国家组——不瞎归。
  final List<PanMediaWallGroup> countries;

  /// 年代段：近 5 年逐年、再往前按年代合并；无年份的条
  /// 目不进任何年代组。
  final List<PanMediaWallGroup> years;

  /// 负缓存兜底组（刮过没刮到的文件名卡）。
  final List<PanMediaWallEntry> unidentified;

  /// 广告处置虚拟集中在缓存里的对应记录（单独成组，其
  /// 余组不露，与文件夹视图的虚拟集中同一份数据）。
  final List<PanMediaWallEntry> ads;

  /// 去重后的刮削成果条数。
  final int scrapedCount;

  bool get isEmpty =>
      hero.isEmpty &&
      continueWatching.isEmpty &&
      recent.isEmpty &&
      groups.isEmpty &&
      countries.isEmpty &&
      years.isEmpty &&
      unidentified.isEmpty &&
      ads.isEmpty;

  /// 换上继续观看段（组墙纯函数只管缓存，历史段由页面
  /// 读完历史后补入，保持两边数据源分开）。
  PanMediaWallData withContinueWatching(
    List<PanContinueWatchingEntry> entries,
  ) => PanMediaWallData(
    hero: hero,
    continueWatching: entries,
    recent: recent,
    groups: groups,
    countries: countries,
    years: years,
    unidentified: unidentified,
    ads: ads,
    scrapedCount: scrapedCount,
  );
}

/// 继续观看组装（纯函数）：播放历史快照 → 网盘条目段。
///
/// - 只认 id 形如 `cloud:<网盘id>:<条目>` 的记录（网盘
///   播放走 PlayerPage 落账的 id 就是条目 id 本形），且
///   网盘在 [providerScope] 内；
/// - 没看完才进：位置 ≥5 秒（开头不算看过）、剩余 >5 秒
///   （与全仓「看完」现行口径一致：剩 ≤5 秒判看完）、总
///   长未知（duration ≤0）不进（进度条无从画）；
/// - 按历史时间倒序，[limit] 截断；同 id 只留一条（快照
///   本按 id 唯一，此为防御）；
/// - 历史自带标题/封面缺时，从刮削成果按条目键借（同一
///   条目刮到过就用刮到的真标题/封面）。
List<PanContinueWatchingEntry> buildPanContinueWatching({
  required List<Map<String, dynamic>> history,
  required Set<String> providerScope,
  Map<String, PanMediaWallEntry> scrapedByItemKey = const {},
  int limit = 10,
}) {
  final seen = <String>{};
  final entries = <PanContinueWatchingEntry>[];
  for (final record in history) {
    final id = record['id'];
    if (id is! String || !id.startsWith('cloud:')) continue;
    final rest = id.substring(6);
    final split = rest.indexOf(':');
    if (split <= 0) continue;
    final providerId = rest.substring(0, split);
    if (!providerScope.contains(providerId)) continue;
    final position = (record['position'] as num?)?.toDouble() ?? 0;
    final duration = (record['duration'] as num?)?.toDouble() ?? 0;
    if (duration <= 0 || position < 5 || duration - position <= 5) continue;
    if (!seen.add(id)) continue;
    final itemKey = '$providerId|$id';
    final scraped = scrapedByItemKey[itemKey];
    final title = (record['title'] as String?) ?? '';
    final cover = (record['cover'] as String?) ?? '';
    final episode = record['episode'];
    entries.add(
      PanContinueWatchingEntry(
        itemKey: itemKey,
        providerId: providerId,
        itemId: id,
        title: title.isNotEmpty ? title : (scraped?.title ?? id),
        cover: cover.isNotEmpty ? cover : (scraped?.cover ?? ''),
        episodeIndex: episode is num ? episode.toInt() : null,
        positionSec: position,
        durationSec: duration,
        timeMs: (record['time'] as num?)?.toInt() ?? 0,
        fileName: scraped?.fileName ?? '',
      ),
    );
  }
  entries.sort((a, b) {
    final byTime = b.timeMs.compareTo(a.timeMs);
    return byTime != 0 ? byTime : a.itemKey.compareTo(b.itemKey);
  });
  return entries.take(limit).toList();
}

/// 由稳定钥匙重建识别结果（喂 [panClassify] 与强刮用）：
/// 番号钥匙把钥匙本体喂回 [panIdentify]（同一套识别规
/// 则，不另写第二份）；cid/dom 钥匙分型已钉死、直接构
/// 造（dom 自拍证据按标题重判）；film 钥匙拆出归一键/
/// 年份/季号重建 [ParsedCloudFileName]，保住电视剧判定。
PanScrapeIdentity panIdentityFromStableKey(
  String identityKey, {
  PanScrapedMeta? meta,
}) {
  if (identityKey.startsWith('code:')) {
    return panIdentify(identityKey.substring(5));
  }
  if (identityKey.startsWith('cid:')) {
    // cid 钥匙本身已把分型钉死：直接构造，不再喂回识别
    // 器——裸 cid 串（如 ssni00321）会被番号提取器抢先认
    // 成番号，分型就串了。
    final cid = identityKey.substring(4);
    return PanScrapeIdentity(
      kind: PanScrapeKind.cid,
      rawName: meta?.title ?? '',
      cid: cid,
    );
  }
  if (identityKey.startsWith('dom:')) {
    // 无番号国产（2026-12-01 刮削重做批新钥匙）：钥匙体
    // 是归一标题，分型钉死 domestic，不喂回识别器（标题
    // 喂回去可能被影视链抢走）；自拍证据不在钥匙里，按
    // meta 标题原文重判（与识别器同一套证据词）。
    final key = identityKey.substring(4);
    final title = meta?.title ?? '';
    final name = title.isNotEmpty ? title : key;
    return PanScrapeIdentity(
      kind: PanScrapeKind.domestic,
      rawName: name,
      parsed: ParsedCloudFileName(
        seriesTitle: name,
        normalizedKey: key,
        searchTitle: name,
      ),
      selfShot: panHasSelfShotEvidence(name),
    );
  }
  if (identityKey.startsWith('film:')) {
    final parts = identityKey.substring(5).split('|');
    final name = parts.first;
    final year = parts.length > 1 && parts[1].isNotEmpty ? parts[1] : null;
    final season = parts.length > 2 ? int.tryParse(parts[2]) : null;
    final title = meta?.title ?? '';
    return PanScrapeIdentity(
      kind: PanScrapeKind.film,
      rawName: title.isNotEmpty ? title : name,
      parsed: ParsedCloudFileName(
        seriesTitle: name,
        normalizedKey: name,
        searchTitle: name,
        year: year,
        season: season,
      ),
    );
  }
  return panIdentify(meta?.title ?? '');
}

/// 兜底标签：识别钥匙里能给出的最真名字（番号/cid 原样、
/// film 取片名键）；都没有回「未识别条目」。
String panWallFallbackTitle(String identityKey) {
  if (identityKey.startsWith('code:')) {
    final value = identityKey.substring(5);
    if (value.isNotEmpty) return value;
  }
  if (identityKey.startsWith('cid:')) {
    final value = identityKey.substring(4);
    if (value.isNotEmpty) return value;
  }
  if (identityKey.startsWith('film:')) {
    final name = identityKey.substring(5).split('|').first;
    if (name.isNotEmpty) return name;
  }
  if (identityKey.startsWith('dom:')) {
    final name = identityKey.substring(4);
    if (name.isNotEmpty) return name;
  }
  return '未识别条目';
}

String _yearOf(PanScrapedMeta meta) {
  final date = meta.releaseDate;
  if (date.length < 4) return '';
  final head = date.substring(0, 4);
  return int.tryParse(head) != null ? head : '';
}

/// 国家段桶序（Emby 式分类组织，2026-12-01 媒体墙改版令）。
const panWallCountryOrder = ['日本', '国产', '欧美', '韩国', '其他'];

/// 国家推导表一：归档分类 → 国家。与 [panClassify] 的分
/// 型语义一一对应（有码/无码/FC2/素人＝日本体系、国产成
/// 人＝国产、欧美类＝欧美），是定稿口径不是猜测。自拍
/// （self_shot，2026-12-01 刮削重做批新增分型）属国产
/// 成人证据链（国产链取数、自拍证据国产口径），归国产。
const panWallCountryByCategory = <String, String>{
  'coded': '日本',
  'uncensored': '日本',
  'fc2': '日本',
  'amateur': '日本',
  'domestic_adult': '国产',
  'self_shot': '国产',
  'western': '欧美',
};

/// 国家推导表二：刮削来源站 → 国家。只收录站点本身有明
/// 确地域属性的（日本 JAV 元数据站群、欧美 theporndb）；
/// tmdb/douban/bangumi 这类跨国数据库不入表——从它们刮
/// 到的元数据证明不了作品国别，不瞎归。
const panWallCountryBySite = <String, String>{
  'javdb': '日本',
  'dmm': '日本',
  'javbus': '日本',
  'javlibrary': '日本',
  'avsox': '日本',
  'r18dev': '日本',
  'thejavdb': '日本',
  'mgstage': '日本',
  'fc2ppvdb': '日本',
  'fc2club': '日本',
  'fc2hub': '日本',
  'fc2': '日本',
  'theporndb': '欧美',
};

final _hangulRe = RegExp(r'[\uAC00-\uD7A3]');
final _kanaRe = RegExp(r'[\u3040-\u30FF]');

/// 其他语种文字（非拉丁、非 CJK、非韩文）：西里尔/泰文/
/// 阿拉伯/希伯来/希腊等——能判「不属日中韩英主流四国」
/// 才进「其他」桶。
final _otherScriptRe = RegExp(
  r'[\u0400-\u04FF\u0E00-\u0E7F\u0590-\u05FF\u0600-\u06FF\u0700-\u074F\u0370-\u03FF]',
);

/// 国家推导（纯函数）：分类 → 来源站 → 标题文字三级，
/// 都推不出回空串（不进国家段）。标题文字只认强信号：
/// 韩文谚文＝韩国、假名＝日本、其他语种文字＝其他；纯
/// 汉字/纯拉丁字母分不清国别，一律不归。
String panWallCountryOf(PanMediaWallEntry entry) {
  final byCategory = panWallCountryByCategory[entry.categoryId];
  if (byCategory != null) return byCategory;
  final meta = entry.meta;
  if (meta != null) {
    final sites = <String>{
      if (meta.sourceSite.isNotEmpty) meta.sourceSite,
      ...meta.fieldSources.values,
    };
    for (final site in sites) {
      final bySite = panWallCountryBySite[site];
      if (bySite != null) return bySite;
    }
  }
  final title = '${entry.title} ${meta?.originalTitle ?? ''}';
  if (_hangulRe.hasMatch(title)) return '韩国';
  if (_kanaRe.hasMatch(title)) return '日本';
  if (_otherScriptRe.hasMatch(title)) return '其他';
  return '';
}

/// 国家分组（纯函数）：按 [panWallCountryOrder] 出组，
/// 只出有条目的组，组内沿入参序（组墙已按最近倒序）。
List<PanMediaWallGroup> buildPanWallCountryGroups(
  List<PanMediaWallEntry> entries,
) {
  final buckets = <String, List<PanMediaWallEntry>>{};
  for (final entry in entries) {
    final country = panWallCountryOf(entry);
    if (country.isEmpty) continue;
    (buckets[country] ??= []).add(entry);
  }
  return [
    for (final country in panWallCountryOrder)
      if ((buckets[country] ?? const []).isNotEmpty)
        PanMediaWallGroup(
          id: 'country:$country',
          label: country,
          entries: buckets[country]!,
        ),
  ];
}

/// 年代分组（纯函数）：近 5 年（[currentYear] 往前数 5
/// 年，含当年）逐年成组，再往前按十年合并（「2010年代」
/// 式）；年份缺失/非法不进任何组。组序由新到旧，组内
/// 沿入参序。
List<PanMediaWallGroup> buildPanWallYearGroups(
  List<PanMediaWallEntry> entries, {
  required int currentYear,
}) {
  final byYear = <int, List<PanMediaWallEntry>>{};
  final byDecade = <int, List<PanMediaWallEntry>>{};
  for (final entry in entries) {
    final year = int.tryParse(entry.year);
    if (year == null || year < 1900 || year > currentYear + 1) continue;
    if (year > currentYear - 5) {
      (byYear[year] ??= []).add(entry);
    } else {
      (byDecade[year ~/ 10 * 10] ??= []).add(entry);
    }
  }
  final years = byYear.keys.toList()..sort((a, b) => b.compareTo(a));
  final decades = byDecade.keys.toList()..sort((a, b) => b.compareTo(a));
  return [
    for (final year in years)
      PanMediaWallGroup(
        id: 'year:$year',
        label: '$year',
        entries: byYear[year]!,
      ),
    for (final decade in decades)
      PanMediaWallGroup(
        id: 'decade:$decade',
        label: '$decade年代',
        entries: byDecade[decade]!,
      ),
  ];
}

/// 组墙（纯函数）：缓存记录 → 海报墙数据。
///
/// - [providerScope]：在范围内的网盘 id 集合（选中单盘＝
///   只它，全部网盘＝全部已登录盘）；范围外记录不进墙；
/// - [virtualDisposedKeys]：广告处置虚拟集中条目键——命
///   中的记录只进广告组，不进任何其他组；
/// - 其余记录按 identityKey 去重（同作品多文件只留落缓
///   存最新的一条，播放/强刮走那条），钥匙为空按条目键
///   各自成条；
/// - 正记录分组：有源站分类（meta.genres 首项）按源站
///   名成组（在后、按条数降序），没有的按 panClassify
///   本地分类分组（组序照 12 类定稿序）；判未识别且无
///   源站分类的正记录落「其他」组；负记录进未识别组；
/// - hero／最近更新按 atMs 倒序；组内同一口径倒序。
PanMediaWallData buildPanMediaWall({
  required Map<String, PanScrapeCacheRecord> records,
  required Set<String> providerScope,
  Set<String> virtualDisposedKeys = const {},
  bool preferVerticalPoster = true,
  int heroLimit = 8,
  int recentLimit = 12,
  int? currentYear,
}) {
  PanMediaWallEntry toEntry(
    String itemKey,
    String providerId,
    String itemId,
    PanScrapeCacheRecord record,
    String categoryId,
  ) {
    final meta = record.meta;
    return PanMediaWallEntry(
      itemKey: itemKey,
      providerId: providerId,
      itemId: itemId,
      identityKey: record.identityKey,
      categoryId: categoryId,
      siteCategory: panSiteCategoryOf(meta),
      title: meta != null && meta.title.isNotEmpty
          ? meta.title
          : panWallFallbackTitle(record.identityKey),
      cover: meta?.displayCover(preferVertical: preferVerticalPoster) ?? '',
      backdrop: meta == null
          ? ''
          : (meta.cover.isNotEmpty ? meta.cover : meta.poster),
      rating: meta?.rating ?? '',
      year: meta == null ? '' : _yearOf(meta),
      atMs: record.atMs,
      scraped: meta != null,
      isFolder: itemId.startsWith('folder:'),
      meta: meta,
      fileName: record.fileName,
    );
  }

  final ads = <PanMediaWallEntry>[];
  final deduped = <String, (String, PanScrapeCacheRecord)>{};
  // 键排序后处理：去重同分时结果稳定，不随 Map 迭代序漂。
  final itemKeys = records.keys.toList()..sort();
  for (final itemKey in itemKeys) {
    final record = records[itemKey]!;
    final split = itemKey.indexOf('|');
    if (split <= 0) continue;
    final providerId = itemKey.substring(0, split);
    if (!providerScope.contains(providerId)) continue;
    final itemId = itemKey.substring(split + 1);
    if (virtualDisposedKeys.contains(itemKey)) {
      ads.add(
        toEntry(
          itemKey,
          providerId,
          itemId,
          record,
          record.meta == null
              ? 'unidentified'
              : panClassify(
                  panIdentityFromStableKey(record.identityKey, meta: record.meta),
                  record.meta,
                ),
        ),
      );
      continue;
    }
    final dedupeKey = record.identityKey.isNotEmpty
        ? 'id:${record.identityKey}'
        : 'item:$itemKey';
    final previous = deduped[dedupeKey];
    if (previous == null || record.atMs >= previous.$2.atMs) {
      deduped[dedupeKey] = (itemKey, record);
    }
  }

  final positives = <PanMediaWallEntry>[];
  final negatives = <PanMediaWallEntry>[];
  for (final (itemKey, record) in deduped.values) {
    final split = itemKey.indexOf('|');
    final providerId = itemKey.substring(0, split);
    final itemId = itemKey.substring(split + 1);
    if (record.meta == null) {
      negatives.add(toEntry(itemKey, providerId, itemId, record, 'unidentified'));
      continue;
    }
    var categoryId = panClassify(
      panIdentityFromStableKey(record.identityKey, meta: record.meta),
      record.meta,
    );
    if (categoryId == 'unidentified') categoryId = panMediaWallOtherGroupId;
    positives.add(toEntry(itemKey, providerId, itemId, record, categoryId));
  }

  int byRecent(PanMediaWallEntry a, PanMediaWallEntry b) {
    final byTime = b.atMs.compareTo(a.atMs);
    return byTime != 0 ? byTime : a.itemKey.compareTo(b.itemKey);
  }

  positives.sort(byRecent);
  negatives.sort(byRecent);
  ads.sort(byRecent);

  final hero = [
    for (final entry in positives)
      if (entry.backdrop.isNotEmpty || entry.cover.isNotEmpty) entry,
  ].take(heroLimit).toList();
  final recent = positives.take(recentLimit).toList();

  // 分组（2026-12-02 分类口径批）：源站给了分类的记录
  // 按源站分类名成组（本地分型组在前、走定稿序；源站
  // 组在后、按条数降序、同数按名序，稳定不漂）；没给
  // 的才按本地分类 id 成组。已落盘旧记录不迁移：meta
  // 里有 genres 的即刻按源站名成组，没有的仍按分型。
  final groups = <PanMediaWallGroup>[];
  for (final category in panScrapeCategories) {
    if (category.id == 'unidentified') continue;
    final entries = [
      for (final entry in positives)
        if (entry.siteCategory.isEmpty && entry.categoryId == category.id)
          entry,
    ];
    if (entries.isNotEmpty) {
      groups.add(
        PanMediaWallGroup(
          id: category.id,
          label: category.label,
          entries: entries,
        ),
      );
    }
  }
  final others = [
    for (final entry in positives)
      if (entry.siteCategory.isEmpty &&
          entry.categoryId == panMediaWallOtherGroupId)
        entry,
  ];
  if (others.isNotEmpty) {
    groups.add(
      PanMediaWallGroup(
        id: panMediaWallOtherGroupId,
        label: panMediaWallOtherGroupLabel,
        entries: others,
      ),
    );
  }
  final siteNames = <String>{
    for (final entry in positives)
      if (entry.siteCategory.isNotEmpty) entry.siteCategory,
  }.toList();
  final siteEntries = {
    for (final name in siteNames)
      name: [
        for (final entry in positives)
          if (entry.siteCategory == name) entry,
      ],
  };
  siteNames.sort((a, b) {
    final byCount = siteEntries[b]!.length.compareTo(siteEntries[a]!.length);
    return byCount != 0 ? byCount : a.compareTo(b);
  });
  for (final name in siteNames) {
    groups.add(
      PanMediaWallGroup(
        id: 'site:$name',
        label: name,
        entries: siteEntries[name]!,
      ),
    );
  }

  return PanMediaWallData(
    hero: hero,
    recent: recent,
    groups: groups,
    countries: buildPanWallCountryGroups(positives),
    years: buildPanWallYearGroups(
      positives,
      currentYear: currentYear ?? DateTime.now().year,
    ),
    unidentified: negatives,
    ads: ads,
    scrapedCount: positives.length,
  );
}

/// 墙内分类名（「其他」组走本组文案，源站组 `site:<名>`
/// 逐字回名，其余走 12 类定稿名）。
String panWallCategoryLabel(String categoryId) {
  if (categoryId == panMediaWallOtherGroupId) {
    return panMediaWallOtherGroupLabel;
  }
  if (categoryId.startsWith('site:')) {
    return categoryId.substring('site:'.length);
  }
  return panCategoryLabel(categoryId);
}

/// 卡下副题（与文件夹视图同一口径：年份 · 首位女优 · 评分）。
String? panWallSubtitle(PanMediaWallEntry entry) {
  final meta = entry.meta;
  if (meta == null) return null;
  final parts = <String>[
    if (entry.year.isNotEmpty) entry.year,
    if (meta.actresses.isNotEmpty) meta.actresses.first,
    if (meta.rating.isNotEmpty) '评分 ${meta.rating}',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

// ---------------------------------------------------------------------------
// 视图
// ---------------------------------------------------------------------------

typedef PanMediaWallTap = void Function(PanMediaWallEntry entry);
typedef PanMediaWallSeeAll = void Function(String categoryId);
typedef PanContinueTap = void Function(PanContinueWatchingEntry entry);

class PanMediaWallView extends StatelessWidget {
  const PanMediaWallView({
    super.key,
    required this.data,
    required this.onTapEntry,
    required this.onLongPressEntry,
    this.onSeeAllGroup,
    this.onTapContinue,
    this.providerNameOf,
  });

  final PanMediaWallData data;
  final PanMediaWallTap onTapEntry;
  final PanMediaWallTap onLongPressEntry;

  /// 组头「全部 ›」：参数是该组对应的文件夹视图分类 id
  /// （最近加入传空串＝不筛选）。
  final PanMediaWallSeeAll? onSeeAllGroup;

  /// 继续观看卡点击（缺省时该段只展示不可点，页面应传入）。
  final PanContinueTap? onTapContinue;

  /// 网盘 id → 显示名（多盘同墙时卡面标注来源盘用）。
  final String Function(String providerId)? providerNameOf;

  /// 墙里是否跨多个网盘（全部网盘聚合时卡面带来源标注）。
  bool get _multiProvider {
    final providers = <String>{
      for (final e in data.hero) e.providerId,
      for (final e in data.recent) e.providerId,
      for (final g in data.groups)
        for (final e in g.entries) e.providerId,
      for (final e in data.unidentified) e.providerId,
      for (final e in data.ads) e.providerId,
    };
    return providers.length > 1;
  }

  String? _subtitle(BuildContext context, PanMediaWallEntry entry) {
    final base = panWallSubtitle(entry);
    if (_multiProvider && providerNameOf != null) {
      final name = providerNameOf!(entry.providerId);
      return base == null ? name : '$name · $base';
    }
    return base;
  }

  @override
  Widget build(BuildContext context) {
    // 段序：hero → 继续观看 → 最近加入 → 按库（分型）分
    // 组 → 国家 → 年代 → 未识别兜底 → 广告组。国家/年段
    // 是 2026-12-01 改版按 Emby 式分类组织补的两段，只出
    // 有真条目的组（组墙纯函数已滤空）。
    return SingleChildScrollView(
      key: const ValueKey('pan-media-wall'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (data.hero.isNotEmpty)
            PanMediaHeroCarousel(entries: data.hero, onTapEntry: onTapEntry),
          if (data.continueWatching.isNotEmpty) _continueSection(context),
          if (data.recent.isNotEmpty)
            _section(
              context,
              title: '最近加入',
              entries: data.recent,
              seeAllCategoryId: '',
            ),
          for (final group in data.groups)
            _section(
              context,
              title: group.label,
              entries: group.entries,
              seeAllCategoryId: group.id == panMediaWallOtherGroupId
                  ? null
                  : group.id,
            ),
          for (final group in data.countries)
            _section(
              context,
              title: group.label,
              entries: group.entries,
              seeAllCategoryId: null,
            ),
          for (final group in data.years)
            _section(
              context,
              title: group.label,
              entries: group.entries,
              seeAllCategoryId: null,
            ),
          if (data.unidentified.isNotEmpty)
            _section(
              context,
              title: '未识别',
              entries: data.unidentified,
              seeAllCategoryId: 'unidentified',
            ),
          if (data.ads.isNotEmpty)
            _section(
              context,
              title: panAdCollectionLabel,
              entries: data.ads,
              seeAllCategoryId: null,
            ),
          const SizedBox(height: 12),
        ],
      ),
    );
  }

  /// 继续观看段：宽卡（封面＋标题＋集号＋进度条），点开
  /// 走既有打开链、播放器按历史续播。
  Widget _continueSection(BuildContext context) {
    final entries = data.continueWatching;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(homeGutter, 14, homeGutter, 6),
          child: Row(
            children: [
              const Text(
                '继续观看',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Text(
                '${entries.length}',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        SizedBox(
          height: 118,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: homeGutter),
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              return Padding(
                padding: EdgeInsets.only(
                  right: index == entries.length - 1 ? 0 : homeGridGap,
                ),
                child: _ContinueWatchingCard(
                  entry: entry,
                  onTap: onTapContinue == null
                      ? null
                      : () => onTapContinue!(entry),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _section(
    BuildContext context, {
    required String title,
    required List<PanMediaWallEntry> entries,
    required String? seeAllCategoryId,
  }) {
    // 2026-12-01 改版：内容行统一横版 16:9 卡（向星辰115
    // TV 海报墙看齐），卡高随文字缩放留够标题+年份两行。
    const cardWidth = PanMediaWideCard.width;
    final rowHeight = panWideCardRowHeight(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(homeGutter, 14, homeGutter, 6),
          child: Row(
            children: [
              Text(
                title,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${entries.length}',
                style: TextStyle(
                  fontSize: 13,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              if (onSeeAllGroup != null && seeAllCategoryId != null)
                TextButton(
                  key: ValueKey('pan-media-wall-seeall-$title'),
                  onPressed: () => onSeeAllGroup!(seeAllCategoryId),
                  child: const Text('全部 ›'),
                ),
            ],
          ),
        ),
        SizedBox(
          height: rowHeight,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: homeGutter),
            itemCount: entries.length,
            itemBuilder: (context, index) {
              final entry = entries[index];
              return Padding(
                padding: EdgeInsets.only(
                  right: index == entries.length - 1 ? 0 : homeGridGap,
                ),
                child: SizedBox(
                  width: cardWidth,
                  child: GestureDetector(
                    key: ValueKey('pan-media-wall-wrap-${entry.itemKey}'),
                    behavior: HitTestBehavior.deferToChild,
                    onLongPress: () => onLongPressEntry(entry),
                    child: PanMediaWideCard(
                      key: ValueKey('pan-media-wall-card-${entry.itemKey}'),
                      entry: entry,
                      subtitle: _subtitle(context, entry),
                      onTap: () => onTapEntry(entry),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 横版卡横滑行高：图高＋间距＋标题/年份两行（随文字缩
/// 放）。媒体墙与全局搜索网盘段共用同一口径。
double panWideCardRowHeight(BuildContext context) =>
    PanMediaWideCard.imageHeight +
    8 +
    MediaQuery.textScalerOf(context).scale(36);

/// 横版卡图源（纯函数）：横版图优先——无水印原图（最大
/// 档）→ 横版封面 → 竖海报（卡面居中裁切兜底）。
String panWallWideImage(PanMediaWallEntry entry) {
  final meta = entry.meta;
  if (meta != null && meta.coverNoWatermark.isNotEmpty) {
    return meta.coverNoWatermark;
  }
  if (entry.backdrop.isNotEmpty) return entry.backdrop;
  return entry.cover;
}

/// 横版 16:9 卡（2026-12-01 媒体墙改版，向星辰115 TV 海
/// 报墙看齐）：图区 16:9、左上评分角标（只显刮到的真评
/// 分，没评分不显）、标题＋年份在卡下。图走 [StoryCover]
/// 既有加载链，横图优先、无横图时竖海报居中裁切。
class PanMediaWideCard extends StatelessWidget {
  const PanMediaWideCard({
    super.key,
    required this.entry,
    required this.onTap,
    this.subtitle,
  });

  static const double width = 176;
  static const double imageHeight = width * 9 / 16;

  final PanMediaWallEntry entry;
  final VoidCallback onTap;

  /// 卡下第二行补充（页面拼的年份·女优·评分/来源盘）；
  /// 缺省只显年份行（年份本身也可能为空，那就只剩标题）。
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final image = panWallWideImage(entry);
    return GestureDetector(
      behavior: HitTestBehavior.deferToChild,
      onTap: onTap,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              width: width,
              height: imageHeight,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  StoryCover(
                    item: MediaItem(
                      id: entry.itemId,
                      title: entry.title,
                      cover: image,
                      author: '',
                      badge: '',
                      ep: '',
                      kind: 'film',
                    ),
                    cacheWidth: 512,
                  ),
                  if (entry.rating.isNotEmpty)
                    Positioned(
                      left: 6,
                      top: 6,
                      child: Container(
                        key: ValueKey('pan-media-wide-rating-${entry.itemKey}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.amber.shade700,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '★ ${entry.rating}',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  if (entry.isFolder)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        key: ValueKey('pan-media-wide-folder-${entry.itemKey}'),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black54,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Text(
                          '文件夹',
                          style: TextStyle(color: Colors.white, fontSize: 11),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            entry.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
          ),
          Text(
            subtitle ?? (entry.year.isNotEmpty ? entry.year : ''),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

String _clockText(double seconds) {
  final total = seconds.isFinite && seconds > 0 ? seconds.round() : 0;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final s = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = s.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

/// 继续观看宽卡：16:9 封面＋播放标、标题、集号/进度行、
/// 底部进度条。点开走页面既有打开链。
class _ContinueWatchingCard extends StatelessWidget {
  const _ContinueWatchingCard({required this.entry, required this.onTap});

  final PanContinueWatchingEntry entry;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    const width = 168.0;
    return SizedBox(
      width: width,
      child: GestureDetector(
        key: ValueKey('pan-media-continue-wrap-${entry.itemKey}'),
        behavior: HitTestBehavior.deferToChild,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: SizedBox(
                width: width,
                height: 76,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    StoryCover(
                      item: MediaItem(
                        id: entry.itemId,
                        title: entry.title,
                        cover: entry.cover,
                        author: '',
                        badge: '',
                        ep: '',
                        kind: 'film',
                      ),
                      cacheWidth: 336,
                    ),
                    const Center(
                      child: Icon(
                        Icons.play_circle_fill,
                        color: Colors.white70,
                        size: 30,
                      ),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      child: LinearProgressIndicator(
                        value: entry.progress,
                        minHeight: 3,
                        backgroundColor: Colors.black38,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 5),
            Text(
              entry.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
            Text(
              [
                if (entry.episodeIndex != null)
                  '第 ${entry.episodeIndex! + 1} 集',
                '看到 ${_clockText(entry.positionSec)} / ${_clockText(entry.durationSec)}',
              ].join(' · '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// hero 大图轮播：背图铺满＋底部渐变＋标题/评分/年份·分类
/// 行＋圆点；6 秒自动翻页，用户手滑后从当前页续计时。
/// 评分只在刮削真值非空时显角标，缺项整行可为空——不编造。
/// 缺横版背图时降级（Yumilo 参照凡人自补）：竖封面放大
/// 模糊垫底＋左下前景海报小卡，标题行右移让位。
class PanMediaHeroCarousel extends StatefulWidget {
  const PanMediaHeroCarousel({
    super.key,
    required this.entries,
    required this.onTapEntry,
  });

  final List<PanMediaWallEntry> entries;
  final PanMediaWallTap onTapEntry;

  @override
  State<PanMediaHeroCarousel> createState() => _PanMediaHeroCarouselState();
}

class _PanMediaHeroCarouselState extends State<PanMediaHeroCarousel> {
  final _controller = PageController();
  Timer? _timer;
  var _index = 0;

  @override
  void initState() {
    super.initState();
    _armTimer();
  }

  @override
  void didUpdateWidget(PanMediaHeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entries.length != widget.entries.length) {
      if (_index >= widget.entries.length) _index = 0;
      _armTimer();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _armTimer() {
    _timer?.cancel();
    if (widget.entries.length < 2) return;
    _timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (!mounted || !_controller.hasClients) return;
      final next = (_index + 1) % widget.entries.length;
      _controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeInOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final entries = widget.entries;
    if (entries.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      key: const ValueKey('pan-media-hero'),
      height: 248,
      child: Stack(
        children: [
          PageView.builder(
            controller: _controller,
            itemCount: entries.length,
            onPageChanged: (index) {
              setState(() => _index = index);
              _armTimer();
            },
            itemBuilder: (context, index) {
              final entry = entries[index];
              final hasBackdrop = entry.backdrop.isNotEmpty;
              final blurredFallback = !hasBackdrop && entry.cover.isNotEmpty;
              Widget coverImage(String url, int cacheWidth) => StoryCover(
                item: MediaItem(
                  id: entry.itemId,
                  title: entry.title,
                  cover: url,
                  author: '',
                  badge: '',
                  ep: '',
                  kind: 'film',
                ),
                cacheWidth: cacheWidth,
              );
              return GestureDetector(
                key: ValueKey('pan-media-hero-page-${entry.itemKey}'),
                behavior: HitTestBehavior.opaque,
                onTap: () => widget.onTapEntry(entry),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (hasBackdrop)
                      coverImage(entry.backdrop, 1080)
                    else if (blurredFallback)
                      ImageFiltered(
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: 18,
                          sigmaY: 18,
                        ),
                        child: coverImage(entry.cover, 540),
                      )
                    else
                      coverImage('', 1080),
                    const DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.transparent, Colors.black87],
                          stops: [0.45, 1],
                        ),
                      ),
                    ),
                    if (blurredFallback)
                      Positioned(
                        key: const ValueKey('pan-media-hero-poster'),
                        left: homeGutter,
                        bottom: 30,
                        width: 62,
                        child: AspectRatio(
                          aspectRatio: 5 / 7,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: coverImage(entry.cover, 186),
                          ),
                        ),
                      ),
                    Positioned(
                      left: blurredFallback ? homeGutter + 74 : homeGutter,
                      right: homeGutter,
                      bottom: 26,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            entry.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 20,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              if (entry.rating.isNotEmpty) ...[
                                Container(
                                  key: const ValueKey('pan-media-hero-rating'),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.amber.shade700,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '★ ${entry.rating}',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                              ],
                              Expanded(
                                child: Text(
                                  [
                                    if (entry.year.isNotEmpty) entry.year,
                                    panWallCategoryLabel(entry.categoryId),
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                    fontSize: 13,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
          if (entries.length > 1)
            Positioned(
              left: 0,
              right: 0,
              bottom: 8,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var i = 0; i < entries.length; i++)
                    Container(
                      width: i == _index ? 14 : 6,
                      height: 6,
                      margin: const EdgeInsets.symmetric(horizontal: 2.5),
                      decoration: BoxDecoration(
                        color: i == _index
                            ? Colors.white
                            : Colors.white38,
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
