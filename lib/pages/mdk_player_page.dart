import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:fvp/fvp.dart' as fvp;
import 'package:video_player/video_player.dart';

import '../models/media_item.dart';
import '../services/api_client.dart';
import '../services/bytevc2_transcode.dart';
import '../services/app_log.dart';
import '../services/drama_download_store.dart';
import '../services/episode_source_cache.dart';
import '../services/library_store.dart';
import '../services/loopback_preheat.dart';
import '../services/mdk_subtitle_overlay.dart';
import '../services/playback_resume.dart';
import '../services/player_history.dart';
import '../services/player_kernel.dart';
import '../services/player_panel_preferences.dart';
import '../services/player_preferences.dart';
import '../services/player_tracks.dart';
import '../services/subtitle_sub_convert.dart';

/// MDK 内核的全屏播放页（第三内核批）：经 [KernelPlayerPage] 在
/// 用户选了 MDK 内核时构建，与 EXO 的 PlayerPage、MPV 的
/// MpvPlayerPage 三页并列。播放面走官方 video_player 接口，原生
/// 实现由 fvp（libmdk）在本页首次打开时 registerWith 接管——与
/// 火蚁 MdkVideoPane 同一条宿主路线；注册只在本页发生，EXO／
/// MPV 两条既有链不经过 video_player、不受影响。
///
/// 与另两页对齐的契约（逐项同口径，不另起一套）：
/// - 取源：同一个 EpisodeSourceCache loader（contentLoader 优先、
///   缺省 ApiClient.content）＋离线下载优先。
/// - 记忆播放：同一个 PlayerHistory 条目形状、同一套
///   PlaybackResume 位置判定；保存时机同为暂停／切集／完播／退出
///   ＋5 秒心跳。
/// - 回环预热：起播前同样过 LoopbackPreheat.ensureForUrl。
/// - 自动连播：完播后按 PlayerPreferences 的自动连播偏好进下一集。
/// - 画面填充：默认完整显示（整幅入框不裁边、留带底色为黑，
///   2026-11-30 18:52 用户更正定版），菜单可切铺满；与另两页
///   共用同一份落盘偏好（PlayerPanelPreferences 的 is_fill_screen，
///   三核同口径、切了记住）。
/// - 切核：失败或用户在内核对话框里改选时，带当前集与位置经
///   回调回门面重建（切 EXO 走 forceExo、切 MPV 走偏好路由）。
///
/// 本页与另两页的能力差（字幕走外挂叠加、无内嵌轨枚举、无画中
/// 画／后台播放等）见本批报告三核能力差表；遇到 MDK 播不了的
/// 内容（加密离线文件、内核注册／初始化失败、开流失败）一律给
/// 中文原因＋「切回 EXO」入口，英文原文只进日志不上屏。
class MdkPlayerPage extends StatefulWidget {
  const MdkPlayerPage({
    super.key,
    required this.bookId,
    this.kind = 'video',
    required this.title,
    this.cover = '',
    required this.eps,
    required this.startIndex,
    this.startPosition,
    this.contentLoader,
    this.historyStore,
    this.store,
    this.sourceScopeId,
    this.shortSeries = false,
    required this.onFallbackToExo,
    required this.onSwitchKernel,
  });

  final String bookId;
  final String kind;
  final String title;
  final String cover;
  final List<Chapter> eps;
  final int startIndex;
  final Duration? startPosition;
  final Future<Map<String, dynamic>> Function(Chapter)? contentLoader;
  final ReaderStore? historyStore;
  final DramaDownloadStore? store;

  /// 引擎站作用域 id（站点 id）：播放失败逐出站点链进程级取址缓存
  /// 时拼键用，与 PlayerPage 同口径（站内入口传、其余不传）。
  final String? sourceScopeId;
  final bool shortSeries;

  /// 切回 EXO：参数为当前集下标与当前播放位置，门面据此以全量
  /// 原始参数＋forceExo 重建 PlayerPage 替换本页。
  final void Function(int episodeIndex, Duration? position) onFallbackToExo;

  /// 改选其它偏好内核（如 MPV）：调用方先把偏好落盘，本回调让
  /// 门面以全量原始参数、不带 forceExo 重建，路由按新偏好走。
  final void Function(int episodeIndex, Duration? position) onSwitchKernel;

  @override
  State<MdkPlayerPage> createState() => _MdkPlayerPageState();
}

class _MdkPlayerPageState extends State<MdkPlayerPage>
    with WidgetsBindingObserver {
  /// fvp 注册全应用只做一次（与火蚁同口径）：注册失败记住结论，
  /// 后续打开 MDK 页直接落中文错误面，不反复试。
  static bool _fvpRegisterAttempted = false;
  static bool _fvpRegisterFailed = false;

  late final EpisodeSourceCache _sources;
  late final PlayerHistory _history;
  DramaDownloadStore get _downloadStore =>
      widget.store ?? HiveDramaDownloadStore.instance;

  VideoPlayerController? _controller;
  Timer? _progressTimer;
  Timer? _hideTimer;

  late int _index;
  bool _loading = true;
  bool _playing = false;
  bool _buffering = true;
  bool _started = false;
  bool _completed = false;
  bool _completedFired = false;
  bool _errorFired = false;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  String? _errorText;
  bool _errorSuggestsExo = false;
  List<ExternalSubtitle> _externalSubs = const [];
  bool _defaultSubApplied = false;
  String _subtitleLabel = '关闭';
  List<SubCue> _overlayCues = const [];
  String _overlayText = '';
  double _rate = 1.0;

  /// 画面填充（2026-11-30 18:52 用户更正定版、三核同口径）：
  /// 默认完整显示（整幅入框、不裁边，留带底色为黑），菜单里可
  /// 切铺满；initState 独立异步读三核共享的 is_fill_screen 落盘
  /// 值（用户此前在任一核切过就按存值，不挡起播链），切换时
  /// 同步落盘。
  bool _fillFrame = false;
  bool _controlsVisible = true;
  Map<String, dynamic>? _saved;
  double _watchedSeconds = 0;
  DateTime? _lastProgressTick;
  int _loadGeneration = 0;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _index = widget.eps.isEmpty
        ? 0
        : widget.startIndex.clamp(0, widget.eps.length - 1);
    _sources = EpisodeSourceCache(
      loader: (episode) async => EpisodeSource.fromResponse(
        await (widget.contentLoader?.call(episode) ??
            ApiClient.instance.content(
              episode.itemId,
              tab: '短剧',
              mode: 'stream',
              // 装了内置转码器就声明自己吃 bytevc2；否则核心维持原拒绝结论。
              transcode: await Bytevc2TranscodeService.instance.available(),
            )),
      ),
    );
    _history = PlayerHistory(widget.historyStore ?? LibraryStore.instance);
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    _progressTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _onProgressTick();
    });
    unawaited(_bootstrap());
    unawaited(_loadFillPreference());
  }

  /// 画面填充读三核共享落盘值：独立异步、落地才应用，不挡
  /// 起播链（_bootstrap）；读不到保持默认完整显示。
  Future<void> _loadFillPreference() async {
    try {
      final fill = await PlayerPanelPreferences.loadFillScreen();
      if (!_disposed && fill != _fillFrame) {
        setState(() => _fillFrame = fill);
      }
    } catch (_) {
      // 偏好读不到：保持默认完整显示。
    }
  }

  Future<void> _bootstrap() async {
    try {
      _saved = await _history.load(widget.bookId);
    } catch (_) {
      // 本机历史读不到不挡起播（与 PlayerPage 同口径）。
      _saved = null;
    }
    if (_disposed) return;
    if (widget.eps.isEmpty) {
      setState(() {
        _loading = false;
        _errorText = '没有可播放的集数';
      });
      return;
    }
    await _loadEpisode(_index);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // MDK 页不做后台播放：切后台即暂停（与 MPV 页同口径）。
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(_controller?.pause());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _loadGeneration++;
    unawaited(_persistProgress());
    _progressTimer?.cancel();
    _hideTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _disposeController();
    super.dispose();
  }

  void _disposeController() {
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      controller.removeListener(_onControllerValue);
      unawaited(controller.dispose());
    }
  }

  // ── 取源与起播 ─────────────────────────────────────────────

  Future<EpisodeSource?> _offlineSource(Chapter episode) async {
    final store = _downloadStore;
    if (!store.isReady) return null;
    try {
      final cached = await store.episode(episode.itemId);
      if (cached == null) return null;
      if (!File(cached.filePath).existsSync()) return null;
      return cached.toSource();
    } catch (_) {
      return null;
    }
  }

  static String? _localFilePath(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.scheme == 'file') {
      try {
        return uri.toFilePath();
      } catch (_) {
        return null;
      }
    }
    if (uri != null && uri.scheme.isEmpty && url.startsWith('/')) return url;
    return null;
  }

  /// fvp 的原生库名（与其内部加载口径一致）：先探库再注册——
  /// registerWith 本身不立刻碰原生库，库缺失时异常是在它内部的
  /// 异步回调里抛的，外层 try 兜不住；探库失败就直接判注册失败，
  /// 不再调 registerWith，免得未捕获异常漏到界面层。
  static bool _fvpLibraryLoadable() {
    final String name;
    if (Platform.isWindows) {
      name = 'fvp.dll';
    } else if (Platform.isIOS || Platform.isMacOS) {
      name = 'fvp.framework/fvp';
    } else {
      name = 'libfvp.so';
    }
    try {
      DynamicLibrary.open(name);
      return true;
    } catch (_) {
      return false;
    }
  }

  /// fvp 注册（懒做、全应用一次）：video_player 的平台实现切到
  /// MDK。失败回 false，调用方落中文错误面。
  bool _ensureFvpRegistered() {
    if (_fvpRegisterAttempted) return !_fvpRegisterFailed;
    _fvpRegisterAttempted = true;
    if (!_fvpLibraryLoadable()) {
      _fvpRegisterFailed = true;
      AppLog.w('mdk', 'MDK 内核注册失败：原生库加载不了');
      return false;
    }
    try {
      fvp.registerWith();
    } catch (error, stack) {
      _fvpRegisterFailed = true;
      AppLog.w('mdk', 'MDK 内核注册失败', error: error, stack: stack);
    }
    return !_fvpRegisterFailed;
  }

  /// 播放失败后逐出两层取址缓存（页内 [_sources] 与站点链进程级
  /// DramaPlaySourceCache）：不逐出，错误面的「重试」只是把同一条
  /// 已证失效的地址原样再播一遍（2026-12-01 播放诊断批）。
  void _evictFailedSource(Chapter episode) {
    _sources.invalidate(episode.itemId);
    final scopeId = widget.sourceScopeId;
    if (scopeId != null && scopeId.isNotEmpty) {
      DramaPlaySourceCache.instance.invalidate(
        siteId: scopeId,
        seriesId: widget.bookId,
        videoId: episode.itemId,
      );
    }
  }

  Future<void> _loadEpisode(int index) async {
    if (index < 0 || index >= widget.eps.length) return;
    final generation = ++_loadGeneration;
    await _persistProgress();
    if (_disposed || generation != _loadGeneration) return;
    _disposeController();
    _completedFired = false;
    _errorFired = false;
    setState(() {
      _index = index;
      _loading = true;
      _buffering = true;
      _started = false;
      _completed = false;
      _errorText = null;
      _errorSuggestsExo = false;
      _position = Duration.zero;
      _duration = Duration.zero;
      _externalSubs = const [];
      _defaultSubApplied = false;
      _subtitleLabel = '关闭';
      _overlayCues = const [];
      _overlayText = '';
    });
    final episode = widget.eps[index];
    try {
      final offline = await _offlineSource(episode);
      final source =
          offline ??
          await Bytevc2TranscodeService.playable(
            episode,
            await _sources.request(episode).future,
          );
      if (_disposed || generation != _loadGeneration) return;
      if (offline != null && source.keyHex.isNotEmpty) {
        // 离线缓存是加密字节，解密在 EXO 宿主里，libmdk 读不了。
        setState(() {
          _loading = false;
          _errorText = '这集是加密保存的离线文件，MDK 内核暂时解不了，请切回 EXO 播放';
          _errorSuggestsExo = true;
        });
        return;
      }
      await LoopbackPreheat.instance.ensureForUrl(source.url);
      final subs = await prepareExternalSubtitles(
        source.subs,
        videoUrl: source.url,
      );
      if (_disposed || generation != _loadGeneration) return;
      if (!_ensureFvpRegistered()) {
        setState(() {
          _loading = false;
          _errorText = 'MDK 内核启动失败，这台设备可能缺少所需组件，请切回 EXO 播放';
          _errorSuggestsExo = true;
        });
        return;
      }
      final localPath = _localFilePath(source.url);
      final controller = localPath != null
          ? VideoPlayerController.file(File(localPath))
          : VideoPlayerController.networkUrl(
              Uri.parse(source.url),
              httpHeaders: source.headers,
            );
      _controller = controller;
      controller.addListener(_onControllerValue);
      try {
        await controller.initialize();
      } catch (error, stack) {
        AppLog.w('mdk', 'MDK 初始化失败', error: error, stack: stack);
        if (_disposed || generation != _loadGeneration) return;
        _evictFailedSource(episode);
        setState(() {
          _loading = false;
          _errorText = '视频加载失败，可能是网络不稳定或这条线路暂时不可用，可以重试或切回 EXO 播放';
          _errorSuggestsExo = true;
        });
        return;
      }
      if (_disposed || generation != _loadGeneration) return;
      final start = _resumeStartFor(index);
      if (start != null && start > Duration.zero) {
        await controller.seekTo(start);
      }
      try {
        _rate = await PlayerPreferences.loadPlaybackRate();
        await controller.setPlaybackSpeed(_rate);
      } catch (_) {
        // 倍速套不上不挡播放。
      }
      setState(() {
        _externalSubs = subs;
        _loading = false;
      });
      await controller.play();
      _applyDefaultSubtitleOnce();
      _pokeControls();
    } catch (error, stack) {
      AppLog.w('mdk', 'MDK 起播失败', error: error, stack: stack);
      if (_disposed || generation != _loadGeneration) return;
      _evictFailedSource(episode);
      setState(() {
        _loading = false;
        _errorText = '视频加载失败，可能是网络不稳定或这条线路暂时不可用，可以重试或切回 EXO 播放';
        _errorSuggestsExo = true;
      });
    }
  }

  /// 续播起点：显式入口位置只对入页那一集生效；其余按统一判定
  /// （集对上才套位置、看完不续）读本机历史——与另两页同一套
  /// PlaybackResume.resumePositionForEpisode。
  Duration? _resumeStartFor(int index) {
    if (index == widget.startIndex && widget.startPosition != null) {
      return widget.startPosition;
    }
    return PlaybackResume.resumePositionForEpisode(
      saved: _saved,
      episodes: widget.eps,
      episodeIndex: index,
    );
  }

  void _onControllerValue() {
    final controller = _controller;
    if (controller == null || _disposed) return;
    final value = controller.value;
    if (value.hasError && !_errorFired) {
      _errorFired = true;
      AppLog.w('mdk', 'MDK 播放错误：${value.errorDescription ?? ''}');
      if (_index >= 0 && _index < widget.eps.length) {
        _evictFailedSource(widget.eps[_index]);
      }
      if (_errorText == null) {
        setState(() {
          _errorText = '播放中断了，可能是网络不稳定或这条线路暂时不可用，可以重试或切回 EXO 播放';
          _errorSuggestsExo = true;
        });
      }
      return;
    }
    final overlay = _overlayCues.isEmpty
        ? ''
        : (subtitleCueAt(_overlayCues, value.position)?.text ?? '');
    final completedNow = value.isInitialized &&
        value.duration > Duration.zero &&
        value.position >= value.duration &&
        !value.isPlaying;
    final changed = value.isPlaying != _playing ||
        value.isBuffering != _buffering ||
        value.duration != _duration ||
        value.position.inSeconds != _position.inSeconds ||
        overlay != _overlayText;
    _playing = value.isPlaying;
    _buffering = value.isBuffering;
    _duration = value.duration;
    _position = value.position;
    if (!_started &&
        (value.position > Duration.zero || value.duration > Duration.zero)) {
      _started = true;
    }
    if (overlay != _overlayText) _overlayText = overlay;
    if (changed && !_disposed) setState(() {});
    if (completedNow && !_completedFired) {
      _completedFired = true;
      unawaited(_onCompleted());
    }
  }

  void _applyDefaultSubtitleOnce() {
    if (_defaultSubApplied || _externalSubs.isEmpty) return;
    _defaultSubApplied = true;
    final picked = pickDefaultExternalSubtitle(_externalSubs);
    if (picked != null && mdkOverlaySubtitleSupported(picked)) {
      unawaited(_selectOverlaySubtitle(picked, silent: true));
    }
  }

  Future<void> _selectOverlaySubtitle(
    ExternalSubtitle sub, {
    bool silent = false,
  }) async {
    final cues = await loadMdkOverlayCues(sub);
    if (_disposed) return;
    if (cues == null) {
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('这条字幕没有取到，可以切到 EXO 或 MPV 看字幕')),
        );
      }
      return;
    }
    setState(() {
      _overlayCues = cues;
      _subtitleLabel = sub.label;
      _overlayText =
          subtitleCueAt(cues, _position)?.text ?? '';
    });
  }

  // ── 进度落盘（与 PlayerPage 同条目形状） ──────────────────

  void _onProgressTick() {
    final now = DateTime.now();
    final last = _lastProgressTick;
    _lastProgressTick = now;
    if (last != null && _playing && !_buffering && _started) {
      final elapsed = now.difference(last).inMilliseconds / 1000.0;
      if (elapsed > 0 && elapsed <= 6) _watchedSeconds += elapsed;
    }
    unawaited(_persistProgress());
  }

  Future<void> _persistProgress() async {
    if (!_started || _index < 0 || _index >= widget.eps.length) return;
    final durationMs = _duration > Duration.zero
        ? _duration.inMilliseconds
        : 0;
    final rawPositionMs = _position.inMilliseconds;
    final positionMs = durationMs > 0
        ? rawPositionMs.clamp(0, durationMs)
        : (rawPositionMs < 0 ? 0 : rawPositionMs);
    final entry = <String, dynamic>{
      'id': widget.bookId,
      'kind': widget.kind,
      'title': widget.title,
      'bookId': widget.bookId,
      'seriesId': widget.bookId,
      'episodeId': widget.eps[_index].itemId,
      'chapterId': widget.eps[_index].itemId,
      'episode': _index,
      'progress': durationMs > 0 ? positionMs / durationMs : 0.0,
      'position': positionMs / 1000,
      'duration': durationMs / 1000,
      'maxScroll': durationMs / 1000,
      'cover': widget.cover,
      'time': DateTime.now().millisecondsSinceEpoch,
    };
    _saved = entry;
    final seconds = _watchedSeconds;
    _watchedSeconds = 0;
    try {
      await _history.save(entry, watchedSeconds: seconds);
    } catch (_) {
      // 落盘失败不挡播放（与 PlayerHistory 调用方同口径）。
    }
  }

  Future<void> _onCompleted() async {
    // 先按完播落盘：位置＝时长，统一判定下次打开从头播。
    _position = _duration;
    await _persistProgress();
    if (_disposed) return;
    var autoAdvance = false;
    try {
      autoAdvance = await PlayerPreferences.loadAutoAdvance();
    } catch (_) {}
    if (_disposed) return;
    if (autoAdvance && _index + 1 < widget.eps.length) {
      await _loadEpisode(_index + 1);
    } else {
      setState(() => _completed = true);
    }
  }

  // ── 交互与界面 ─────────────────────────────────────────────

  void _pokeControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (!_disposed && _playing && _errorText == null) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _pokeControls();
  }

  Future<void> _togglePlay() async {
    final controller = _controller;
    if (controller == null) return;
    if (_completed) {
      _completedFired = false;
      await controller.seekTo(Duration.zero);
      setState(() => _completed = false);
      await controller.play();
      return;
    }
    if (_playing) {
      await controller.pause();
      unawaited(_persistProgress());
    } else {
      await controller.play();
    }
    _pokeControls();
  }

  void _switchToExo() {
    unawaited(_persistProgress());
    widget.onFallbackToExo(_index, _started ? _position : null);
  }

  void _switchToKernel() {
    unawaited(_persistProgress());
    widget.onSwitchKernel(_index, _started ? _position : null);
  }

  Future<void> _showKernelDialog() async {
    final selected = await showDialog<PlaybackKernel>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('播放器内核'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final kernel in PlaybackKernel.values)
              RadioListTile<PlaybackKernel>(
                value: kernel,
                groupValue: PlaybackKernel.mdk,
                title: Text(kernel.label),
                subtitle: Text(kernel.description),
                onChanged: (value) => Navigator.of(context).pop(value),
              ),
          ],
        ),
      ),
    );
    if (selected == null || selected == PlaybackKernel.mdk) return;
    await PlayerPreferences.setKernel(selected);
    if (!mounted) return;
    if (selected == PlaybackKernel.exo) {
      _switchToExo();
    } else {
      _switchToKernel();
    }
  }

  Future<void> _showSubtitleSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const ListTile(
              title: Text('字幕'),
              subtitle: Text('MDK 页字幕是外挂字幕叠加显示，暂不支持内嵌字幕轨'),
            ),
            ListTile(
              leading: Icon(
                _subtitleLabel == '关闭'
                    ? Icons.check
                    : Icons.subtitles_off_outlined,
              ),
              title: const Text('关闭字幕'),
              onTap: () {
                Navigator.of(context).pop();
                setState(() {
                  _overlayCues = const [];
                  _overlayText = '';
                  _subtitleLabel = '关闭';
                });
              },
            ),
            for (final sub in _externalSubs)
              ListTile(
                leading: Icon(
                  _subtitleLabel == sub.label
                      ? Icons.check
                      : Icons.subtitles_outlined,
                ),
                title: Text('外挂字幕 · ${sub.label}'),
                onTap: () async {
                  Navigator.of(context).pop();
                  if (!mdkOverlaySubtitleSupported(sub)) {
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('这种字幕格式 MDK 页暂时显示不了，可以切到 EXO 或 MPV 看'),
                      ),
                    );
                    return;
                  }
                  await _selectOverlaySubtitle(sub);
                },
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _showEpisodeSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (context) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: widget.eps.length,
          itemBuilder: (context, i) {
            final ep = widget.eps[i];
            return ListTile(
              leading: Icon(
                i == _index ? Icons.play_circle_fill : Icons.play_circle_outline,
              ),
              title: Text(
                ep.title.isNotEmpty ? ep.title : '第 ${i + 1} 集',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () {
                Navigator.of(context).pop();
                if (i != _index) unawaited(_loadEpisode(i));
              },
            );
          },
        ),
      ),
    );
  }

  void _cycleRate() {
    final rates = PlayerPreferences.playbackRates;
    final current = rates.indexOf(_rate);
    final next = rates[(current + 1) % rates.length];
    setState(() => _rate = next);
    unawaited(() async {
      await _controller?.setPlaybackSpeed(next);
      await PlayerPreferences.savePlaybackRate(next);
    }());
    _pokeControls();
  }

  String _fmt(Duration d) {
    final total = d.inSeconds < 0 ? 0 : d.inSeconds;
    final h = total ~/ 3600;
    final m = (total % 3600) ~/ 60;
    final s = total % 60;
    final mm = m.toString().padLeft(2, '0');
    final ss = s.toString().padLeft(2, '0');
    return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final episodeLabel = widget.eps.length > 1 ? '第 ${_index + 1} 集' : '';
    final controller = _controller;
    final initialized =
        controller != null && controller.value.isInitialized;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: _toggleControls,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (initialized)
              Positioned.fill(
                child: FittedBox(
                  fit: _fillFrame ? BoxFit.cover : BoxFit.contain,
                  clipBehavior: Clip.hardEdge,
                  child: SizedBox(
                    width: controller.value.size.width,
                    height: controller.value.size.height,
                    child: VideoPlayer(controller),
                  ),
                ),
              )
            else
              const ColoredBox(color: Colors.black),
            if (_overlayText.isNotEmpty && _errorText == null)
              Positioned(
                left: 24,
                right: 24,
                bottom: _controlsVisible ? 110 : 30,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black54,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      _overlayText,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        height: 1.35,
                      ),
                    ),
                  ),
                ),
              ),
            if ((_loading || _buffering) && _errorText == null)
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            if (_errorText != null) _buildErrorSurface(),
            if (_errorText == null && _completed)
              Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '已播完',
                      style: TextStyle(color: Colors.white, fontSize: 16),
                    ),
                    const SizedBox(height: 12),
                    FilledButton.icon(
                      onPressed: () => unawaited(_togglePlay()),
                      icon: const Icon(Icons.replay),
                      label: const Text('重新播放'),
                    ),
                  ],
                ),
              ),
            if (_controlsVisible && _errorText == null) ...[
              _buildTopBar(episodeLabel),
              _buildBottomBar(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorSurface() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline,
              color: Colors.white70,
              size: 44,
            ),
            const SizedBox(height: 14),
            Text(
              _errorText!,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.of(context).maybePop(),
                  child: const Text('返回'),
                ),
                OutlinedButton(
                  onPressed: () => unawaited(_loadEpisode(_index)),
                  child: const Text('重试'),
                ),
                if (_errorSuggestsExo)
                  FilledButton(
                    onPressed: _switchToExo,
                    child: const Text('切回 EXO 播放'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(String episodeLabel) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.black87, Colors.transparent],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Row(
            children: [
              IconButton(
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (episodeLabel.isNotEmpty)
                      Text(
                        episodeLabel,
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text(
                  'MDK',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomBar() {
    final maxMs = _duration.inMilliseconds > 0
        ? _duration.inMilliseconds.toDouble()
        : 1.0;
    final valueMs = _position.inMilliseconds
        .clamp(0, _duration.inMilliseconds)
        .toDouble();
    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Colors.black87, Colors.transparent],
          ),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  const SizedBox(width: 12),
                  Text(
                    _fmt(_position),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  Expanded(
                    child: Slider(
                      value: valueMs,
                      max: maxMs,
                      onChanged: _duration > Duration.zero
                          ? (value) {
                              setState(
                                () => _position = Duration(
                                  milliseconds: value.round(),
                                ),
                              );
                            }
                          : null,
                      onChangeEnd: _duration > Duration.zero
                          ? (value) {
                              unawaited(
                                _controller?.seekTo(
                                  Duration(milliseconds: value.round()),
                                ),
                              );
                              _pokeControls();
                            }
                          : null,
                    ),
                  ),
                  Text(
                    _fmt(_duration),
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                  const SizedBox(width: 12),
                ],
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  IconButton(
                    icon: const Icon(Icons.skip_previous, color: Colors.white),
                    onPressed: _index > 0
                        ? () => unawaited(_loadEpisode(_index - 1))
                        : null,
                  ),
                  IconButton(
                    iconSize: 38,
                    icon: Icon(
                      _playing ? Icons.pause_circle : Icons.play_circle,
                      color: Colors.white,
                    ),
                    onPressed: () => unawaited(_togglePlay()),
                  ),
                  IconButton(
                    icon: const Icon(Icons.skip_next, color: Colors.white),
                    onPressed: _index + 1 < widget.eps.length
                        ? () => unawaited(_loadEpisode(_index + 1))
                        : null,
                  ),
                  IconButton(
                    icon: const Icon(Icons.subtitles, color: Colors.white),
                    onPressed: () => unawaited(_showSubtitleSheet()),
                  ),
                  TextButton(
                    onPressed: _cycleRate,
                    child: Text(
                      '${_rate}x',
                      style: const TextStyle(color: Colors.white),
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert, color: Colors.white),
                    onSelected: (value) {
                      if (value == 'kernel') {
                        unawaited(_showKernelDialog());
                      } else if (value == 'episodes') {
                        unawaited(_showEpisodeSheet());
                      } else if (value == 'fit') {
                        setState(() => _fillFrame = !_fillFrame);
                        // 与另两页同口径落盘：切了记住，换核再进
                        // 仍按这次选择（三核共享 is_fill_screen）。
                        unawaited(
                          PlayerPanelPreferences.saveFillScreen(_fillFrame),
                        );
                        _pokeControls();
                      }
                    },
                    itemBuilder: (context) => [
                      const PopupMenuItem(value: 'episodes', child: Text('选集')),
                      PopupMenuItem(
                        value: 'fit',
                        child: Text(_fillFrame ? '画面完整显示' : '画面铺满'),
                      ),
                      const PopupMenuItem(
                        value: 'kernel',
                        child: Text('播放器内核'),
                      ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
