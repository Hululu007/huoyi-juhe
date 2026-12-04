import 'dart:async';

import 'package:flutter/material.dart';

import '../models/media_item.dart';
import '../services/drama_site_content.dart';
import '../services/engine_reading_store.dart';
import '../services/shelf_store.dart';
import '../widgets/xp/xp_dialog.dart';

/// 内置小说 / 漫画源的详情页（对齐番茄「书详情」版式）。
///
/// 以前内置源一律塞进影视那套 [SeriesDetailPage]：封面旁边是「追剧、
/// 共 302 集、选集宫格」，读者点进去像在看剧，漫画也一样。这里换成
/// 品类自己的样子——封面 + 书名 + 站点/章节数 + 简介 + 目录 + 底部
/// 「继续阅读」，点开直接进阅读器（小说）或漫画阅读页（漫画）。
///
/// 只负责「看」和「选」，真正的播放/阅读动作由 [onPlay] 交回调用方，
/// 免得多一条跟 openDramaSitePlayback 抢活的实现。
class EngineReadingDetailPage extends StatefulWidget {
  const EngineReadingDetailPage({
    super.key,
    required this.kind,
    required this.siteId,
    required this.siteName,
    required this.seriesId,
    required this.title,
    required this.cover,
    this.synopsis = '',
    this.initialEpisodes = const [],
    this.loadEpisodes,
    this.loadSynopsis,
    this.onPlay,
    this.onSwitchSource,
  });

  /// `book` = 小说，`manga` = 漫画。
  final String kind;
  final String siteId;
  final String siteName;
  final String seriesId;
  final String title;
  final String cover;
  final String synopsis;
  final List<DramaSiteEpisode> initialEpisodes;
  final Future<List<DramaSiteEpisode>> Function()? loadEpisodes;

  /// 简介加载器：进来时可能还没拉过详情，页面自己补一次。
  final Future<String> Function()? loadSynopsis;

  /// 点章 / 点底部主按钮：把整份目录和起始位置交回调用方开阅读。
  final Future<void> Function(List<Chapter> chapters, int startIndex)? onPlay;

  /// 换源入口（与阅读页同一套换源）。
  final VoidCallback? onSwitchSource;

  @override
  State<EngineReadingDetailPage> createState() =>
      _EngineReadingDetailPageState();
}

class _EngineReadingDetailPageState extends State<EngineReadingDetailPage> {
  static const _ink = Color(0xFF1F1F24);
  static const _dim = Color(0xFF8C8C99);
  static const _paper = Color(0xFFF7F7FA);

  bool get _isManga => widget.kind == 'manga';
  Color get _accent =>
      _isManga ? const Color(0xFFFF5C8A) : const Color(0xFFFF6A2F);
  String get _unit => _isManga ? '话' : '章';

  List<Chapter> _chapters = const [];
  bool _loading = true;
  String _error = '';
  bool _synopsisOpen = false;
  String _synopsis = '';
  int _lastIndex = 0;

  @override
  void initState() {
    super.initState();
    _synopsis = widget.synopsis;
    unawaited(_loadSynopsis());
    _seedFromInitial();
    unawaited(_loadCatalog());
    unawaited(_loadProgress());
  }

  void _seedFromInitial() {
    if (widget.initialEpisodes.isEmpty) return;
    _chapters = [
      for (final episode in widget.initialEpisodes)
        Chapter(itemId: episode.videoId, title: episode.title, volumeName: ''),
    ];
    _loading = false;
  }

  Future<void> _loadProgress() async {
    try {
      final index = await EngineReadingStore.instance.lastIndex(
        widget.siteId,
        widget.seriesId,
      );
      if (!mounted) return;
      setState(() => _lastIndex = index);
    } catch (_) {
      // 读不到进度就从第一章开始，不影响详情页。
    }
  }

  Future<void> _loadSynopsis() async {
    final loader = widget.loadSynopsis;
    if (loader == null) return;
    try {
      final text = (await loader()).trim();
      if (!mounted || text.isEmpty) return;
      setState(() => _synopsis = text);
    } catch (_) {
      // 简介取不到就不显示，不影响目录和阅读。
    }
  }

  Future<void> _loadCatalog() async {
    final loader = widget.loadEpisodes;
    if (loader == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    if (mounted && _chapters.isEmpty) setState(() => _loading = true);
    try {
      final episodes = await loader();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = episodes.isEmpty ? '这个源没给目录' : '';
        if (episodes.isNotEmpty) {
          _chapters = [
            for (final episode in episodes)
              Chapter(
                itemId: episode.videoId,
                title: episode.title,
                volumeName: '',
              ),
          ];
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _chapters.isEmpty ? '目录没取到，点右上角重试' : '';
      });
    }
  }

  Future<void> _play(int index) async {
    final onPlay = widget.onPlay;
    if (onPlay == null || _chapters.isEmpty) return;
    await onPlay(_chapters, index.clamp(0, _chapters.length - 1));
    if (!mounted) return;
    await _loadProgress();
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  Future<void> _addToShelf() async {
    try {
      await ShelfStore.instance.add(
        MediaItem(
          id: 'engine:${widget.siteId}:${widget.seriesId}',
          kind: widget.kind,
          title: widget.title,
          cover: widget.cover,
          author: '',
          badge: '',
          ep: '',
          source: 'engine:${widget.siteId}',
          seriesId: widget.seriesId,
        ),
      );
      _toast('已加入书架');
    } catch (_) {
      _toast('加书架没成功');
    }
  }

  void _openCatalog() {
    if (_chapters.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        title: Text('全部 ${_chapters.length} $_unit'),
        content: SizedBox(
          width: double.maxFinite,
          height: 400,
          child: ListView.builder(
            itemCount: _chapters.length,
            itemBuilder: (_, index) {
              final chapter = _chapters[index];
              final current = index == _lastIndex;
              return ListTile(
                dense: true,
                title: Text(
                  chapter.title.trim().isEmpty
                      ? '第 ${index + 1} $_unit'
                      : chapter.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: current ? _accent : _ink,
                    fontWeight: current ? FontWeight.w600 : null,
                  ),
                ),
                onTap: () {
                  Navigator.of(dialogContext).pop();
                  unawaited(_play(index));
                },
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _paper,
      body: SafeArea(
        child: Column(
          children: [
            _topBar(),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                children: [
                  _header(),
                  const SizedBox(height: 18),
                  _synopsisBlock(),
                  const SizedBox(height: 10),
                  _catalogBlock(),
                ],
              ),
            ),
            _bottomBar(),
          ],
        ),
      ),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 4, 12, 4),
      child: Row(
        children: [
          IconButton(
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
            color: _ink,
          ),
          Expanded(
            child: Text(
              widget.siteName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: _dim, fontSize: 13),
            ),
          ),
          if (_error.isNotEmpty)
            IconButton(
              tooltip: '重试',
              onPressed: () => unawaited(_loadCatalog()),
              icon: const Icon(Icons.refresh_rounded, size: 20),
              color: _ink,
            ),
          TextButton.icon(
            onPressed: () => unawaited(_addToShelf()),
            icon: const Icon(Icons.add_rounded, size: 16),
            label: const Text('书架'),
            style: TextButton.styleFrom(
              foregroundColor: _ink,
              backgroundColor: Colors.black.withValues(alpha: 0.05),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              shape: const StadiumBorder(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 96,
            height: 128,
            child: widget.cover.isEmpty
                ? Container(
                    color: const Color(0xFFE8E8EF),
                    child: Icon(
                      _isManga
                          ? Icons.photo_library_rounded
                          : Icons.menu_book_rounded,
                      color: _dim,
                      size: 28,
                    ),
                  )
                : Image.network(
                    widget.cover,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      color: const Color(0xFFE8E8EF),
                      child: Icon(
                        _isManga
                            ? Icons.photo_library_rounded
                            : Icons.menu_book_rounded,
                        color: _dim,
                        size: 28,
                      ),
                    ),
                  ),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _ink,
                  fontSize: 19,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (widget.siteName.isNotEmpty) widget.siteName,
                  if (_chapters.isNotEmpty) '共${_chapters.length}$_unit',
                ].join(' · '),
                style: const TextStyle(color: _dim, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _tag(_isManga ? '漫画' : '小说'),
                  _tag('连载中'),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _tag(String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: _accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(color: _accent, fontSize: 11),
      ),
    );
  }

  Widget _sectionTitle(String title, {Widget? trailing}) {
    return Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            color: _ink,
            fontSize: 16,
            fontWeight: FontWeight.w700,
          ),
        ),
        const Spacer(),
        if (trailing != null) trailing,
      ],
    );
  }

  Widget _synopsisBlock() {
    final text = _synopsis.trim();
    if (text.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle('简介'),
        const SizedBox(height: 8),
        GestureDetector(
          onTap: () => setState(() => _synopsisOpen = !_synopsisOpen),
          child: Text(
            text,
            maxLines: _synopsisOpen ? null : 3,
            overflow: _synopsisOpen ? null : TextOverflow.ellipsis,
            style: const TextStyle(color: Color(0xFF4A4A55), fontSize: 13, height: 1.6),
          ),
        ),
        const SizedBox(height: 4),
        GestureDetector(
          onTap: () => setState(() => _synopsisOpen = !_synopsisOpen),
          child: Text(
            _synopsisOpen ? '收起' : '展开',
            style: TextStyle(color: _accent, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _catalogBlock() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionTitle(
          '目录',
          trailing: _chapters.isEmpty
              ? null
              : TextButton(
                  onPressed: _openCatalog,
                  style: TextButton.styleFrom(
                    foregroundColor: _dim,
                    minimumSize: const Size(0, 28),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                  ),
                  child: Text(
                    '共${_chapters.length}$_unit · 全部 ›',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
        ),
        const SizedBox(height: 6),
        if (_loading)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2, color: _accent),
              ),
            ),
          )
        else if (_chapters.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
            child: Text(
              _error.isEmpty ? '这个源没给目录' : _error,
              style: const TextStyle(color: _dim, fontSize: 13),
            ),
          )
        else
          ..._visibleRows(),
      ],
    );
  }

  List<Widget> _visibleRows() {
    final start = _lastIndex.clamp(0, _chapters.length - 1);
    final end = (start + 3).clamp(0, _chapters.length);
    return [
      for (var index = start; index < end; index++) _chapterRow(index),
    ];
  }

  Widget _chapterRow(int index) {
    final chapter = _chapters[index];
    final current = index == _lastIndex;
    final label = chapter.title.trim().isEmpty
        ? '第 ${index + 1} $_unit'
        : chapter.title.trim();
    return InkWell(
      onTap: () => unawaited(_play(index)),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: current ? _accent : _ink,
                  fontSize: 14,
                  fontWeight: current ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (current)
              Text(
                '读到这里',
                style: TextStyle(color: _accent, fontSize: 11),
              ),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar() {
    final label = _chapters.isEmpty
        ? '继续阅读'
        : '继续阅读 · 第${_lastIndex.clamp(0, _chapters.length - 1) + 1}$_unit';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(top: BorderSide(color: Color(0x14000000))),
      ),
      child: Row(
        children: [
          if (widget.onSwitchSource != null)
            TextButton.icon(
              onPressed: widget.onSwitchSource,
              icon: const Icon(Icons.swap_horiz_rounded, size: 18),
              label: const Text('换源'),
              style: TextButton.styleFrom(
                foregroundColor: _dim,
                minimumSize: const Size(0, 44),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
          const Spacer(),
          SizedBox(
            height: 46,
            child: FilledButton(
              onPressed:
                  _chapters.isEmpty ? null : () => unawaited(_play(_lastIndex)),
              style: FilledButton.styleFrom(
                backgroundColor: _accent,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 28),
                shape: const StadiumBorder(),
              ),
              child: Text(
                label,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
