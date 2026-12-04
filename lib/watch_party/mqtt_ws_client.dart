import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一条落到房间里的 MQTT 消息。
class MqttPublishEvent {
  const MqttPublishEvent({
    required this.topic,
    required this.payload,
    required this.retain,
  });

  final String topic;
  final String payload;
  final bool retain;
}

/// 手写的最小 MQTT 3.1.1 客户端（WebSocket 传输）。
///
/// 一起看只要 CONNECT / SUBSCRIBE / PUBLISH / PING 四件事，为此引一整个
/// MQTT 包不划算（而且多数包在 Android 上还要额外平台通道），所以这里
/// 直接把固定头 + 剩余长度 + 载荷编解码写在本地。QoS 固定 1：房间里的
/// 播放指令丢一条就是一次卡画面，不值得为 QoS 2 多两轮握手。
class MqttWsClient {
  MqttWsClient();

  /// keep-alive 秒数随 CONNECT 报给 broker；心跳按它的一半发 PINGREQ。
  static const int _keepAliveSeconds = 30;
  static const Duration _heartbeatInterval = Duration(seconds: 15);

  /// 连不上时多久放弃换下一个。移动网络下 8 秒已经够判定：真能连的
  /// broker 一般 1~2 秒就 CONNACK。
  static const Duration _connectTimeout = Duration(seconds: 8);

  /// 连上以后这么久收不到 broker 任何字节（含 PINGRESP）就当这条链路死了。
  /// 手机切网、VPN 掉线这种半死连接不会给 FIN，只能靠这个兜。
  static const Duration _idleTimeout = Duration(seconds: 45);

  /// 连接断掉时通知外面（只在连成功过之后触发一次）。会话层拿它做自动重连。
  void Function()? onDisconnected;

  WebSocket? _socket;
  StreamSubscription<dynamic>? _socketSub;
  Timer? _heartbeat;
  final List<int> _incoming = <int>[];
  int _nextPacketId = 0;
  bool _closed = false;
  bool _everConnected = false;
  bool _lostNotified = false;
  DateTime _lastInbound = DateTime.now();

  final StreamController<MqttPublishEvent> _publishes =
      StreamController<MqttPublishEvent>.broadcast();

  final Completer<void> _connected = Completer<void>();
  final Completer<String> _failure = Completer<String>();

  /// 订阅到的消息。
  Stream<MqttPublishEvent> get publishes => _publishes.stream;

  bool get isConnected => _connected.isCompleted && !_closed;

  /// 连上 broker 并完成订阅；CONNACK 前任何异常都从这里抛出去，调用方换
  /// 下一个 broker 重试。
  Future<void> connect(
    String url, {
    required String clientId,
    required String willTopic,
    required String willPayload,
    List<String> subscribeTopics = const [],
  }) async {
    final String resolved = _normalizeUrl(url);
    WebSocket socket;
    try {
      socket = await WebSocket.connect(
        resolved,
        protocols: const ['mqtt'],
      ).timeout(_connectTimeout);
    } on Object {
      // 少数 broker 见到不需要的子协议会直接拒握手，退回不带子协议。
      // 这一趟给的时间短一些：真不通的时候别在这儿再耗八秒。
      socket = await WebSocket.connect(
        resolved,
      ).timeout(const Duration(seconds: 4));
    }
    socket.pingInterval = null;
    _socket = socket;
    _socketSub = socket.listen(
      _onSocketData,
      onError: (Object error) => _fail('连接断开：$error'),
      onDone: () => _fail('连接已关闭'),
      cancelOnError: false,
    );
    socket.add(_packet(0x10, _connectBody(clientId, willTopic, willPayload)));
    await Future.any(<Future<void>>[
      _connected.future,
      _failure.future.then((String message) => throw StateError(message)),
    ]).timeout(
      _connectTimeout,
      onTimeout: () => throw StateError('broker 无响应'),
    );
    for (final String topic in subscribeTopics) {
      _subscribe(topic);
    }
    _heartbeat = Timer.periodic(_heartbeatInterval, (_) => _ping());
  }

  /// 发布一条消息。QoS 1，broker 没回 PUBACK 前由它自己重投。
  void publish(String topic, String payload, {bool retain = false}) {
    final WebSocket? socket = _socket;
    if (socket == null || _closed) return;
    final List<int> variable = <int>[
      ..._utf8Field(topic),
      ..._uint16(_packetId()),
      ...utf8.encode(payload),
    ];
    socket.add(_packet(retain ? 0x33 : 0x32, variable));
  }

  /// 主动离线：先发 DISCONNECT 让 broker 别按遗嘱报掉线。
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _heartbeat?.cancel();
    final WebSocket? socket = _socket;
    if (socket != null) {
      try {
        socket.add(const <int>[0xe0, 0x00]);
      } on Object {
        // socket 已经没了，DISCONNECT 发不出去也不影响关本地。
      }
    }
    await _socketSub?.cancel();
    await socket?.close();
    await _publishes.close();
  }

  void _subscribe(String topic) {
    final WebSocket? socket = _socket;
    if (socket == null || _closed) return;
    final List<int> body = <int>[
      ..._uint16(_packetId()),
      ..._utf8Field(topic),
      0x01,
    ];
    socket.add(_packet(0x82, body));
  }

  List<int> _connectBody(
    String clientId,
    String willTopic,
    String willPayload,
  ) {
    // flags = willRetain(0x20) | willQos1(0x08) | will(0x04) | cleanSession(0x02)
    return <int>[
      ...utf8.encode('MQTT'),
      0x04,
      0x2e,
      ..._uint16(_keepAliveSeconds),
      ..._utf8Field(clientId),
      ..._utf8Field(willTopic),
      ..._utf8Field(willPayload),
    ];
  }

  void _ping() {
    final WebSocket? socket = _socket;
    if (socket == null || _closed) return;
    if (DateTime.now().difference(_lastInbound) > _idleTimeout) {
      _fail('连接超时');
      return;
    }
    socket.add(const <int>[0xc0, 0x00]);
  }

  void _onSocketData(dynamic data) {
    _lastInbound = DateTime.now();
    if (data is String) {
      _incoming.addAll(utf8.encode(data));
    } else if (data is List<int>) {
      _incoming.addAll(data);
    }
    _drain();
  }

  void _drain() {
    while (true) {
      if (_incoming.length < 2) return;
      final int header = _incoming[0];
      final int? length = _remainingLength(_incoming);
      if (length == null) return;
      final int headerSize = _remainingLengthSize(_incoming);
      final int total = headerSize + length;
      if (total > 268435455) {
        _fail('报文异常');
        return;
      }
      if (_incoming.length < total) return;
      final List<int> body = _incoming.sublist(headerSize, total);
      _incoming.removeRange(0, total);
      _handlePacket(header, body);
    }
  }

  void _handlePacket(int header, List<int> body) {
    final int type = header >> 4;
    switch (type) {
      case 2: // CONNACK
        if (body.length >= 2) {
          final int code = body[1];
          if (code == 0) {
            _everConnected = true;
            _lastInbound = DateTime.now();
            if (!_connected.isCompleted) _connected.complete();
          } else {
            _fail('broker 拒绝连接（$code）');
          }
        }
      case 3: // PUBLISH
        final int qos = (header >> 1) & 0x03;
        if (body.length < 2) return;
        final int topicLength = (body[0] << 8) | body[1];
        if (body.length < 2 + topicLength) return;
        final String topic = utf8.decode(
          body.sublist(2, 2 + topicLength),
          allowMalformed: true,
        );
        int cursor = 2 + topicLength;
        if (qos > 0) {
          if (body.length < cursor + 2) return;
          final int packetId = (body[cursor] << 8) | body[cursor + 1];
          cursor += 2;
          _publishAck(packetId);
        }
        if (cursor > body.length) return;
        final String payload = utf8.decode(
          body.sublist(cursor),
          allowMalformed: true,
        );
        if (!_publishes.isClosed) {
          _publishes.add(
            MqttPublishEvent(
              topic: topic,
              payload: payload,
              retain: (header & 0x01) != 0,
            ),
          );
        }
      default:
        // SUBACK / PINGRESP / PUBACK 不需要处理：QoS 1 的确认由 broker 侧
        // 负责重投，我们这边只关心消息本身。
        break;
    }
  }

  void _publishAck(int packetId) {
    final WebSocket? socket = _socket;
    if (socket == null || _closed) return;
    socket.add(_packet(0x40, _uint16(packetId)));
  }

  void _fail(String message) {
    if (!_failure.isCompleted) _failure.complete(message);
    if (_everConnected && !_closed && !_lostNotified) {
      _lostNotified = true;
      _heartbeat?.cancel();
      onDisconnected?.call();
    }
  }

  static String _normalizeUrl(String url) {
    final String trimmed = url.trim();
    if (trimmed.contains('://')) return trimmed;
    return 'wss://$trimmed/mqtt';
  }

  int _packetId() {
    _nextPacketId = _nextPacketId % 65535 + 1;
    return _nextPacketId;
  }

  static List<int> _utf8Field(String value) {
    final List<int> bytes = utf8.encode(value);
    return <int>[..._uint16(bytes.length), ...bytes];
  }

  static List<int> _uint16(int value) => <int>[
    (value >> 8) & 0xff,
    value & 0xff,
  ];

  static List<int> _packet(int header, List<int> body) => <int>[
    header,
    ..._encodeRemainingLength(body.length),
    ...body,
  ];

  static List<int> _encodeRemainingLength(int length) {
    final List<int> out = <int>[];
    int value = length;
    do {
      int digit = value % 128;
      value ~/= 128;
      if (value > 0) digit |= 0x80;
      out.add(digit);
    } while (value > 0);
    return out;
  }

  static int _remainingLengthSize(List<int> bytes) {
    int size = 0;
    for (int i = 1; i < bytes.length && i <= 4; i++) {
      size++;
      if ((bytes[i] & 0x80) == 0) break;
    }
    return 1 + size;
  }

  static int? _remainingLength(List<int> bytes) {
    int multiplier = 1;
    int value = 0;
    for (int i = 1; i < bytes.length && i <= 4; i++) {
      final int digit = bytes[i];
      value += (digit & 0x7f) * multiplier;
      if ((digit & 0x80) == 0) return value;
      multiplier *= 128;
    }
    return null;
  }
}
