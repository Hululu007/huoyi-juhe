import 'dart:async';

import 'package:flutter/material.dart';

import '../models/audio_extra.dart';
import '../models/audio_time_track.dart';
import '../models/chapter_media.dart';
import '../models/media_item.dart';
import '../services/audio_history.dart';
import '../services/drama_playback.dart';
import '../services/drama_site_content.dart';
import '../services/library_store.dart';
import '../services/shelf_store.dart';
import '../widgets/xp/xp_dialog.dart';
import 'audio_page.dart';

/// 内置听书源 → 番茄听书播放器（[AudioPage]）的桥。
///
/// 番茄那套播放器（大封面、「智能朗读 · 真人讲书」、1x 倍速、定时、
/// 目录、边听边读）本来就靠注入 loader 驱动：只要给齐
/// sourceLoader / voicesLoader / extrasLoader / subtitleLoader /
/// timePointLoader，它就完全走本地注入，不再碰番茄接口。内置第三方源
/// 只需要把「集 + 取流」映射成 [AudioSource]。
///
/// 约定：bookId 统一 `engine:<siteId>:<seriesId>`，与引擎书架、历史
/// 同一套身份，收藏和续听位置都对得上。
typedef EngineAudioSourceResolver = Future<DramaPlaySource> Function(
  Chapter chapter,
);

/// 内置听书源的书架身份。
String engineAudioBookId(String siteId, String seriesId) =>
    'engine:$siteId:$seriesId';

/// 用番茄听书播放器打开内置源的某一集。
Future<void> openEngineAudioPlayback(
  BuildContext context, {
  required String siteId,
  required String seriesId,
  required String title,
  required String cover,
  required List<Chapter> chapters,
  required EngineAudioSourceResolver resolveSource,
  int startIndex = 0,
  bool autoplay = true,
}) async {
  if (chapters.isEmpty) return;
  final index = startIndex.clamp(0, chapters.length - 1);
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AudioPage(
        bookId: engineAudioBookId(siteId, seriesId),
        title: title,
        cover: cover,
        chapters: chapters,
        startIndex: index,
        autoplay: autoplay,
        resumeSession: false,
        sourceLoader: (itemId, {toneId}) async {
          Chapter? chapter;
          for (final candidate in chapters) {
            if (candidate.itemId == itemId) {
              chapter = candidate;
              break;
            }
          }
          if (chapter == null) throw StateError('目录里没有这一集');
          final source = await resolveSource(chapter);
          return AudioSource(
            itemId: itemId,
            url: source.url,
            keyHex: source.keyHex,
            toneId: toneId ?? '0',
          );
        },
        // 内置源没有番茄那套音色表：只留「原声」，音色区不空也不报错。
        voicesLoader: () async => const [AudioVoice(id: '0', label: '原声')],
        // 番茄的书评/音效数据内置源没有，恒给空集，播放器照常跑。
        extrasLoader: (_) async => const AudioExtras(),
        subtitleLoader: (_, __) async => SubtitleTrack.empty,
        timePointLoader: (_, __) async => AudioTimeTrack.empty,
        directoryLoader: (_) async => chapters,
      ),
    ),
  );
}

/// 内置听书源的详情页（对齐番茄听书详情页版式）。
///
/// 番茄原生听书详情页是「封面 + 书名 + 站点/集数 + 简介 + 目录 + 底部
/// 继续收听」，不是影视那套剧集宫格。内置源以前被送进 SeriesDetailPage
/// 就成了「共 302 集 + 追剧 + 选集」，点下去还落到视频内核，于是黑屏。
/// 这里给它听书自己的路：详情页只做目录与续听，播放一律进 [AudioPage]。
class EngineAudioDetailPage extends StatefulWidget {
  const EngineAudioDetailPage({
    super.key,
    required this.siteId,
    required this.siteName,
    required this.seriesId,
    required this.title,
    required this.cover,
    this.synopsis = '',
    this.initialEpisodes = const [],
    this.loadEpisodes,
    this.loadSynopsis,
    this.resolveSource,
    this.onSwitchSource,
  });

  final String siteId;
  final String siteName;
  final String seriesId;
  final String title;
  final String cover;
  final String synopsis;

  /// 进来时已知的目录（书城列表页可能已经拿到一部分）。
  final List<DramaSiteEpisode> initialEpisodes;

  /// 目录加载器：负责拉整本目录。为 null 时只用 [initialEpisodes]。
  final Future<List<DramaSiteEpisode>> Function()? loadEpisodes;

  /// 简介加载器：进来时可能还没拉过详情，页面自己补一次。
  final Future<String> Function()? loadSynopsis;

  /// 取流：把一集解析成可播地址。为 null 时点集给一句提示。
  final EngineAudioSourceResolver? resolveSource;

  /// 换源入口（与阅读页同一套换源）。
  final VoidCallback? onSwitchSource;

  @override
  State<EngineAudioDetailPage> createState() => _EngineAudioDetailPageState();
}

class _EngineAudioDetailPageState extends State<EngineAudioDetailPage> {
  static const _bgTop = Color(0xFF2A1748);
  static const _bgBottom = Color(0xFF170E28);
  static const _card = Color(0xFF241636);
  static const _accent = Color(0xFF7C4DFF);
  static const _dim = Color(0xFFA697BE);

  List<Chapter> _chapters = const [];
  bool _loading = true;
  String _error = '';
  bool _synopsisOpen = false;
  String _synopsis = '';
  int _resumeIndex = 0;

  String get _bookId => engineAudioBookId(widget.siteId, widget.seriesId);

  @override
  void initState() {
    super.initState();
    _synopsis = widget.synopsis;
    unawaited(_loadSynopsis());
    _seedFromInitial();
    unawaited(_loadCatalog());
    unawaited(_loadResume());
  }

  void _seedFromInitial() {
    if (widget.initialEpisodes.isEmpty) return;
    _chapters = [
      for (final episode in widget.initialEpisodes)
        Chapter(itemId: episode.videoId, title: episode.title, volumeName: ''),
    ];
    _loading = false;
  }

  Future<void> _loadResume() async {
    try {
      final entry = await AudioHistory(LibraryStore.instance).load(_bookId);
      final index = entry?['index'];
      if (!mounted || index is! int) return;
      setState(() => _resumeIndex = index);
    } catch (_) {
      // 历史读不到就从第一集开始，不影响详情页。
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
    final resolve = widget.resolveSource;
    if (resolve == null) {
      _toast('这个源暂时取不到播放地址');
      return;
    }
    if (_chapters.isEmpty) return;
    await openEngineAudioPlayback(
      context,
      siteId: widget.siteId,
      seriesId: widget.seriesId,
      title: widget.title,
      cover: widget.cover,
      chapters: _chapters,
      resolveSource: resolve,
      startIndex: index,
    );
    if (!mounted) return;
    await _loadResume();
    if (mounted) setState(() {});
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  void _openCatalog() {
    if (_chapters.isEmpty) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        title: Text('全部 ${_chapters.length} 集'),
        content: SizedBox(
          width: double.maxFinite,
          height: 380,
          child: ListView.builder(
            itemCount: _chapters.length,
            itemBuilder: (_, index) {
              final chapter = _chapters[index];
              final playing = index == _resumeIndex;
              return ListTile(
                dense: true,
                title: Text(
                  chapter.title.trim().isEmpty
                      ? '第 ${index + 1} 集'
                      : chapter.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: playing ? _accent : null,
                    fontWeight: playing ? FontWeight.w600 : null,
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
      backgroundColor: _bgBottom,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [_bgTop, _bgBottom],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              _topBar(),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    _header(),
                    const SizedBox(height: 20),
                    _synopsisBlock(),
                    const SizedBox(height: 8),
                    _catalogBlock(),
                  ],
                ),
              ),
              _bottomBar(),
            ],
          ),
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
            color: Colors.white,
          ),
          const Spacer(),
          if (_error.isNotEmpty)
            IconButton(
              tooltip: '重试',
              onPressed: () => unawaited(_loadCatalog()),
              icon: const Icon(Icons.refresh_rounded, size: 20),
              color: Colors.white,
            ),
          TextButton.icon(
            onPressed: () => unawaited(_addToShelf()),
            icon: const Icon(Icons.add_rounded, size: 16),
            label: const Text('书架'),
            style: TextButton.styleFrom(
              foregroundColor: Colors.white,
              backgroundColor: Colors.white.withValues(alpha: 0.12),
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

  Future<void> _addToShelf() async {
    try {
      await ShelfStore.instance.add(
        MediaItem(
          id: _bookId,
          kind: 'audio',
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

  Widget _header() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: 104,
            height: 138,
            child: widget.cover.isEmpty
                ? Container(
                    color: _card,
                    child: const Icon(Icons.headphones_rounded,
                        color: _dim, size: 30),
                  )
                : Image.network(
                    widget.cover,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      color: _card,
                      child: const Icon(Icons.headphones_rounded,
                          color: _dim, size: 30),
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
                  color: Colors.white,
                  fontSize: 20,
                  height: 1.25,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  if (widget.siteName.isNotEmpty) widget.siteName,
                  if (_chapters.isNotEmpty) '共${_chapters.length}集',
                ].join(' · '),
                style: const TextStyle(color: _dim, fontSize: 12),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _tag('智能朗读 · 真人讲书'),
                  if (widget.siteName.isNotEmpty) _tag(widget.siteName),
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
        color: Colors.white.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Text(text, style: const TextStyle(color: _dim, fontSize: 11)),
    );
  }

  Widget _sectionTitle(String title, {Widget? trailing}) {
    return Row(
      children: [
        Text(
          title,
          style: const TextStyle(
            color: Colors.white,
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
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.82),
              fontSize: 13,
              height: 1.55,
            ),
          ),
        ),
        const SizedBox(height: 4),
        GestureDetector(
          onTap: () => setState(() => _synopsisOpen = !_synopsisOpen),
          child: Text(
            _synopsisOpen ? '收起' : '展开',
            style: const TextStyle(color: _accent, fontSize: 12),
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
                    '共${_chapters.length}集 · 全部 ›',
                    style: const TextStyle(fontSize: 12),
                  ),
                ),
        ),
        const SizedBox(height: 6),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child:
                    CircularProgressIndicator(strokeWidth: 2, color: _accent),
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
    final start = _resumeIndex.clamp(0, _chapters.length - 1);
    final end = (start + 3).clamp(0, _chapters.length);
    return [
      for (var index = start; index < end; index++) _chapterRow(index),
    ];
  }

  Widget _chapterRow(int index) {
    final chapter = _chapters[index];
    final playing = index == _resumeIndex;
    final label =
        chapter.title.trim().isEmpty ? '第 ${index + 1} 集' : chapter.title.trim();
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
                  color:
                      playing ? _accent : Colors.white.withValues(alpha: 0.9),
                  fontSize: 14,
                  fontWeight: playing ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (playing)
              const Text('读到这里',
                  style: TextStyle(color: _accent, fontSize: 11)),
          ],
        ),
      ),
    );
  }

  Widget _bottomBar() {
    final label = _chapters.isEmpty
        ? '继续收听'
        : '继续收听 · 第${_resumeIndex.clamp(0, _chapters.length - 1) + 1}集';
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      decoration: const BoxDecoration(
        color: Color(0xFF1C1130),
        border: Border(top: BorderSide(color: Color(0x22FFFFFF))),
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
              onPressed: _chapters.isEmpty
                  ? null
                  : () => unawaited(_play(_resumeIndex)),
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
