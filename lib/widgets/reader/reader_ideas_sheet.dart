import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../models/book_comment.dart';
import '../../models/chapter_ideas.dart';
import '../../models/comment_reply.dart';
import '../../services/reader_preferences.dart';
import '../comment_emoji.dart';
import '../comment_images.dart';
import '../home/home_design.dart';
import 'reader_theme.dart';

/// Comments for the paragraph whose bubble was tapped.
///
/// Note: the supplied official screenshot defines the sheet layout — see
/// .agents/notes/implemented/feature/2026-09-11-reader-paragraph-bubble.md
class ReaderIdeasSheet extends StatefulWidget {
  final ChapterIdeas ideas;

  /// Loads one page of the paragraph's comments. [cursor] is the previous
  /// page's offset, null on the first request.
  final Future<BookCommentPage> Function(
    ParagraphIdeas paragraph,
    String? cursor,
  )
  loadComments;
  final ReaderThemePreset preset;
  final int? initialParaIndex;

  /// Loads a comment's replies on first expand; null disables the affordance.
  ///
  /// Replies are read-only here for the same reason as the detail page: the
  /// backend exposes counts but no reaction writes (issue #95).
  final Future<CommentReplyPage> Function(BookComment comment)? replyLoader;
  final String authorId;
  final Future<String> Function()? loadAuthorId;

  /// The paragraph's own text, quoted under the title.
  ///
  /// The official panel prints `ParagraphComment.para_src_content` — the
  /// upstream sends the paragraph back with every comment so the sheet never
  /// has to re-read the chapter. Here the reader already holds the markup, so
  /// the resolver hands back the block's own text and nothing is duplicated on
  /// the wire. Null hides the block entirely.
  final String? Function(int paraIndex)? quoteOf;

  /// Tap handler for the composer bar pinned under the list, the way
  /// `ParaCommentFakePublishLayout` sits in the official panel: an input-shaped
  /// affordance that opens the real editor. Null hides the bar, which is what
  /// read-only callers and the sheet's own widget tests want.
  final VoidCallback? onCompose;

  const ReaderIdeasSheet({
    super.key,
    required this.ideas,
    required this.loadComments,
    required this.preset,
    this.initialParaIndex,
    this.replyLoader,
    this.authorId = '',
    this.loadAuthorId,
    this.quoteOf,
    this.onCompose,
  });

  @override
  State<ReaderIdeasSheet> createState() => _ReaderIdeasSheetState();
}

class _ReaderIdeasSheetState extends State<ReaderIdeasSheet> {
  ParagraphIdeas? _paragraph;
  BookCommentPage? _page;

  /// Lifecycle of the next page: nothing in flight ([_MoreStatus.idle]), the
  /// request is out ([_MoreStatus.fetching]), the result is waiting for the
  /// fling to end ([_MoreStatus.held]), or the last request failed
  /// ([_MoreStatus.failed]).
  _MoreStatus _moreStatus = _MoreStatus.idle;
  BookCommentPage? _heldPage;

  bool _loading = false;
  bool _failed = false;
  late String _authorId = _accountId(widget.authorId);
  final ScrollController _scroll = ScrollController();

  Color get _textColor =>
      widget.preset.isDark ? widget.preset.textColor : const Color(0xFF111111);

  // 次要文字跟随阅读主题（官方 x4 色表）；写死 #999999 在羊皮纸/护眼绿/
  // 墨水屏上都偏灰，深色下又不够暗。
  Color get _mutedColor => widget.preset.mutedTextColor;

  bool get _nearEnd => _scroll.hasClients && _scroll.position.extentAfter < 400;

  @override
  void initState() {
    super.initState();
    final paragraphs = widget.ideas.withIdeas;
    if (paragraphs.isEmpty) return;
    _paragraph = paragraphs.firstWhere(
      (paragraph) => paragraph.paraIndex == widget.initialParaIndex,
      orElse: () => paragraphs.first,
    );
    unawaited(_load());
    final loader = widget.loadAuthorId;
    if (_authorId.isEmpty && loader != null) unawaited(_loadAuthor(loader));
  }

  // Book details can prefix the author account ID with its novel namespace.
  static String _accountId(String id) =>
      id.startsWith('2_') ? id.substring(2) : id;

  Future<void> _loadAuthor(Future<String> Function() loader) async {
    try {
      final id = _accountId(await loader());
      if (mounted && id.isNotEmpty) setState(() => _authorId = id);
    } catch (_) {
      // Comments can still be read without a verified author badge.
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Pagination runs on scroll notifications only. The request goes out as soon
  /// as the footer comes into view, hiding the network latency under the
  /// ongoing motion; the append itself waits for the motion to stop — laying
  /// out twenty fresh rows mid-fling shows up as a dropped frame (measured
  /// 28-41ms in the frame-cost test).
  bool _onScrollNotification(ScrollNotification notification) {
    if (notification is ScrollEndNotification) {
      unawaited(_settleAfterScroll());
    } else if (_moreStatus == _MoreStatus.idle &&
        _page != null &&
        _page!.hasMore &&
        notification.metrics.extentAfter < 400) {
      unawaited(_fetchNextPage());
    }
    return false;
  }

  /// Runs once the motion has stopped: apply a held page, then keep feeding
  /// pages while the reader stays parked near the end of the list.
  Future<void> _settleAfterScroll() async {
    if (!mounted) return;
    if (_moreStatus == _MoreStatus.held) {
      final held = _heldPage!;
      _heldPage = null;
      setState(() {
        _mergePage(held);
        _moreStatus = _MoreStatus.idle;
      });
    }
    // After the first page the list may not be built yet at this point (the
    // spinner shows instead), so the near-end check waits for the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_moreStatus == _MoreStatus.idle &&
          _page != null &&
          _page!.hasMore &&
          _nearEnd) {
        unawaited(_fetchNextPage());
      }
    });
  }

  Future<void> _load() async {
    final paragraph = _paragraph;
    if (paragraph == null || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await widget.loadComments(paragraph, null);
      if (!mounted) return;
      setState(() {
        _page = page;
        _loading = false;
      });
      unawaited(_settleAfterScroll());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  Future<void> _fetchNextPage() async {
    final paragraph = _paragraph;
    final page = _page;
    if (paragraph == null || page == null || !page.hasMore) return;
    // failed means the retry button asked for this same page again.
    if (_moreStatus == _MoreStatus.fetching ||
        _moreStatus == _MoreStatus.held ||
        _loading) {
      return;
    }
    setState(() => _moreStatus = _MoreStatus.fetching);
    try {
      final next = await widget.loadComments(paragraph, '${page.nextOffset}');
      if (!mounted) return;
      if (Scrollable.recommendDeferredLoadingForContext(context) && _nearEnd) {
        // Still flinging fast: hold the rows so the append lands in an idle
        // frame. The spinner keeps turning as the "more coming" signal.
        setState(() {
          _heldPage = next;
          _moreStatus = _MoreStatus.held;
        });
        return;
      }
      setState(() {
        _mergePage(next);
        _moreStatus = _MoreStatus.idle;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _moreStatus = _MoreStatus.failed);
    }
  }

  /// Upstream pages never overlap, but a defensive merge keeps the list stable
  /// if the backend ever echoes the last item. Called inside setState.
  void _mergePage(BookCommentPage next) {
    final page = _page!;
    final seen = page.comments.map((c) => c.id).toSet();
    _page = BookCommentPage(
      comments: List.unmodifiable([
        ...page.comments,
        ...next.comments.where((c) => !seen.contains(c.id)),
      ]),
      totalCount: next.totalCount,
      hasMore: next.hasMore,
      nextOffset: next.nextOffset,
    );
  }

  @override
  Widget build(BuildContext context) {
    final total = (_page?.totalCount ?? 0) > 0
        ? _page!.totalCount
        : _paragraph?.count ?? 0;
    final quote = _quote;
    return SafeArea(
      top: false,
      child: Column(
        children: [
          SizedBox(
            height: 56,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 56),
                  child: Text(
                    '$total条评论',
                    key: const Key('reader-ideas-title'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: _textColor,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: IconButton(
                      key: const Key('reader-ideas-close'),
                      tooltip: '收起评论',
                      onPressed: () => Navigator.pop(context),
                      color: _textColor,
                      iconSize: 26,
                      icon: const Icon(LucideIcons.chevron_down),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (quote != null && quote.isNotEmpty)
            _ParagraphQuote(
              text: quote,
              preset: widget.preset,
              mutedColor: _mutedColor,
            ),
          Expanded(child: _commentArea()),
          if (widget.onCompose != null)
            _ComposerBar(preset: widget.preset, onTap: widget.onCompose!),
        ],
      ),
    );
  }

  /// Text of the paragraph the sheet is showing, if the caller can resolve it.
  String? get _quote {
    final paraIndex = _paragraph?.paraIndex;
    if (paraIndex == null) return null;
    return widget.quoteOf?.call(paraIndex)?.trim();
  }

  Widget _commentArea() {
    if (_loading) {
      return Center(
        child: SizedBox.square(
          dimension: 20,
          child: CircularProgressIndicator(strokeWidth: 2, color: _mutedColor),
        ),
      );
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('评论加载失败', style: TextStyle(color: _mutedColor, fontSize: 13)),
            TextButton(
              onPressed: _load,
              child: Text('重试', style: TextStyle(color: _textColor)),
            ),
          ],
        ),
      );
    }
    final comments = _page?.comments ?? const <BookComment>[];
    if (comments.isEmpty) {
      return Center(
        child: Text(
          _paragraph == null ? '本章还没有段评' : '暂无评论',
          style: TextStyle(color: _mutedColor, fontSize: 13),
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: ListView.builder(
        key: const Key('reader-ideas-comments'),
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
        // One extra footer slot while more pages exist or the last fetch failed.
        itemCount:
            comments.length +
            ((_page!.hasMore || _moreStatus == _MoreStatus.failed) ? 1 : 0),
        addAutomaticKeepAlives: false,
        itemBuilder: (context, index) {
          if (index >= comments.length) {
            return _moreFooter();
          }
          return _CommentRow(
            key: ValueKey((index, comments[index].id)),
            comment: comments[index],
            byBookAuthor:
                _authorId.isNotEmpty &&
                _authorId != '0' &&
                _accountId(comments[index].userId) == _authorId,
            // 官方发布条配置里的 textColor 与 mentionColor：正文与 @提及随主题走。
            textColor: widget.preset.paraCommentTextColor,
            mutedColor: _mutedColor,
            mentionColor: widget.preset.paraCommentMentionColor,
            replyLoader: widget.replyLoader,
          );
        },
      ),
    );
  }

  /// Bottom slot: a thin spinner while the next page loads, a retry label when
  /// it failed, nothing when the paragraph is exhausted.
  Widget _moreFooter() {
    if (_moreStatus == _MoreStatus.fetching ||
        _moreStatus == _MoreStatus.held) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: SizedBox.square(
            dimension: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: _mutedColor,
            ),
          ),
        ),
      );
    }
    if (_moreStatus == _MoreStatus.failed) {
      return Center(
        child: TextButton(
          onPressed: () => unawaited(_fetchNextPage()),
          child: Text('加载失败，点击重试', style: TextStyle(color: _textColor)),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}

/// Lifecycle of the next page request; see [_onScrollNotification].
enum _MoreStatus { idle, fetching, held, failed }

/// Avatar beside the name and body; date, reply and reactions below the body.
///
/// Tapping the reply counter expands that comment's replies in place. They load
/// on first tap only: a paragraph can carry many comments and most are never
/// expanded (issue #95).
class _CommentRow extends StatefulWidget {
  final BookComment comment;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;
  final Future<CommentReplyPage> Function(BookComment comment)? replyLoader;
  final bool byBookAuthor;

  const _CommentRow({
    super.key,
    required this.comment,
    required this.byBookAuthor,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
    this.replyLoader,
  });

  @override
  State<_CommentRow> createState() => _CommentRowState();
}

class _CommentRowState extends State<_CommentRow> {
  /// 官方 `ParaExpandableText` 的可见行为：长评论先折起，点「展开」看全。
  ///
  /// 服务端没有可用的折叠开关——捕获到的 payload 里 `comment_expand_status`
  /// 一次都没出现——所以按篇幅在客户端折；若服务端真的下发了折叠标记
  /// ([BookComment.collapsedByServer])，以它为准并额外标注一行。
  static const _collapseChars = 160;
  bool _bodyExpanded = false;

  bool get _folded => widget.comment.collapsedByServer;
  bool get _long => widget.comment.text.length > _collapseChars;
  bool get _bodyCollapsed => !_bodyExpanded && (_folded || _long);

  CommentReplyPage? _replies;
  bool _expanded = false;
  bool _loading = false;
  bool _failed = false;

  BookComment get comment => widget.comment;
  Color get textColor => widget.textColor;
  Color get mutedColor => widget.mutedColor;

  /// Zero-reply comments get no collapsible footer (issue #173); the official
  /// list only appends one when replies remain.
  bool get _hasReplies => comment.replyCount > 0;

  Future<void> _toggleReplies() async {
    if (_loading) return;
    // A second tap collapses; the page is kept so reopening is instant.
    if (_replies != null) {
      setState(() => _expanded = !_expanded);
      return;
    }
    final loader = widget.replyLoader;
    if (loader == null || comment.id.isEmpty) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final page = await loader(comment);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = page.isEmpty;
        if (!_failed) {
          _replies = page;
          _expanded = true;
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  /// Reply counter: tap to expand, chevron rotates with the state.
  ///
  /// The three labels follow the official state machine
  /// (`xt1/e0.java` `A2()`, driven by the holder's state):
  ///
  /// | 状态 | 文案 | 箭头 |
  /// | --- | --- | --- |
  /// | 可展开 | `展开%d条回复` (strings `b9g`) | 0° |
  /// | 已展开 | `收起` (strings `b9i`) | 180° |
  /// | 加载中 | `加载中` (strings `b9j`) | — |
  ///
  /// Without a loader it stays a plain count, exactly as before: an offline
  /// caller must not get a control that can only fail.
  Widget _replyCounter(TextStyle metaStyle) {
    final canOpen = widget.replyLoader != null && comment.id.isNotEmpty;
    final open = _expanded;
    final label = comment.replyCount;
    // 不可展开时保留原来的只读计数，不冒充「展开 N 条回复」。
    if (!canOpen) {
      return Text(
        label > 0 ? '回复 ${formatCount(label)}' : '回复',
        style: metaStyle,
      );
    }
    final text = _loading
        ? '加载中'
        : open
        ? '收起'
        : '展开 ${formatCount(label)} 条回复';
    return GestureDetector(
      key: ValueKey('reader_reply_toggle_${comment.id}'),
      behavior: HitTestBehavior.opaque,
      onTap: () => unawaited(_toggleReplies()),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(text, style: metaStyle),
          const SizedBox(width: 2),
          // 官方是把同一个箭头旋转 0°/180°，这里用上下箭头等价表达。
          AnimatedRotation(
            turns: open ? 0.5 : 0,
            duration: const Duration(milliseconds: 160),
            child: Icon(
              LucideIcons.chevron_down,
              size: 13,
              color: mutedColor,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 官方优先用服务端下发的时间文案（`date_suffix_text`），没有才本地算。
    final time = comment.dateSuffixText.isNotEmpty
        ? comment.dateSuffixText
        : comment.paragraphTime();
    final metaStyle = TextStyle(color: mutedColor, fontSize: 12.5, height: 1.3);
    // 官方 `permission_executed_by`：被管理员隐藏的评论只留一行态，不再展示正文。
    // 列表接口不会回「已删除」的评论，所以这里没有对应的已删形态。
    if (comment.hiddenByPermission) {
      return Padding(
        key: ValueKey('reader_ideas_hidden_${comment.id}'),
        padding: const EdgeInsets.only(bottom: 16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _IdeaAvatar(
              url: comment.userAvatar,
              size: 32,
              mutedColor: mutedColor,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    comment.userName.isEmpty ? '读者' : comment.userName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: mutedColor,
                      fontSize: 14,
                      height: 1.3,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '已为你隐藏不可见评论',
                    style: TextStyle(color: mutedColor, fontSize: 14),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _IdeaAvatar(
            url: comment.userAvatar,
            size: 32,
            mutedColor: mutedColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        comment.userName.isEmpty ? '读者' : comment.userName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: mutedColor,
                          fontSize: 14,
                          height: 1.3,
                        ),
                      ),
                    ),
                    if (widget.byBookAuthor) ...[
                      const SizedBox(width: 5),
                      const Text(
                        '作者',
                        style: TextStyle(
                          color: HomePalette.accent,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 6),
                if (_folded)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '已为你折叠该评论',
                      style: TextStyle(color: mutedColor, fontSize: 12.5),
                    ),
                  ),
                if (comment.text.isNotEmpty)
                  CommentEmojiText(
                    key: ValueKey('reader-ideas-body-${comment.id}'),
                    text: comment.text,
                    mentionColor: widget.mentionColor,
                    maxLines: _bodyCollapsed ? 6 : null,
                    overflow: _bodyCollapsed ? TextOverflow.ellipsis : null,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 16,
                      height: 1.5,
                    ),
                  ),
                if (_folded || _long)
                  GestureDetector(
                    key: ValueKey('reader_ideas_expand_${comment.id}'),
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() => _bodyExpanded = !_bodyExpanded),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 3),
                      child: Text(
                        _bodyExpanded ? '收起' : '展开',
                        style: TextStyle(color: mutedColor, fontSize: 12.5),
                      ),
                    ),
                  ),
                if (comment.imageUrls.isNotEmpty) ...[
                  if (comment.text.isNotEmpty) const SizedBox(height: 8),
                  CommentImages(imageUrls: comment.imageUrls),
                ],
                if (_expanded && _replies != null) ...[
                  const SizedBox(height: 8),
                  _ReplyList(
                    page: _replies!,
                    textColor: textColor,
                    mutedColor: mutedColor,
                    mentionColor: widget.mentionColor,
                  ),
                ],
                if (_failed) ...[
                  const SizedBox(height: 6),
                  Text(
                    '回复加载失败，点展开重试',
                    key: ValueKey('reader_reply_error_${comment.id}'),
                    style: TextStyle(color: mutedColor, fontSize: 12.5),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 4,
                        children: [
                          if (time.isNotEmpty) Text(time, style: metaStyle),
                          if (_hasReplies) _replyCounter(metaStyle),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // The backend exposes counts but no reaction writes. Keep
                    // this a read-only indicator, without a fake tap handler.
                    // 不喜欢不做装饰画：「不喜欢」是官方更多菜单里的可执行项
                    // （`IParaCommentExposeDislikeReason`），画在这里只能是个死控件。
                    Semantics(
                      label: '${comment.diggCount}人点赞',
                      excludeSemantics: true,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.heart, size: 20, color: mutedColor),
                          const SizedBox(width: 5),
                          Text(
                            comment.diggCount > 0
                                ? formatCount(comment.diggCount)
                                : '点赞',
                            style: metaStyle,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    // 官方更多菜单里能用的只有「复制」：api_client 只有
                    // list / replies / add / reply / digg，没有举报、屏蔽、
                    // 不喜欢的接口，所以那几项不放——不放点了没反应的入口。
                    IconButton(
                      key: ValueKey('reader_ideas_more_${comment.id}'),
                      onPressed: _openMoreMenu,
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      icon: Icon(
                        LucideIcons.ellipsis,
                        size: 18,
                        color: mutedColor,
                        semanticLabel: '更多',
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
  }

  /// 更多菜单：只有「复制」是真能用的，其余官方项没有接口支撑。
  Future<void> _openMoreMenu() async {
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (sheetContext) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('reader_ideas_more_copy'),
              leading: const Icon(LucideIcons.copy, size: 20),
              title: const Text('复制'),
              onTap: () => Navigator.pop(sheetContext, 'copy'),
            ),
          ],
        ),
      ),
    );
    if (action != 'copy' || !mounted) return;
    await Clipboard.setData(ClipboardData(text: widget.comment.text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已复制'), behavior: SnackBarBehavior.floating),
    );
  }
}

/// Round commenter avatar, shared by the comment row, the hidden-comment
/// placeholder and the scroll rail. Extracted from the row's inline avatar
/// so the three call sites render the same fallback instead of drifting.
class _IdeaAvatar extends StatelessWidget {
  const _IdeaAvatar({
    required this.url,
    required this.size,
    required this.mutedColor,
  });

  final String url;
  final double size;
  final Color mutedColor;

  Widget _fallback() => ColoredBox(
    color: mutedColor.withValues(alpha: 0.12),
    child: Icon(LucideIcons.user, size: 18, color: mutedColor),
  );

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: SizedBox.square(
        dimension: size,
        child: url.isEmpty
            ? _fallback()
            : Image.network(
                url,
                fit: BoxFit.cover,
                // The upstream serves 144px avatars for a 32dp slot;
                // decode once at the display size instead of keeping
                // full-size surfaces alive for every row.
                cacheWidth: (size * MediaQuery.devicePixelRatioOf(context))
                    .round(),
                gaplessPlayback: true,
                filterQuality: FilterQuality.low,
                frameBuilder: (context, child, frame, _) =>
                    frame == null ? _fallback() : child,
                errorBuilder: (context, _, _) => _fallback(),
              ),
      ),
    );
  }
}
/// Read-only reply list under an expanded paragraph comment.
class _ReplyList extends StatelessWidget {
  final CommentReplyPage page;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;

  const _ReplyList({
    required this.page,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
  });

  @override
  Widget build(BuildContext context) {
    if (page.isEmpty) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
      decoration: BoxDecoration(
        color: mutedColor.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final reply in page.replies)
            _ReplyTile(
              reply: reply,
              textColor: textColor,
              mutedColor: mutedColor,
              mentionColor: mentionColor,
            ),
          if (page.hasMore)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '仅显示部分回复',
                style: TextStyle(color: mutedColor, fontSize: 11.5),
              ),
            ),
        ],
      ),
    );
  }
}

class _ReplyTile extends StatelessWidget {
  final CommentReply reply;
  final Color textColor;
  final Color mutedColor;
  final Color mentionColor;

  const _ReplyTile({
    required this.reply,
    required this.textColor,
    required this.mutedColor,
    required this.mentionColor,
  });

  @override
  Widget build(BuildContext context) {
    final time = reply.relativeTime();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: RichText(
        text: TextSpan(
          style: TextStyle(color: textColor, fontSize: 13.5, height: 1.4),
          children: [
            TextSpan(
              text: reply.userName.isEmpty ? '读者' : reply.userName,
              style: TextStyle(color: mutedColor, fontWeight: FontWeight.w600),
            ),
            // 官方 `reply_to_user_info`：楼中楼回答的是谁。
            if (reply.replyToUserName.isNotEmpty)
              TextSpan(
                text: ' 回复 @${reply.replyToUserName}：',
                style: TextStyle(color: mentionColor),
              ),
            if (time.isNotEmpty)
              TextSpan(
                text: '  $time',
                style: TextStyle(color: mutedColor, fontSize: 11.5),
              ),
            ...commentEmojiSpans(
              '\n${reply.text}',
              fontSize: 13.5,
              mentionColor: mentionColor,
            ),
          ],
        ),
      ),
    );
  }
}

/// The tapped paragraph, quoted under the sheet's title.
///
/// Official reference: the panel header prints `ParagraphComment.para_src_content`
/// — the upstream sends the paragraph back with every comment so the sheet never
/// re-reads the chapter. Two lines with an ellipsis: the block exists to say
/// *which* paragraph you are reading, not to reproduce the page.
class _ParagraphQuote extends StatelessWidget {
  const _ParagraphQuote({
    required this.text,
    required this.preset,
    required this.mutedColor,
  });

  final String text;
  final ReaderThemePreset preset;
  final Color mutedColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('reader-ideas-quote'),
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: preset.isDark ? preset.fieldColor : const Color(0xFFF6F6F6),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(height: 1.45, color: mutedColor, fontSize: 12.5),
      ),
    );
  }
}

/// Stand-in for the official `ParaCommentFakePublishLayout`: the input-shaped
/// bar pinned under the list.
///
/// Tapping it opens the real editor. The panel never hosts the editor itself,
/// because the editor owns its own height and has to survive the keyboard.
class _ComposerBar extends StatelessWidget {
  const _ComposerBar({required this.preset, required this.onTap});

  final ReaderThemePreset preset;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('reader-ideas-composer'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        key: const Key('reader-ideas-composer-bar'),
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
        decoration: BoxDecoration(
          // 官方 `backgroundColor` / `dividerLineColor`：整条底色与顶部分隔线。
          color: preset.paraCommentBarColor,
          border: Border(
            top: BorderSide(color: preset.paraCommentDividerColor, width: 0.5),
          ),
        ),
        child: Row(
          children: [
            Expanded(
              child: Container(
                key: const Key('reader-ideas-composer-field'),
                height: 36,
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  // 官方 `editBgColor` / `editHintTextColor` / `iconColor`。
                  color: preset.paraCommentFieldColor,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Text(
                  '写段评…',
                  key: const Key('reader-ideas-composer-hint'),
                  style: TextStyle(
                    color: preset.paraCommentHintColor,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Icon(
              LucideIcons.message_square,
              key: const Key('reader-ideas-composer-icon'),
              size: 20,
              color: preset.paraCommentIconColor,
            ),
          ],
        ),
      ),
    );
  }
}
