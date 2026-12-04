import 'dart:convert';
import 'dart:math';

/// 一起看的房间协议。
///
/// 主题布局（与既有房间互通，别改前缀）：
/// - `xc/room/{房号}/msg`    广播消息，QoS 1
/// - `xc/room/{房号}/state`  房主播放状态，retain，QoS 1（后进房先拿它）
/// - `xc/room/{房号}/p/{id}` 成员在线状态，retain，QoS 1（遗嘱写 `on:false`）
class WatchPartyProtocol {
  const WatchPartyProtocol._();

  static const String typeJoin = 'join';
  static const String typeBye = 'bye';
  static const String typeChat = 'chat';
  static const String typePlay = 'play';
  static const String typeSeek = 'seek';
  static const String typePause = 'pause';
  static const String typeResume = 'resume';
  static const String typeSync = 'sync';
  static const String typeNeedState = 'needstate';
  static const String typeList = 'list';
  static const String typePick = 'pick';
  static const String typeNick = 'nick';

  /// 公共 broker 备选。房间号是随机的，撞房概率可以忽略；broker 挂了换
  /// 下一个重连，房间本身不需要重建。
  ///
  /// 顺序有讲究：国内网络到 hivemq / mosquitto 这两个长期连不上（8884、
  /// 8081 这条路经常直接超时），所以先给 EMQX 的国内节点，再给 EMQX 全球
  /// 节点；前两个都不通才去试境外那两个。会话层会并发试前两条、再并发试
  /// 后两条，不会一条条干等。
  static const List<String> brokers = <String>[
    'wss://broker-cn.emqx.io:8084/mqtt',
    'wss://broker.emqx.io:8084/mqtt',
    'wss://broker.hivemq.com:8884/mqtt',
    'wss://test.mosquitto.org:8081/mqtt',
  ];

  /// 第一波并发尝试的条数（快的一批）。
  static const int fastLaneCount = 2;

  /// 把 broker 切成两波：第一波是"上次连通的 + 列表最前面那几个"，第二波
  /// 是剩下的。同一波内部并发连，谁先 CONNACK 用谁。
  static List<List<String>> brokerWaves({String? preferred}) {
    if (brokers.isEmpty) return const <List<String>>[];
    final List<String> fast = <String>[];
    if (preferred != null && brokers.contains(preferred)) fast.add(preferred);
    for (final String url in brokers) {
      if (fast.length >= fastLaneCount) break;
      if (!fast.contains(url)) fast.add(url);
    }
    final List<String> rest = <String>[
      for (final String url in brokers)
        if (!fast.contains(url)) url,
    ];
    return <List<String>>[fast, if (rest.isNotEmpty) rest];
  }

  static String topicMessage(String roomId) => 'xc/room/$roomId/msg';

  static String topicState(String roomId) => 'xc/room/$roomId/state';

  static String topicPresence(String roomId, String clientId) =>
      'xc/room/$roomId/p/$clientId';

  static String topicPresenceWildcard(String roomId) => 'xc/room/$roomId/p/+';

  /// 房号：6 位数字，好念好记（截图里也是这个形态）。
  ///
  /// 纯时间戳取模会翻车：同一微秒里连调两次拿到同一个号。掺一个随机数
  /// 进去，两位一起变。
  static String makeRoomId() {
    final int now = DateTime.now().microsecondsSinceEpoch;
    final int value = 100000 + ((now + _random.nextInt(900000)) % 900000);
    return '$value';
  }

  static String makeClientId() {
    final int now = DateTime.now().microsecondsSinceEpoch;
    return 'xc${now.toRadixString(16)}${_random.nextInt(0x10000).toRadixString(16).padLeft(4, '0')}';
  }

  static final Random _random = Random.secure();

  /// 房间里的一个可播放条目。`url` 只有房主解析过才有值；客人端拿到的是
  /// 房主发过来的直链。
  static Map<String, dynamic> decode(String payload) {
    try {
      final Object? decoded = jsonDecode(payload);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.cast<String, dynamic>();
    } on FormatException {
      // 不是 JSON 就当空消息（公共 broker 上任何脏数据都不该炸页面）。
    }
    return const <String, dynamic>{};
  }

  static Map<String, String> readHeaders(Object? raw) {
    if (raw is! Map) return const <String, String>{};
    final Map<String, String> out = <String, String>{};
    raw.forEach((Object? key, Object? value) {
      if (key is String && value != null) out[key] = '$value';
    });
    return out;
  }

  static int readInt(Object? raw, [int fallback = 0]) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) {
      // 房主侧的位置可能被 JSON 化成 "1234.0"，直接 int.tryParse 会掉成
      // 默认值——客人就会一直 seek 到 0，表现为「一进房就回到开头」。
      final int? direct = int.tryParse(raw);
      if (direct != null) return direct;
      return double.tryParse(raw)?.toInt() ?? fallback;
    }
    return fallback;
  }

  static bool readBool(Object? raw, [bool fallback = false]) {
    if (raw is bool) return raw;
    if (raw is num) return raw != 0;
    if (raw is String) return raw == 'true' || raw == '1';
    return fallback;
  }
}

/// 房间里的一个"成员"。
class WatchPartyMember {
  const WatchPartyMember({
    required this.clientId,
    required this.name,
    required this.isHost,
    required this.online,
  });

  final String clientId;
  final String name;
  final bool isHost;
  final bool online;

  /// 这条消息要不要跟。房主自己不发指令给自己；房主退房以后，客人手上
  /// 这一集继续播完为止，任何远端播放指令都不再执行（不然会被一条迟到的
  /// pause 或旧 sync 拽回去）。
  static bool shouldFollowRemote({
    required bool isHost,
    required bool hostGone,
    required String type,
  }) {
    if (isHost || hostGone) return false;
    switch (type) {
      case WatchPartyProtocol.typeSync:
      case WatchPartyProtocol.typePlay:
      case WatchPartyProtocol.typeSeek:
      case WatchPartyProtocol.typePause:
      case WatchPartyProtocol.typeResume:
        return true;
    }
    return false;
  }

  /// 房间成员排序：房主永远第一，其余按名字。离线的不剔除——MQTT 遗嘱
  /// 可能丢，人只是暂时掉线。
  static int compare(WatchPartyMember a, WatchPartyMember b) {
    if (a.isHost != b.isHost) return a.isHost ? -1 : 1;
    return a.name.compareTo(b.name);
  }

  /// 房间里的房主是不是还在线。房主退出房间以后，客人手上这一集照样
  /// 播到底，只是不再跟任何远端指令走——所以这张表空着不代表房间散了。
  static bool hostOnline(List<WatchPartyMember> members) {
    for (final WatchPartyMember member in members) {
      if (member.isHost && member.online) return true;
    }
    return false;
  }

  /// 房主是不是已经在名单里出现过（有人退出时它会留在表里但标离线）。
  static bool hostSeen(List<WatchPartyMember> members) {
    for (final WatchPartyMember member in members) {
      if (member.isHost) return true;
    }
    return false;
  }

  WatchPartyMember copyWith({String? name, bool? online}) {
    return WatchPartyMember(
      clientId: clientId,
      name: name ?? this.name,
      isHost: isHost,
      online: online ?? this.online,
    );
  }
}

/// 房间播放列表的一项。房主侧的 `itemId` 用来回站点取流；客人侧只有
/// 标题，真要切集就发 `pick` 让房主切。
class WatchPartyTrack {
  const WatchPartyTrack({
    required this.title,
    this.itemId = '',
    this.url = '',
    this.keyHex = '',
    this.headers = const <String, String>{},
  });

  final String title;
  final String itemId;
  final String url;
  final String keyHex;
  final Map<String, String> headers;

  WatchPartyTrack copyWith({
    String? title,
    String? url,
    String? keyHex,
    Map<String, String>? headers,
  }) {
    return WatchPartyTrack(
      title: title ?? this.title,
      itemId: itemId,
      url: url ?? this.url,
      keyHex: keyHex ?? this.keyHex,
      headers: headers ?? this.headers,
    );
  }
}
