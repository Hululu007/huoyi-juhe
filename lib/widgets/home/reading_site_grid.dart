import 'dart:async';

import 'package:flutter/material.dart';

import '../../pages/home_provider.dart' show coreReadingRecommendItem;
import '../../services/drama_site_content.dart';
import '../../services/drama_site_play.dart';
import '../../services/source_registry.dart';
import '../../services/zone_source_gate.dart';
import '../series_detail/moyi_detail_theme.dart';
import 'home_feed_states.dart';
import 'home_media_card.dart';
import 'home_shelf.dart';

/// 阅读区（小说 / 听书 / 漫画）单源目录网格：本区选了某个具体源
/// 时替掉多源合并流，画该源自己的目录（与短剧 / 影视区选站后画
/// DramaSiteGrid 同一个位置、同一套状态形态）。分类由首页的
/// 阅读区分类条切换（categoryId 传入），翻页走底部「加载更多」。
///
/// 取数客户端：核心阅读站走 readingSiteContentClient（与合并
/// 分类页同一路），其余源（导入书源、站点库阅读站）走登记表
/// clientFor。卡片映射走 coreReadingRecommendItem（source 打
/// `engine:<siteId>` 前缀），点卡走 openDramaSiteItem 站内详情
/// 链路——小说进阅读详情、听书进听书详情、漫画进漫画详情，与
/// 合并流点卡去向一致，保证「切换后消费端用新源」：目录、详情、
/// 章节都出自所选源。
class ReadingSiteGrid extends StatefulWidget {
  const ReadingSiteGrid({
    super.key,
    required this.siteId,
    required this.zone,
    required this.categoryId,
    required this.gridWidth,
    this.client,
  });

  final String siteId;
  final ReadingZone zone;
  final String categoryId;
  final double gridWidth;

  /// 测试注入的客户端；为空时走核心阅读工厂 / 登记表解析。
  final DramaSiteContentClient? client;

  @override
  State<ReadingSiteGrid> createState() => _ReadingSiteGridState();
}

class _ReadingSiteGridState extends State<ReadingSiteGrid> {
  DramaSiteContentClient? _client;
  List<DramaSiteItem> _items = [];
  final Set<String> _seenIds = <String>{};
  int _page = 1;
  bool _hasMore = false;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  String? _error;
  bool _errorIsTimeout = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadFirst());
  }

  @override
  void didUpdateWidget(ReadingSiteGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.siteId != widget.siteId) {
      // 换源必须换客户端：清掉上一个源解析出的客户端，别拿旧源
      // 的目录冒充新源（首页按源 + 分类给网格换 Key 时 State 本就
      // 重建，这里是同 Key 直改 siteId 的兜底）。
      _client = null;
    }
    if (oldWidget.siteId != widget.siteId ||
        oldWidget.categoryId != widget.categoryId) {
      unawaited(_loadFirst());
    }
  }

  Future<DramaSiteContentClient?> _resolveClient() async {
    if (_client != null) return _client;
    var client = widget.client ?? readingSiteContentClient(widget.siteId);
    client ??= await SourceRegistry.instance.clientFor(widget.siteId);
    _client = client;
    return client;
  }

  Future<void> _loadFirst() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorIsTimeout = false;
      _loadMoreFailed = false;
    });
    try {
      final client = await _resolveClient();
      if (!mounted) return;
      if (client == null) {
        setState(() {
          _items = [];
          _hasMore = false;
          _loading = false;
          _error = '该站源当前不可用';
        });
        return;
      }
      final page = await client
          .catalog(widget.categoryId, 1)
          .timeout(const Duration(seconds: 45));
      if (!mounted) return;
      _seenIds
        ..clear()
        ..addAll(page.items.map((item) => item.id));
      setState(() {
        _items = page.items;
        _page = 1;
        _hasMore = page.hasMore;
        _loading = false;
      });
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '加载超时';
        _errorIsTimeout = true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final client = await _resolveClient();
      if (!mounted) return;
      if (client == null) throw StateError('该站源当前不可用');
      final next = _page + 1;
      final page = await client
          .catalog(widget.categoryId, next)
          .timeout(const Duration(seconds: 45));
      if (!mounted) return;
      setState(() {
        _page = next;
        _hasMore = page.hasMore;
        _items = [
          ..._items,
          for (final item in page.items)
            if (_seenIds.add(item.id)) item,
        ];
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SliverToBoxAdapter(child: HomeFeedLoading());
    }
    if (_error != null && _items.isEmpty) {
      return SliverToBoxAdapter(
        child: HomeFeedError(
          headline: '故事还在路上',
          message: _errorIsTimeout
              ? '加载超时，请重试。'
              : '暂时无法加载该站源，稍后再试一次。',
          detail: _error!,
          onRetry: _loadFirst,
        ),
      );
    }
    if (_items.isEmpty) {
      return SliverToBoxAdapter(
        child: HomeFeedEmpty(
          title: '暂无内容',
          message: '换个分类，或刷新发现新故事',
          actionLabel: '重新加载',
          onRefresh: _loadFirst,
        ),
      );
    }
    const columns = 3;
    final cardWidth = (widget.gridWidth - (columns - 1) * homeGridGap) / columns;
    final scaler = MediaQuery.textScalerOf(context);
    return SliverMainAxisGroup(
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          sliver: SliverGrid(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              crossAxisSpacing: homeGridGap,
              mainAxisSpacing: 20,
              mainAxisExtent: homeCardExtent(context, cardWidth, scaler),
            ),
            delegate: SliverChildBuilderDelegate((context, index) {
              final item = _items[index];
              return HomeMediaCard(
                item: coreReadingRecommendItem(
                  item,
                  widget.siteId,
                  widget.zone.contentType,
                ),
                coverWidth: cardWidth,
                onTap: () => openDramaSiteItem(context, widget.siteId, item),
              );
            }, childCount: _items.length),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: _loadingMore
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : _loadMoreFailed
                  ? TextButton(
                      onPressed: _loadMore,
                      child: const Text(
                        '加载失败，点我重试',
                        style: TextStyle(color: moyiBodyOnDark),
                      ),
                    )
                  : _hasMore
                  ? TextButton(
                      onPressed: _loadMore,
                      child: const Text(
                        '加载更多',
                        style: TextStyle(color: moyiBodyOnDark),
                      ),
                    )
                  : const Text(
                      '没有更多了',
                      style: TextStyle(color: moyiMutedOnDark, fontSize: 12),
                    ),
            ),
          ),
        ),
      ],
    );
  }
}
