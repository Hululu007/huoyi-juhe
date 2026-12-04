import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/media_item.dart';


class PicsViewerPage extends StatefulWidget {
  const PicsViewerPage({
    super.key,
    required this.seriesTitle,
    required this.episodes,
    required this.startIndex,
    required this.resolve,
    this.onIndexChanged,
    this.onAddToShelf,
    this.onSwitchSource,
  });

  final String seriesTitle;
  final List<Chapter> episodes;
  final int startIndex;
  final Future<List<String>> Function(Chapter episode) resolve;
  final void Function(int index)? onIndexChanged;
  final VoidCallback? onAddToShelf;
  final void Function(int index)? onSwitchSource;

  @override
  State<PicsViewerPage> createState() => _PicsViewerPageState();
}

class _PicsViewerPageState extends State<PicsViewerPage> {
  late int _index = widget.startIndex.clamp(0, widget.episodes.length - 1);
  List<String> _urls = [];
  String? _error;
  bool _loading = false;
  int _page = 0;
  /// 阅读时默认全屏：系统栏收起来，顶栏和底栏点一下才出来。
  bool _chrome = false;
  final PageController _controller = PageController();

  @override
  void initState() {
    super.initState();
    // 看图要的是整块屏幕：系统状态栏和导航栏都收走，退出时还原。
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _load();
  }

  @override
  void dispose() {
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _controller.dispose();
    super.dispose();
  }

  /// 按屏幕宽度降采样解码：条漫长图原尺寸解码会超过 GPU 纹理上限
  /// （常见 4096/8192），部分机型上会画成一格一格的横条。这里按屏幕
  /// 像素宽解码，高度再压到 8192 以内，既省内存也不会画错。
  ImageProvider _providerFor(BuildContext context, String url) =>
      _PicsPage.provider(context, url);

  Future<void> _load() async {
    if (widget.episodes.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
      _page = 0;
    });
    try {
      final urls = await widget.resolve(widget.episodes[_index]);
      if (!mounted) return;
      setState(() {
        _urls = urls;
        _loading = false;
      });
      if (_controller.hasClients) _controller.jumpToPage(0);
      // 首屏第 0 页不会触发 onPageChanged，之前下 1–2 页要等用户
      // 翻到第 1 页才开始预取；开章就把第 1–2 页也预取上。
      for (var i = 1; i <= 2 && i < _urls.length; i++) {
        unawaited(
          precacheImage(
            _providerFor(context, _urls[i]),
            context,
          ).then((_) {}, onError: (_) {}),
        );
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.toString();
        _loading = false;
      });
    }
  }

  void _jump(int delta) {
    final next = _index + delta;
    if (next < 0 || next >= widget.episodes.length) return;
    setState(() => _index = next);
    widget.onIndexChanged?.call(next);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final episode = widget.episodes.isEmpty ? null : widget.episodes[_index];
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: !_chrome
          ? null
          : AppBar(
        backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: Text(episode?.title ?? widget.seriesTitle),
          actions: [
            if (widget.onAddToShelf != null)
              IconButton(
                icon: const Icon(Icons.bookmark_add_outlined),
                tooltip: '加入书架',
                onPressed: widget.onAddToShelf,
              ),
            if (widget.onSwitchSource != null)
              IconButton(
                icon: const Icon(Icons.swap_horiz),
                tooltip: '换源',
                onPressed: () => widget.onSwitchSource!(_index),
              ),
            if (_urls.isNotEmpty)
              Center(
                child: Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Text(
                    '${_page + 1} / ${_urls.length}',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => setState(() => _chrome = !_chrome),
                child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                  ? Center(
                      child: Text(
                        '加载失败：$_error',
                        style: const TextStyle(color: Colors.white),
                      ),
                    )
                  : _urls.isEmpty
                  ? const Center(
                      child: Text(
                        '本章没有图片',
                        style: TextStyle(color: Colors.white),
                      ),
                    )
                  : PageView.builder(
                      controller: _controller,
                      itemCount: _urls.length,
                      onPageChanged: (page) {
                        setState(() => _page = page);
                        // 看到当前页就预取下 1–2 页的图片字节，
                        // 翻页不再现下现等；失败静默，不管它。
                        for (var i = 1; i <= 2; i++) {
                          final next = page + i;
                          if (next >= _urls.length) break;
                          unawaited(
                            precacheImage(
                              _providerFor(context, _urls[next]),
                              context,
                            ).then((_) {}, onError: (_) {}),
                          );
                        }
                      },
                      itemBuilder: (_, i) => _PicsPage(
                        url: _urls[i],
                        cached: i < _urls.length,
                      ),
                    ),
              ),
            ),
            if (_chrome)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: Row(
                  children: [
                    TextButton(
                      onPressed: _index > 0 ? () => _jump(-1) : null,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('上一章'),
                    ),
                    Expanded(
                      child: Text(
                        widget.episodes.isEmpty
                            ? ''
                            : '${_index + 1} / ${widget.episodes.length}',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                    TextButton(
                      onPressed: _index < widget.episodes.length - 1
                          ? () => _jump(1)
                          : null,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white,
                      ),
                      child: const Text('下一章'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
    );
  }
}

/// 单张漫画图：**按屏幕宽度铺满**、长图可上下滚（之前是 BoxFit.contain，
/// 长条图被缩进屏幕里，两边和上下都是空白，看着就是「白边」）。
/// 双击放大、双指缩放仍走 InteractiveViewer，但手势只接管缩放，
/// 上下滚动交给 SingleChildScrollView，两种操作不打架。
class _PicsPage extends StatefulWidget {
  const _PicsPage({required this.url, required this.cached});

  final String url;
  final bool cached;

  /// 按屏幕宽度降采样解码（见 PicsViewerPage._providerFor 的说明）。
  static ImageProvider provider(BuildContext context, String url) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final width = MediaQuery.sizeOf(context).width;
    final target = (width * dpr).round().clamp(320, 1440);
    return ResizeImage(
      NetworkImage(url),
      width: target,
      height: 8192,
      policy: ResizeImagePolicy.fit,
    );
  }

  @override
  State<_PicsPage> createState() => _PicsPageState();
}

class _PicsPageState extends State<_PicsPage> {
  int _attempt = 0;
  bool _failed = false;

  @override
  void didUpdateWidget(_PicsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) {
      _attempt = 0;
      _failed = false;
    }
  }

  void _retry() {
    setState(() {
      _failed = false;
      _attempt++;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              '图片加载失败',
              style: TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 12),
            TextButton(
              onPressed: _retry,
              style: TextButton.styleFrom(foregroundColor: Colors.white),
              child: const Text('重新加载这张'),
            ),
          ],
        ),
      );
    }
    return InteractiveViewer(
      minScale: 1,
      maxScale: 4,
      // 只接管双指缩放：平移会让长图滚不动，滚动交给下面那层。
      panEnabled: false,
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: Image(
          image: _PicsPage.provider(context, widget.url),
          key: ValueKey('${widget.url}#$_attempt'),
          width: double.infinity,
          fit: BoxFit.fitWidth,
          alignment: Alignment.topCenter,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) {
            // errorBuilder 里不能直接 setState，排到下一帧再翻成失败态，
            // 免得 build 期间又触发重建。
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted && !_failed) setState(() => _failed = true);
            });
            return const SizedBox(
              height: 240,
              child: Center(
                child: Text(
                  '图片加载失败',
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
