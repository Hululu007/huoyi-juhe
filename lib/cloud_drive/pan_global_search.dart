/// 全局搜索的网盘段（2026-12-01 媒体墙改版件②）：网盘页
/// 自己的搜索栏删除后，搜网盘统一走 App 主搜索这一段。
///
/// 口径：
/// - 数据源只有刮削记录（[PanScrapeCache.allRecords]）：
///   只搜已刮成的条目，不实时翻网盘目录、不触发刮削；
/// - 匹配两路：标题包含（不分大小写）＋番号归一匹配
///   （[avCodesMatch] 现行通用规则：前缀形/正形键集合交
///   集判定，SSIS-001 与 ssis001、渠道前缀形都算同一部）；
/// - 候选集与媒体墙同一套组墙口径（去重/分类/标题/封面
///   都复用 [buildPanMediaWall] 的正记录），文件夹条目不
///   进搜索结果（点结果要进详情/播放，文件夹没有直达播
///   放口径，留在网盘页里浏览）；
/// - 点卡走网盘页墙卡同一直达链：凭记录自带文件名先给
///   引擎种条目，再走 [openDramaSiteItem] 既有详情/播放
///   链；定位不了留在原地给中文原因，不弹坏详情页。
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../actress/actress_models.dart' show avCodesMatch;
import '../services/drama_site_content.dart';
import '../services/drama_site_play.dart';
import '../services/source_registry.dart';
import '../widgets/home/home_shelf.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'cloud_drive_client.dart';
import 'cloud_drive_engine.dart';
import 'pan_media_wall.dart';
import 'pan_scrape_auto_queue.dart';
import 'pan_scrape_cache.dart';
import 'pan_scrape_settings.dart';

/// 网盘段取数（搜索页注入点；生产走 [loadPanGlobalSearch]）。
typedef PanGlobalSearchLoader =
    Future<List<PanMediaWallEntry>> Function(String query);

/// 点网盘段卡片（搜索页注入点；生产走
/// [openPanGlobalSearchEntry]）。
typedef PanGlobalSearchOpener =
    void Function(BuildContext context, PanMediaWallEntry entry);

/// 纯函数：刮削记录 → 命中条目（按落缓存时间倒序）。
///
/// 候选只取组墙正记录（刮成且去重后的一部一条）；负记
/// 录（刮过没刮到、只有文件名）不在「已刮记录」口径内，
/// 不进结果。
List<PanMediaWallEntry> searchPanScrapeRecords(
  Map<String, PanScrapeCacheRecord> records,
  String query, {
  int limit = 20,
}) {
  final q = query.trim();
  if (q.isEmpty || records.isEmpty) return const [];
  final providerScope = <String>{
    for (final itemKey in records.keys)
      if (itemKey.contains('|')) itemKey.substring(0, itemKey.indexOf('|')),
  };
  if (providerScope.isEmpty) return const [];
  final wall = buildPanMediaWall(
    records: records,
    providerScope: providerScope,
  );
  final positives = <PanMediaWallEntry>[
    for (final group in wall.groups) ...group.entries,
  ];
  final qLower = q.toLowerCase();
  final hits = <PanMediaWallEntry>[];
  for (final entry in positives) {
    if (entry.isFolder) continue;
    if (entry.title.toLowerCase().contains(qLower)) {
      hits.add(entry);
      continue;
    }
    final code = _recordCode(entry);
    if (code.isNotEmpty && avCodesMatch(q, code)) hits.add(entry);
  }
  hits.sort((a, b) {
    final byTime = b.atMs.compareTo(a.atMs);
    return byTime != 0 ? byTime : a.itemKey.compareTo(b.itemKey);
  });
  return hits.take(limit).toList();
}

/// 条目的番号：合并元数据带的番号优先，其次稳定钥匙里
/// 的 code 段（老记录 meta 没回填番号时钥匙还认得）。
String _recordCode(PanMediaWallEntry entry) {
  final code = entry.meta?.code ?? '';
  if (code.isNotEmpty) return code;
  if (entry.identityKey.startsWith('code:')) {
    return entry.identityKey.substring(5);
  }
  return '';
}

/// 生产取数：读与网盘页/后台队列共用的同一份刮削缓存
/// （[PanScrapeAutoQueue.sharedCacheFor]），只读不写；
/// 读不到（首启/无缓存）按空结果，段静默不出。
Future<List<PanMediaWallEntry>> loadPanGlobalSearch(String query) async {
  var settings = PanScrapeDefaults.settings;
  try {
    settings = await PanScrapeSettingsStore().load();
  } catch (_) {
    // 设置读不到用出厂默认档：sharedCacheFor 只认缓存实
    // 例同一性，设置内容不影响读到哪份缓存。
  }
  final records = await PanScrapeAutoQueue.sharedCacheFor(
    settings,
  ).allRecords();
  return searchPanScrapeRecords(records, query);
}

/// 点结果直达（与网盘页墙卡同口径）：文件名缺（老记录）
/// → 不导航、给中文原因；有文件名 → 取该盘客户端先种
/// 条目，种成才走既有打开链；取不到客户端（未登录等）
/// 同样留在原地给原因。
Future<void> openPanGlobalSearchEntry(
  BuildContext context,
  PanMediaWallEntry entry,
) async {
  void notice(String message) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  if (entry.fileName.isEmpty) {
    notice('这条记录是早先刮的，缺文件名没法直达，进网盘文件夹打开一次就恢复');
    return;
  }
  DramaSiteContentClient? client;
  try {
    client = await SourceRegistry.instance.clientFor(
      'cloud:${entry.providerId}',
    );
  } catch (_) {
    client = null;
  }
  if (!context.mounted) return;
  if (client is CloudDriveContentClient) {
    final seeded = await client.seedFileEntry(
      fileId: _fileIdOf(entry.itemId),
      fileName: entry.fileName,
    );
    if (!context.mounted) return;
    if (!seeded) {
      notice('这个网盘还没登录或暂时取不到这条文件，先在网盘文件夹里打开一次');
      return;
    }
  }
  // 取不到网盘客户端（登记表未就绪等）不误伤、直接走原
  // 打开链，与网盘页墙卡同一口径。
  await openDramaSiteItem(
    context,
    'cloud:${entry.providerId}',
    DramaSiteItem(id: entry.itemId, title: entry.title, cover: entry.cover),
  );
}

/// 条目 id → 网盘文件 id（与网盘页墙卡同口径）。
String _fileIdOf(String itemId) {
  var id = itemId;
  if (id.startsWith('cloud:')) id = id.substring('cloud:'.length);
  return CloudDriveEngine.fileIdOf(id);
}

/// 网盘段 sliver 组（搜索页综合页签）：版式与演员库段同
/// 一套段头，卡片用媒体墙横版卡；没结果且不在加载时整
/// 组不出（空段不渲染）。
List<Widget> panSearchSectionSlivers({
  required BuildContext context,
  required bool loading,
  required List<PanMediaWallEntry>? result,
  required PanGlobalSearchOpener onTap,
}) {
  if (result == null) {
    if (!loading) return const [];
    return [
      SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(homeGutter, 20, homeGutter, 8),
          child: Row(
            children: [
              const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: moyiMutedOnDark,
                ),
              ),
              const SizedBox(width: 8),
              const Text(
                '正在搜索网盘…',
                style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
              ),
            ],
          ),
        ),
      ),
    ];
  }
  if (result.isEmpty) return const [];
  return [
    SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(homeGutter, 20, homeGutter, 8),
        child: Row(
          children: [
            const Text(
              '网盘',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${result.length} 部',
              style: const TextStyle(fontSize: 12, color: moyiMutedOnDark),
            ),
          ],
        ),
      ),
    ),
    SliverToBoxAdapter(
      child: SizedBox(
        height: panWideCardRowHeight(context),
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          itemCount: result.length,
          itemBuilder: (context, index) {
            final entry = result[index];
            return Padding(
              padding: EdgeInsets.only(
                right: index == result.length - 1 ? 0 : homeGridGap,
              ),
              child: SizedBox(
                width: PanMediaWideCard.width,
                child: PanMediaWideCard(
                  key: ValueKey('pan-search-card-${entry.itemKey}'),
                  entry: entry,
                  onTap: () => onTap(context, entry),
                ),
              ),
            );
          },
        ),
      ),
    ),
  ];
}
