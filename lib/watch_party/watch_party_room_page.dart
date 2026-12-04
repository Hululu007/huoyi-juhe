import 'dart:async';

import 'package:flutter/material.dart';

import '../services/episode_source_cache.dart';
import '../services/local_media_proxy.dart';
import '../services/native_player.dart';
import 'watch_party_protocol.dart';
import 'watch_party_session.dart';

const Color _wpBg = Color(0xFF0D0918);
const Color _wpSurface = Color(0xFF1A1230);
const Color _wpSurfaceSoft = Color(0xFF231842);
const Color _wpAccent = Color(0xFF9B7BFF);
const Color _wpAccentWarm = Color(0xFFFF7BA8);
const Color _wpText = Color(0xFFF2EEFF);
const Color _wpMuted = Color(0xFF9A8FBB);

/// 一起看房间。
///
/// 房主那边负责取流和一切播放控制，客人只跟着房主的指令走：房主每 3 秒
/// 发一次 `sync`（地址 + 进度 + 播放状态），客人进度偏了 1.5 秒就 seek，
/// 换了地址就整集重起。这套"房主广播、客人跟随"的模型比双向状态协商
/// 简单得多，也不会出现两边互相拽进度条的打架。
class WatchPartyRoomPage extends StatefulWidget {
  const WatchPartyRoomPage({
    super.key,
    required this.roomId,
    required this.nickname,
    required this.isHost,
    this.password = '',
    this.tracks = const <WatchPartyTrack>[],
    this.startIndex = 0,
    this.seriesTitle = '',
    this.tab = '',
    this.contentLoader,
  });

  final String roomId;
  final String nickname;
  final bool isHost;
  final String password;
  final List<WatchPartyTrack> tracks;
  final int startIndex;
  final String seriesTitle;
  final String tab;

  /// 房主取流用的接口：`(剧集 id, tab) -> 取流回包`。为空时只能粘贴直链。
  final Future<Map<String, dynamic>> Function(String itemId, String tab)?
  contentLoader;

  @override
  State<WatchPartyRoomPage> createState() => _WatchPartyRoomPageState();
}

class _ChatEntry {
  _ChatEntry({
    required this.name,
    required this.text,
    required this.mine,
    this.system = false,
  });

  final String name;
  final String text;
  final bool mine;
  final bool system;
}

class _WatchPartyRoomPageState extends State<WatchPartyRoomPage> {
  late final WatchPartySession _session = WatchPartySession(
    roomId: widget.roomId,
    nickname: widget.nickname,
    isHost: widget.isHost,
    password: widget.password,
  );

  late String _nickname = widget.nickname;
  late final List<WatchPartyTrack> _tracks = <WatchPartyTrack>[
    ...widget.tracks,
  ];
  late int _index = _clampIndex(widget.startIndex);

  final List<_ChatEntry> _chats = <_ChatEntry>[];
  final TextEditingController _chatController = TextEditingController();
  final TextEditingController _linkController = TextEditingController();
  final ScrollController _chatScroll = ScrollController();
  final FocusNode _chatFocus = FocusNode();

  StreamSubscription<Map<String, dynamic>>? _events;

  NativePlayer? _player;
  final List<StreamSubscription<Object?>> _playerSubs =
      <StreamSubscription<Object?>>[];

  int? _textureId;
  Size? _videoSize;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _playing = false;
  bool _buffering = false;
  bool _firstFrame = false;
  String? _playbackError;

  String _currentUrl = '';
  String _currentKey = '';
  Map<String, String> _currentHeaders = const <String, String>{};
  String _currentTitle = '';

  Timer? _syncTimer;
  bool _hostStarted = false;
  bool _stateAccepted = false;
  bool _leaving = false;

  /// 房主已经离开房间（退出、掉线、发了带 host 的 bye）。客人这边手上
  /// 这一集继续播到底，只是不再跟随任何远端指令；播完也不自动接下一集，
  /// 因为切集要房主那边取流。
  bool _hostGone = false;
  bool _hostSeen = false;
  bool _finished = false;
  int _tabIndex = 1; // 0 = 剧集，1 = 聊天
  bool _dragging = false;
  double _dragValue = 0;

  bool get _isHost => widget.isHost;

  @override
  void initState() {
    super.initState();
    _currentTitle = widget.seriesTitle;
    _events = _session.events.listen(_onEvent);
    _session.phase.addListener(_onPhase);
    _session.members.addListener(_onMembers);
    // connect() 会同步把状态改成 connecting 并回调 _onPhase，放到帧后再起，
    // 免得在 initState 栈里 setState。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_session.connect());
    });
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _session.phase.removeListener(_onPhase);
    _session.members.removeListener(_onMembers);
    unawaited(_events?.cancel());
    unawaited(_releasePlayer(notify: false));
    // 走 leave 而不是直接 dispose：房主退房要发一条 bye 出去，客人那边
    // 才知道房主走了（正常情况下这一集照样播完）。
    unawaited(_session.leave());
    _chatController.dispose();
    _linkController.dispose();
    _chatScroll.dispose();
    _chatFocus.dispose();
    super.dispose();
  }

  int _clampIndex(int value) {
    if (_tracks.isEmpty) return 0;
    return value.clamp(0, _tracks.length - 1);
  }

  // ---------------------------------------------------------------- 连接

  void _onPhase() {
    if (!mounted) return;
    final WatchPartyPhase phase = _session.phase.value;
    if (phase == WatchPartyPhase.connected) {
      if (_isHost) {
        if (!_hostStarted) {
          _hostStarted = true;
          unawaited(_startHosting());
        }
      } else {
        _session.send(<String, dynamic>{'t': WatchPartyProtocol.typeNeedState});
        // retain 状态偶尔会晚到，兜一次。
        Timer(const Duration(seconds: 2), () {
          if (!mounted || _stateAccepted) return;
          _session.send(<String, dynamic>{
            't': WatchPartyProtocol.typeNeedState,
          });
        });
      }
    }
    setState(() {});
  }

  /// 房主在名单里从在线变离线（或直接发了 bye）：客人这边不打断播放，
  /// 只把「跟随」关掉。只是网络抖一下的话，房主 presence 回来就恢复跟随。
  void _onMembers() {
    if (!mounted || _isHost) return;
    final List<WatchPartyMember> members = _session.members.value;
    if (WatchPartyMember.hostOnline(members)) {
      _hostSeen = true;
      if (_hostGone) {
        _hostGone = false;
        _addChat(
          _ChatEntry(
            name: '系统',
            text: '房主回来了，继续跟随',
            mine: false,
            system: true,
          ),
        );
        setState(() {});
      }
      return;
    }
    if (_hostSeen) _markHostGone();
  }

  void _markHostGone() {
    if (_isHost || _hostGone) return;
    _hostGone = true;
    _addChat(
      _ChatEntry(
        name: '系统',
        text: '房主离开房间了，这集继续播完为止',
        mine: false,
        system: true,
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _startHosting() async {
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typeList,
      'items': <Map<String, dynamic>>[
        for (final WatchPartyTrack track in _tracks)
          <String, dynamic>{'n': track.title},
      ],
      'index': _index,
    });
    _publishState();
    await _hostPlay(_index, announce: true);
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(
      const Duration(seconds: 3),
      (_) => _publishSync(),
    );
  }

  void _publishState() {
    if (!_isHost) return;
    _session.publishState(<String, dynamic>{
      'url': _currentUrl,
      'key': _currentKey,
      'headers': _currentHeaders,
      'title': _currentTitle,
      'index': _index,
      'pos': _position.inMilliseconds,
      'playing': _playing,
    });
  }

  void _publishSync() {
    if (!_isHost || _currentUrl.isEmpty) return;
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typeSync,
      'url': _currentUrl,
      'index': _index,
      'title': _currentTitle,
      'pos': _position.inMilliseconds,
      'playing': _playing,
    });
    _publishState();
  }

  // ---------------------------------------------------------------- 消息

  void _onEvent(Map<String, dynamic> message) {
    if (!mounted) return;
    final String type = '${message['t'] ?? ''}';
    // 房主走了就不跟任何播放指令了：客人手上这一集自己播完为止，中途
    // 不被暂停、不被拉回某个进度。
    final bool follow = WatchPartyMember.shouldFollowRemote(
      isHost: _isHost,
      hostGone: _hostGone,
      type: type,
    );
    switch (type) {
      case WatchPartyProtocol.typeSync:
        if (!follow) return;
        unawaited(_applyRemoteState(message));
      case WatchPartyProtocol.typePlay:
        if (!follow) return;
        unawaited(_applyRemoteState(message, restart: true));
      case WatchPartyProtocol.typeSeek:
        if (!follow) return;
        final int pos = WatchPartyProtocol.readInt(message['pos']);
        unawaited(
          _player?.seek(Duration(milliseconds: pos)) ?? Future<void>.value(),
        );
      case WatchPartyProtocol.typePause:
        if (!follow) return;
        unawaited(_player?.pause() ?? Future<void>.value());
        setState(() => _playing = false);
      case WatchPartyProtocol.typeResume:
        if (!follow) return;
        unawaited(_player?.play() ?? Future<void>.value());
        setState(() => _playing = true);
      case WatchPartyProtocol.typeChat:
        final String text = '${message['text'] ?? ''}'.trim();
        if (text.isEmpty) return;
        _addChat(
          _ChatEntry(
            name: '${message['name'] ?? '观众'}',
            text: text,
            mine: false,
          ),
        );
      case WatchPartyProtocol.typeJoin:
        _addChat(
          _ChatEntry(
            name: '${message['name'] ?? '观众'}',
            text: '进入了房间',
            mine: false,
            system: true,
          ),
        );
      case WatchPartyProtocol.typeBye:
        final String who = '${message['from'] ?? ''}';
        // 老版本发的 bye 不带 host 字段，就回成员表里查这个人是不是房主。
        final bool byHost =
            WatchPartyProtocol.readBool(message['host']) ||
            _session.members.value.any(
              (WatchPartyMember member) =>
                  member.clientId == who && member.isHost,
            );
        _removeMember(who);
        if (byHost) _markHostGone();
      case WatchPartyProtocol.typeNick:
        _addChat(
          _ChatEntry(
            name: '${message['name'] ?? '观众'}',
            text: '改了昵称',
            mine: false,
            system: true,
          ),
        );
      case WatchPartyProtocol.typeList:
        _adoptTrackList(message);
      case WatchPartyProtocol.typePick:
        if (_isHost) {
          final int index = WatchPartyProtocol.readInt(message['index'], -1);
          if (index >= 0) unawaited(_hostPlay(index, announce: true));
        }
      case WatchPartyProtocol.typeNeedState:
        if (_isHost) _publishSync();
    }
  }

  void _removeMember(String clientId) {
    final List<WatchPartyMember> next = _session.members.value
        .where((WatchPartyMember member) => member.clientId != clientId)
        .toList(growable: false);
    _session.members.value = next;
  }

  void _adoptTrackList(Map<String, dynamic> message) {
    if (_isHost) return;
    final Object? raw = message['items'];
    if (raw is! List) return;
    final List<WatchPartyTrack> next = <WatchPartyTrack>[
      for (final Object? item in raw)
        if (item is Map)
          WatchPartyTrack(title: '${item['n'] ?? item['title'] ?? '剧集'}'),
    ];
    if (next.isEmpty) return;
    setState(() {
      _tracks
        ..clear()
        ..addAll(next);
      _index = _clampIndex(_index);
    });
  }

  /// 把房主发来的状态落到本地：地址变了就整集重起，否则只对齐进度与
  /// 播放状态。客人这边任何"自己动手"都会被下一次 sync 拽回来，所以干
  /// 脆全按房主说的做。
  Future<void> _applyRemoteState(
    Map<String, dynamic> message, {
    bool restart = false,
  }) async {
    if (_isHost) return;
    final String url = '${message['url'] ?? ''}'.trim();
    if (url.isEmpty) return;
    if (!_stateAccepted) {
      final String pwd = '${message['pwd'] ?? ''}';
      if (pwd.isNotEmpty && pwd != widget.password) {
        _stateAccepted = true;
        _addChat(
          _ChatEntry(
            name: '系统',
            text: '房间密码不对，请重新输入',
            mine: false,
            system: true,
          ),
        );
        setState(() => _playbackError = '房间密码不对，退出去重新输入房间号再进');
        return;
      }
      _stateAccepted = true;
    }
    final int index = WatchPartyProtocol.readInt(message['index'], _index);
    final int pos = WatchPartyProtocol.readInt(message['pos']);
    final bool playing = WatchPartyProtocol.readBool(message['playing'], true);
    final String key = '${message['key'] ?? message['keyHex'] ?? ''}';
    final Map<String, String> headers = WatchPartyProtocol.readHeaders(
      message['headers'],
    );
    final bool needRestart =
        (restart && (url != _currentUrl || _textureId == null)) ||
        url != _currentUrl ||
        _textureId == null;
    if (needRestart) {
      setState(() => _index = _clampIndex(index));
      await _startPlayback(
        url: url,
        keyHex: key,
        headers: headers.isEmpty ? _currentHeaders : headers,
        startAt: Duration(milliseconds: pos),
        title: '${message['title'] ?? _currentTitle}',
      );
    } else {
      final int delta = _position.inMilliseconds - pos;
      if (delta.abs() > 1500) {
        await _player?.seek(Duration(milliseconds: pos));
      }
    }
    if (playing) {
      await _player?.play();
    } else {
      await _player?.pause();
    }
    if (mounted) setState(() => _playing = playing);
  }

  // ---------------------------------------------------------------- 播放

  Future<void> _releasePlayer({bool notify = true}) async {
    for (final StreamSubscription<Object?> sub in _playerSubs) {
      await sub.cancel();
    }
    _playerSubs.clear();
    final NativePlayer? player = _player;
    _player = null;
    if (mounted && notify) {
      setState(() {
        _textureId = null;
        _firstFrame = false;
        _videoSize = null;
      });
    }
    await player?.dispose();
  }

  Future<void> _startPlayback({
    required String url,
    required String keyHex,
    required Map<String, String> headers,
    required Duration startAt,
    required String title,
  }) async {
    await _releasePlayer();
    if (!mounted) return;
    _currentUrl = url;
    _currentKey = keyHex;
    _currentHeaders = headers;
    _currentTitle = title;
    setState(() {
      _playbackError = null;
      _buffering = true;
      _position = startAt;
    });
    final String playUrl = headers.isEmpty
        ? url
        : await LocalMediaProxy.instance.register(
            targetUrl: url,
            headers: headers,
          );
    if (!mounted) return;
    final NativePlayer player = NativePlayer();
    _player = player;
    _bindPlayer(player);
    try {
      final int textureId = await player.create(
        playUrl,
        keyHex,
        startMs: startAt.inMilliseconds,
      );
      if (!mounted || _player != player) {
        await player.dispose();
        return;
      }
      setState(() => _textureId = textureId);
      await player.play();
    } on Object {
      if (!mounted || _player != player) return;
      setState(() => _playbackError = '这一集没能起播，换一集试试');
    }
  }

  void _bindPlayer(NativePlayer player) {
    _finished = false;
    _playerSubs.addAll(<StreamSubscription<Object?>>[
      player.positionStream.listen((Duration value) {
        if (!mounted || _player != player) return;
        if (_dragging) return;
        // 播到片尾就记一笔：房主已经走了的话，这一集从头放到尾，不重来、
        // 也不自动接下一集。
        final bool done =
            _duration > Duration.zero &&
            value >= _duration - const Duration(milliseconds: 800);
        final bool replay =
            _duration > Duration.zero && value < const Duration(seconds: 1);
        setState(() {
          _position = value;
          if (done) {
            _finished = true;
          } else if (replay) {
            _finished = false;
          }
        });
      }),
      player.durationStream.listen((Duration value) {
        if (!mounted || _player != player) return;
        setState(() => _duration = value);
      }),
      player.playingStream.listen((bool value) {
        if (!mounted || _player != player) return;
        setState(() => _playing = value);
      }),
      player.bufferingStream.listen((bool value) {
        if (!mounted || _player != player) return;
        setState(() => _buffering = value);
      }),
      player.firstFrameStream.listen((bool value) {
        if (!mounted || _player != player) return;
        setState(() => _firstFrame = value);
      }),
      player.videoSizeStream.listen((Size value) {
        if (!mounted || _player != player) return;
        setState(() => _videoSize = value);
      }),
      player.textureIdStream.listen((int value) {
        if (!mounted || _player != player) return;
        setState(() => _textureId = value);
      }),
      player.errorStream.listen((Object value) {
        if (!mounted || _player != player) return;
        setState(() => _playbackError = '这一集没能起播，换一集试试');
      }),
    ]);
  }

  /// 房主切集：先取流（详情页带来的剧集要靠站点接口），拿到地址后本地
  /// 起播，再把地址广播出去让客人跟着切。
  Future<void> _hostPlay(int index, {bool announce = false}) async {
    if (_tracks.isEmpty) return;
    final int target = index.clamp(0, _tracks.length - 1);
    final WatchPartyTrack track = _tracks[target];
    setState(() => _index = target);

    String url = track.url;
    String keyHex = track.keyHex;
    Map<String, String> headers = track.headers;
    if (url.isEmpty) {
      final Future<Map<String, dynamic>> Function(String, String)? loader =
          widget.contentLoader;
      if (loader == null || track.itemId.isEmpty) {
        _addChat(
          _ChatEntry(
            name: '系统',
            text: '这一集取不到播放地址，粘贴直链换片试试',
            mine: false,
            system: true,
          ),
        );
        return;
      }
      try {
        final Map<String, dynamic> response = await loader(
          track.itemId,
          widget.tab,
        );
        final EpisodeSource source = EpisodeSource.fromResponse(response);
        url = source.url;
        keyHex = source.keyHex;
        headers = source.headers;
      } on Object {
        if (!mounted) return;
        _addChat(
          _ChatEntry(
            name: '系统',
            text: '这一集取流失败，换一集试试',
            mine: false,
            system: true,
          ),
        );
        return;
      }
      if (!mounted) return;
      _tracks[target] = track.copyWith(
        url: url,
        keyHex: keyHex,
        headers: headers,
      );
    }
    if (url.isEmpty) return;
    await _startPlayback(
      url: url,
      keyHex: keyHex,
      headers: headers,
      startAt: Duration.zero,
      title: track.title,
    );
    if (!mounted) return;
    if (announce) {
      _session.send(<String, dynamic>{
        't': WatchPartyProtocol.typePlay,
        'url': url,
        'key': keyHex,
        'headers': headers,
        'title': track.title,
        'index': target,
        'pos': 0,
      });
    }
    _publishState();
  }

  void _togglePlay() {
    if (!_isHost) return;
    final NativePlayer? player = _player;
    if (player == null) return;
    if (_playing) {
      unawaited(player.pause());
      _session.send(<String, dynamic>{
        't': WatchPartyProtocol.typePause,
        'pos': _position.inMilliseconds,
      });
    } else {
      unawaited(player.play());
      _session.send(<String, dynamic>{
        't': WatchPartyProtocol.typeResume,
        'pos': _position.inMilliseconds,
      });
    }
    setState(() => _playing = !_playing);
    _publishState();
  }

  void _seekTo(double milliseconds) {
    if (!_isHost) return;
    final Duration target = Duration(milliseconds: milliseconds.round());
    unawaited(_player?.seek(target) ?? Future<void>.value());
    setState(() => _position = target);
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typeSeek,
      'pos': target.inMilliseconds,
    });
    _publishState();
  }

  // ---------------------------------------------------------------- 交互

  void _addChat(_ChatEntry entry) {
    if (!mounted) return;
    setState(() => _chats.add(entry));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_chatScroll.hasClients) return;
      _chatScroll.animateTo(
        _chatScroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  void _sendChat() {
    final String text = _chatController.text.trim();
    if (text.isEmpty) return;
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typeChat,
      'text': text,
    });
    _addChat(_ChatEntry(name: _nickname, text: text, mine: true));
    _chatController.clear();
    _chatFocus.requestFocus();
  }

  void _sendLink() {
    if (!_isHost) return;
    final String link = _linkController.text.trim();
    if (link.isEmpty) return;
    if (!link.startsWith('http://') && !link.startsWith('https://')) {
      _addChat(
        _ChatEntry(name: '系统', text: '直链要 http 开头', mine: false, system: true),
      );
      return;
    }
    _linkController.clear();
    _tracks.add(WatchPartyTrack(title: '直链 ${_tracks.length + 1}', url: link));
    setState(() => _tracks.length);
    unawaited(_hostPlay(_tracks.length - 1, announce: true));
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typeList,
      'items': <Map<String, dynamic>>[
        for (final WatchPartyTrack track in _tracks)
          <String, dynamic>{'n': track.title},
      ],
      'index': _tracks.length - 1,
    });
  }

  void _pickTrack(int index) {
    if (_isHost) {
      unawaited(_hostPlay(index, announce: true));
      return;
    }
    if (_hostGone) {
      // 切集要房主那边去站点取流，房主不在就只能看手上这一集。
      _addChat(
        _ChatEntry(
          name: '系统',
          text: '房主已离开，换集要等房主回来',
          mine: false,
          system: true,
        ),
      );
      return;
    }
    _session.send(<String, dynamic>{
      't': WatchPartyProtocol.typePick,
      'index': index,
    });
  }

  Future<void> _rename() async {
    final TextEditingController controller = TextEditingController(
      text: _nickname,
    );
    final String? value = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => AlertDialog(
        backgroundColor: _wpSurface,
        title: const Text('改昵称', style: TextStyle(color: _wpText)),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: 12,
          style: const TextStyle(color: _wpText),
          decoration: const InputDecoration(
            hintText: '房间里显示的名字',
            hintStyle: TextStyle(color: _wpMuted),
            counterStyle: TextStyle(color: _wpMuted),
          ),
          onSubmitted: (String text) => Navigator.of(context).pop(text),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消', style: TextStyle(color: _wpMuted)),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('好', style: TextStyle(color: _wpAccent)),
          ),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.trim().isEmpty) return;
    _session.rename(value);
    setState(() => _nickname = _session.nickname);
  }

  Future<void> _confirmLeave() async {
    if (_leaving) return;
    _leaving = true;
    _syncTimer?.cancel();
    await _releasePlayer();
    await _session.leave();
    if (mounted) Navigator.of(context).pop();
  }

  // ---------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_confirmLeave());
      },
      child: Scaffold(
        backgroundColor: _wpBg,
        body: SafeArea(
          child: Column(
            children: <Widget>[
              _buildHeader(),
              _buildStatusLine(),
              _buildPlayer(),
              _buildTransport(),
              _buildTitleLine(),
              if (_isHost) _buildLinkRow(),
              _buildMembers(),
              Expanded(child: _buildPanel()),
              _buildComposer(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
      child: Row(
        children: <Widget>[
          const Text('🎬', style: TextStyle(fontSize: 18)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '一起看 · 房间 ${widget.roomId}',
              style: const TextStyle(
                color: _wpText,
                fontSize: 16,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          TextButton(
            onPressed: _rename,
            child: const Text('改昵称', style: TextStyle(color: _wpAccent)),
          ),
          IconButton(
            onPressed: _confirmLeave,
            icon: const Icon(Icons.power_settings_new, color: _wpAccentWarm),
            tooltip: '离开房间',
          ),
        ],
      ),
    );
  }

  Widget _buildStatusLine() {
    return ValueListenableBuilder<WatchPartyPhase>(
      valueListenable: _session.phase,
      builder: (BuildContext context, WatchPartyPhase phase, _) {
        final bool ok = phase == WatchPartyPhase.connected;
        final String text = switch (phase) {
          WatchPartyPhase.idle => '准备中',
          WatchPartyPhase.connecting => '正在连接房间服务器…',
          WatchPartyPhase.connected => _isHost
              ? '已连接 · 你是房主'
              : (_hostGone
                    ? (_finished ? '本集已播完 · 房主已离开' : '房主已离开 · 本集播完为止')
                    : '已连接 · 跟随房主'),
          WatchPartyPhase.failed => _session.error.value ?? '连接失败',
        };
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: <Widget>[
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: ok
                      ? const Color(0xFF4BE1A0)
                      : (phase == WatchPartyPhase.failed
                            ? _wpAccentWarm
                            : _wpMuted),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  text,
                  style: const TextStyle(color: _wpMuted, fontSize: 12),
                ),
              ),
              if (phase == WatchPartyPhase.failed)
                TextButton(
                  onPressed: () => unawaited(_session.connect()),
                  child: const Text('重试', style: TextStyle(color: _wpAccent)),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPlayer() {
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        color: Colors.black,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            _buildSurface(),
            // 起播到第一帧之间是黑的，这一层转圈顶住，别让人以为卡死。
            if ((_buffering || !_firstFrame) && _textureId != null)
              const Center(
                child: SizedBox(
                  width: 26,
                  height: 26,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: _wpAccent,
                  ),
                ),
              ),
            if (_playbackError != null)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Text(
                    _playbackError!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: _wpMuted, fontSize: 13),
                  ),
                ),
              ),
            if (_textureId == null && _playbackError == null)
              const Center(
                child: Text(
                  '等待房主开播…',
                  style: TextStyle(color: _wpMuted, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSurface() {
    final int? textureId = _textureId;
    if (textureId == null) return const SizedBox.shrink();
    Widget surface = Texture(textureId: textureId);
    final Size? size = _videoSize;
    if (size != null && size.width > 0 && size.height > 0) {
      surface = FittedBox(
        fit: BoxFit.contain,
        child: SizedBox(width: size.width, height: size.height, child: surface),
      );
    }
    return IgnorePointer(child: surface);
  }

  Widget _buildTransport() {
    final double total = _duration.inMilliseconds.toDouble();
    final double current = _dragging
        ? _dragValue
        : _position.inMilliseconds.toDouble().clamp(0, total <= 0 ? 1 : total);
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 12, 0),
      child: Row(
        children: <Widget>[
          IconButton(
            onPressed: _isHost ? _togglePlay : null,
            icon: Icon(
              _playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
              size: 34,
              color: _isHost ? _wpAccent : _wpMuted,
            ),
          ),
          Expanded(
            child: SliderTheme(
              data: SliderTheme.of(context).copyWith(
                trackHeight: 3,
                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                activeTrackColor: _wpAccent,
                inactiveTrackColor: _wpSurfaceSoft,
                thumbColor: _wpAccent,
              ),
              child: Slider(
                value: total <= 0 ? 0 : current.clamp(0, total),
                max: total <= 0 ? 1 : total,
                onChanged: _isHost
                    ? (double value) => setState(() {
                        _dragging = true;
                        _dragValue = value;
                      })
                    : null,
                onChangeEnd: _isHost
                    ? (double value) {
                        setState(() => _dragging = false);
                        _seekTo(value);
                      }
                    : null,
              ),
            ),
          ),
          Text(
            '${_format(current)} / ${_format(total)}',
            style: const TextStyle(color: _wpMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildTitleLine() {
    final String state = _playbackError != null
        ? '出错了'
        : (_buffering
              ? '缓冲中'
              : (_playing ? '播放中' : (_textureId == null ? '未开播' : '已暂停')));
    final String title = _currentTitle.isEmpty
        ? '一起看'
        : '$_currentTitle · ${_tracks.isEmpty ? '' : _tracks[_index].title}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: _wpText,
                fontSize: 14,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '${_finished ? '本集已播完' : '${_hostGone && !_isHost ? '房主已离开' : '房主'} ${_format(_position.inMilliseconds.toDouble())}'} · $state',
            style: const TextStyle(color: _wpMuted, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildLinkRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: TextField(
              controller: _linkController,
              style: const TextStyle(color: _wpText, fontSize: 13),
              textInputAction: TextInputAction.go,
              onSubmitted: (_) => _sendLink(),
              decoration: InputDecoration(
                isDense: true,
                hintText: '粘贴视频直链换片（.m3u8 / .mp4）',
                hintStyle: const TextStyle(color: _wpMuted, fontSize: 12),
                filled: true,
                fillColor: _wpSurface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(10),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            onPressed: _sendLink,
            style: FilledButton.styleFrom(
              backgroundColor: _wpAccent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            ),
            child: const Text('换片', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
  }

  Widget _buildMembers() {
    return SizedBox(
      height: 38,
      child: ValueListenableBuilder<List<WatchPartyMember>>(
        valueListenable: _session.members,
        builder: (BuildContext context, List<WatchPartyMember> members, _) {
          final List<WatchPartyMember> all = <WatchPartyMember>[
            if (!members.any(
              (WatchPartyMember m) => m.clientId == _session.clientId,
            ))
              WatchPartyMember(
                clientId: _session.clientId,
                name: _nickname,
                isHost: _isHost,
                online: true,
              ),
            ...members,
          ];
          return ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: all.length,
            separatorBuilder: (BuildContext context, int index) =>
                const SizedBox(width: 8),
            itemBuilder: (BuildContext context, int index) {
              final WatchPartyMember member = all[index];
              final bool online = member.online;
              return Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: _wpSurface,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: member.isHost
                        ? _wpAccentWarm.withValues(alpha: 0.6)
                        : _wpSurfaceSoft,
                  ),
                ),
                child: Row(
                  children: <Widget>[
                    Text(
                      member.isHost ? '👑 ' : '👤 ',
                      style: const TextStyle(fontSize: 11),
                    ),
                    Text(
                      member.name,
                      style: TextStyle(
                        color: online ? _wpText : _wpMuted,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildPanel() {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      decoration: BoxDecoration(
        color: _wpSurface,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        children: <Widget>[
          Row(
            children: <Widget>[
              _panelTab('剧集 ${_tracks.length}', 0),
              _panelTab('聊天', 1),
            ],
          ),
          Expanded(
            child: _tabIndex == 0 ? _buildTrackList() : _buildChatList(),
          ),
        ],
      ),
    );
  }

  Widget _panelTab(String label, int index) {
    final bool active = _tabIndex == index;
    return Expanded(
      child: InkWell(
        onTap: () => setState(() => _tabIndex = index),
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: active ? _wpAccent : Colors.transparent,
                width: 2,
              ),
            ),
          ),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? _wpText : _wpMuted,
              fontSize: 13,
              fontWeight: active ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTrackList() {
    if (_tracks.isEmpty) {
      return const Center(
        child: Text(
          '还没有剧集，粘贴直链换片试试',
          style: TextStyle(color: _wpMuted, fontSize: 12),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: _tracks.length,
      itemBuilder: (BuildContext context, int index) {
        final WatchPartyTrack track = _tracks[index];
        final bool active = index == _index;
        return ListTile(
          dense: true,
          onTap: () => _pickTrack(index),
          leading: Icon(
            active ? Icons.graphic_eq : Icons.play_arrow_outlined,
            size: 18,
            color: active ? _wpAccent : _wpMuted,
          ),
          title: Text(
            track.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: active ? _wpText : _wpMuted, fontSize: 13),
          ),
        );
      },
    );
  }

  Widget _buildChatList() {
    if (_chats.isEmpty) {
      return const Center(
        child: Text('说点什么吧', style: TextStyle(color: _wpMuted, fontSize: 12)),
      );
    }
    return ListView.builder(
      controller: _chatScroll,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: _chats.length,
      itemBuilder: (BuildContext context, int index) {
        final _ChatEntry entry = _chats[index];
        if (entry.system) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Text(
              '${entry.name} ${entry.text}',
              style: const TextStyle(color: _wpMuted, fontSize: 11),
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: RichText(
            text: TextSpan(
              children: <InlineSpan>[
                TextSpan(
                  text: '${entry.name}：',
                  style: TextStyle(
                    color: entry.mine ? _wpAccent : _wpAccentWarm,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                TextSpan(
                  text: entry.text,
                  style: const TextStyle(color: _wpText, fontSize: 13),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildComposer() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      child: Row(
        children: <Widget>[
          Expanded(
            child: TextField(
              controller: _chatController,
              focusNode: _chatFocus,
              style: const TextStyle(color: _wpText, fontSize: 13),
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _sendChat(),
              decoration: InputDecoration(
                isDense: true,
                hintText: _tabIndex == 0 ? '点上面的剧集切换给大家' : '说点什么…',
                hintStyle: const TextStyle(color: _wpMuted, fontSize: 12),
                filled: true,
                fillColor: _wpSurface,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(20),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filled(
            onPressed: _sendChat,
            style: IconButton.styleFrom(backgroundColor: _wpAccent),
            icon: const Icon(Icons.send_rounded, size: 18),
          ),
        ],
      ),
    );
  }

  static String _format(double milliseconds) {
    final int total = (milliseconds / 1000).floor().clamp(0, 359999);
    final int hours = total ~/ 3600;
    final int minutes = (total % 3600) ~/ 60;
    final int seconds = total % 60;
    final String mm = hours > 0
        ? minutes.toString().padLeft(2, '0')
        : minutes.toString();
    final String ss = seconds.toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$mm:$ss' : '$mm:$ss';
  }
}
