// 挂载库浏览页（2026-11-29 挂载库批）：分类条＋封面标题
// 卡网格。数据只来自挂载库读取器的四样（分类/标题/封面/
// 播放链接），叠加覆盖层里已修过的字段（标题/封面替换值
// 优先）。点卡进详情页（播放与补全都在详情页）。与女优库
// 严格分开：不进演员库名单/分类/搜索，标题明写「挂载库」。

import 'dart:async';

import 'package:flutter/material.dart';

import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'mounted_library.dart';
import 'mounted_library_detail_page.dart';

typedef MountedReaderOpener =
    Future<MountedOpenResult> Function(String path);

/// 挂载库浏览器（分类条＋封面卡网格），**不带 Scaffold/标题**。
///
/// 2026-12-03 用户令：「本地数据库打开不要跳转页面，和女优那边
/// 一样显示挂载 db 的分类数据，本地数据库标题名称不用显示」——
/// 本组件就是给「本地数据库」页直接内嵌用的那一块，进页即见
/// 分类条与封面网格，不再二次跳转。
class MountedLibraryBrowser extends StatefulWidget {
  const MountedLibraryBrowser({
    super.key,
    required this.entry,
    required this.repository,
    required this.store,
    this.readerOpener,
    this.overlayStore,
  });

  final MountedLibraryEntry entry;
  final AppRepository repository;
  final LocalStore store;

  // —— 测试注入口 ——
  final MountedReaderOpener? readerOpener;
  final MountedOverlayStore? overlayStore;

  @override
  State<MountedLibraryBrowser> createState() => _MountedLibraryBrowserState();
}

/// 挂载库独立页：标题（挂载库 · 库名）＋浏览器本体。
/// 本地数据库页现在直接内嵌浏览器，不再走这一页。
class MountedLibraryPage extends StatefulWidget {
  const MountedLibraryPage({
    super.key,
    required this.entry,
    required this.repository,
    required this.store,
    this.readerOpener,
    this.overlayStore,
  });

  final MountedLibraryEntry entry;
  final AppRepository repository;
  final LocalStore store;

  // —— 测试注入口 ——
  final MountedReaderOpener? readerOpener;
  final MountedOverlayStore? overlayStore;

  @override
  State<MountedLibraryPage> createState() => _MountedLibraryPageState();
}

class _MountedLibraryPageState extends State<MountedLibraryPage> {
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text('挂载库 · ${widget.entry.name}')),
      body: MountedLibraryBrowser(
        entry: widget.entry,
        repository: widget.repository,
        store: widget.store,
        readerOpener: widget.readerOpener,
        overlayStore: widget.overlayStore,
      ),
    );
  }
}

class _MountedLibraryBrowserState extends State<MountedLibraryBrowser> {
  static const _pageSize = 60;

  MountedLibraryReader? _reader;
  String? _error;
  bool _loading = true;
  List<({String name, int count})> _categories = const [];
  String? _selectedCategory;
  List<MountedLibraryItem> _items = const [];
  Map<String, MountedRowOverlay> _overlays = const {};
  bool _loadingMore = false;
  bool _hasMore = true;
  final ScrollController _scrollController = ScrollController();

  MountedOverlayStore get _overlayStore =>
      widget.overlayStore ?? MountedOverlayStore.instance;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_open());
  }

  @override
  void dispose() {
    _scrollController.dispose();
    unawaited(_reader?.close() ?? Future<void>.value());
    super.dispose();
  }

  /// 首屏每一步的超时上限（2026-11-30 挂载两 bug 自
  /// 查）：外来库再大再怪，首屏查询也必须有界——超时或
  /// 抛错都落中文原因＋重试，不许无限转圈。
  static const _openTimeout = Duration(seconds: 30);

  Future<void> _open() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final opener = widget.readerOpener ?? MountedLibraryReader.open;
      final result = await opener(widget.entry.path).timeout(_openTimeout);
      if (!mounted) return;
      if (!result.isOk) {
        setState(() {
          _loading = false;
          _error = result.error ?? '这个数据库读不出来';
        });
        return;
      }
      _reader = result.reader;
      final overlays = await _overlayStore
          .forMount(widget.entry.path)
          .timeout(_openTimeout);
      if (!mounted) return;
      final categories = await _reader!.categories().timeout(_openTimeout);
      if (!mounted) return;
      setState(() {
        _overlays = overlays;
        _categories = categories;
        _loading = false;
      });
      await _loadPage(reset: true);
    } on TimeoutException {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '读取这个数据库超时了，可能是文件太大或已经损坏。'
            '可以点重试，或换一个库文件。';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '这个数据库读不出来，可能已经损坏。可以点重试，或换一个库文件。';
      });
    }
  }

  Future<void> _loadPage({required bool reset}) async {
    final reader = _reader;
    if (reader == null || _loadingMore) return;
    if (!reset && !_hasMore) return;
    _loadingMore = true;
    try {
      final rows = await reader
          .items(
            category: _selectedCategory,
            offset: reset ? 0 : _items.length,
            limit: _pageSize,
          )
          .timeout(_openTimeout);
      if (!mounted) return;
      final withOverlay = [
        for (final row in rows) row.withOverlay(_overlays[row.rowKey]),
      ];
      setState(() {
        _items = reset ? withOverlay : [..._items, ...withOverlay];
        _hasMore = rows.length >= _pageSize;
      });
    } on TimeoutException {
      // 首屏超时如实报中文原因（不许无限转圈/静默空白）；
      // 翻页超时保留已出列表，不打断浏览。
      if (!mounted) return;
      if (reset && _items.isEmpty) {
        setState(() {
          _error = '读取作品列表超时了，可能是文件太大或已经损坏。'
              '可以点重试，或换一个库文件。';
        });
      }
    } finally {
      _loadingMore = false;
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 480) {
      unawaited(_loadPage(reset: false));
    }
  }

  Future<void> _selectCategory(String? category) async {
    if (category == _selectedCategory) return;
    setState(() {
      _selectedCategory = category;
      _items = const [];
      _hasMore = true;
    });
    await _loadPage(reset: true);
  }

  Future<void> _openDetail(MountedLibraryItem item) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MountedLibraryDetailPage(
          mountPath: widget.entry.path,
          mountName: widget.entry.name,
          item: item,
          repository: widget.repository,
          store: widget.store,
          overlayStore: widget.overlayStore,
        ),
      ),
    );
    if (!mounted) return;
    // 详情页可能刚修了标题/封面/链接：回页刷新覆盖层叠加。
    final overlays = await _overlayStore.forMount(widget.entry.path);
    if (!mounted) return;
    setState(() {
      _overlays = overlays;
      _items = [
        for (final row in _items) row.withOverlay(overlays[row.rowKey]),
      ];
    });
  }

  @override
  Widget build(BuildContext context) => _buildBody(context);

  Widget _buildBody(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final error = _error;
    if (error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(error, textAlign: TextAlign.center),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: () => unawaited(_open()),
                child: const Text('重试'),
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_categories.isNotEmpty)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
            child: Row(
              children: [
                _categoryChip('全部', null),
                for (final category in _categories)
                  _categoryChip(
                    '${category.name} ${category.count}',
                    category.name,
                  ),
              ],
            ),
          ),
        Expanded(
          child: _items.isEmpty
              ? const Center(child: Text('这个分类下没有作品'))
              : GridView.builder(
                  controller: _scrollController,
                  padding: const EdgeInsets.all(12),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 10,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.58,
                  ),
                  itemCount: _items.length,
                  itemBuilder: (context, index) {
                    final item = _items[index];
                    return _MountedWorkCard(
                      item: item,
                      onTap: () => unawaited(_openDetail(item)),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _categoryChip(String label, String? value) {
    final selected = _selectedCategory == value;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => unawaited(_selectCategory(value)),
      ),
    );
  }
}

class _MountedWorkCard extends StatelessWidget {
  const _MountedWorkCard({required this.item, required this.onTap});

  final MountedLibraryItem item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: double.infinity,
                child: MountedCoverImage(url: item.displayCover),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            item.displayTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 12, height: 1.25),
          ),
          if (item.category.isNotEmpty)
            Text(
              item.category,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                color: Theme.of(context).colorScheme.outline,
              ),
            ),
        ],
      ),
    );
  }
}
