import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/watch_party/watch_party_protocol.dart';

/// 一起看协议层：主题拼法、房间号、取字段的容错。
///
/// 这几样一旦写歪，房主和客人会上到不同的主题上——表现出来就是「明明
/// 进了同一个房号，两边谁也看不到谁」。所以锁死字符串形态，别随手改。
void main() {
  group('主题', () {
    test('房间的三个主题都挂在同一个房号下', () {
      expect(WatchPartyProtocol.topicMessage('123456'), 'xc/room/123456/msg');
      expect(WatchPartyProtocol.topicState('123456'), 'xc/room/123456/state');
      expect(
        WatchPartyProtocol.topicPresence('123456', 'c-abc'),
        'xc/room/123456/p/c-abc',
      );
      expect(
        WatchPartyProtocol.topicPresenceWildcard('123456'),
        'xc/room/123456/p/+',
      );
    });
  });

  group('房号与客户端号', () {
    test('房号是 6 位纯数字且不带前导零', () {
      for (int i = 0; i < 200; i++) {
        final String room = WatchPartyProtocol.makeRoomId();
        expect(room.length, 6);
        expect(RegExp(r'^\d{6}$').hasMatch(room), isTrue);
        expect(room.startsWith('0'), isFalse);
      }
    });

    test('客户端号每次都不一样', () {
      final Set<String> seen = <String>{
        for (int i = 0; i < 50; i++) WatchPartyProtocol.makeClientId(),
      };
      expect(seen.length, 50);
    });
  });

  group('解码', () {
    test('正常 JSON 解成 Map', () {
      final Map<String, dynamic> map = WatchPartyProtocol.decode(
        jsonEncode(<String, dynamic>{'t': 'chat', 'text': '喂'}),
      );
      expect(map['t'], 'chat');
      expect(map['text'], '喂');
    });

    test('坏包不抛异常，回空表', () {
      expect(WatchPartyProtocol.decode('不是 JSON'), isEmpty);
      expect(WatchPartyProtocol.decode('[]'), isEmpty);
      expect(WatchPartyProtocol.decode(''), isEmpty);
    });
  });

  group('容错取值', () {
    test('readInt 认数字、数字字符串，其余给默认值', () {
      expect(WatchPartyProtocol.readInt(12), 12);
      expect(WatchPartyProtocol.readInt('12'), 12);
      expect(WatchPartyProtocol.readInt('12.0'), 12);
      expect(WatchPartyProtocol.readInt(null, 7), 7);
      expect(WatchPartyProtocol.readInt('x', 7), 7);
    });

    test('readBool 认布尔与常见字面量', () {
      expect(WatchPartyProtocol.readBool(true), isTrue);
      expect(WatchPartyProtocol.readBool('true'), isTrue);
      expect(WatchPartyProtocol.readBool(1), isTrue);
      expect(WatchPartyProtocol.readBool(false), isFalse);
      expect(WatchPartyProtocol.readBool('false'), isFalse);
      expect(WatchPartyProtocol.readBool(null, true), isTrue);
    });

    test('readHeaders 收下所有非空值并转成字符串，丢掉空值与非字符串键', () {
      final Map<String, String> headers = WatchPartyProtocol.readHeaders(
        <String, dynamic>{'Referer': 'https://a', 'n': 3, 'gone': null},
      );
      // HTTP 头只能是字符串：数字就地转字，null 直接不要。
      expect(headers, <String, String>{'Referer': 'https://a', 'n': '3'});
      expect(WatchPartyProtocol.readHeaders(null), isEmpty);
      expect(WatchPartyProtocol.readHeaders('x'), isEmpty);
    });
  });

  group('房员', () {
    test('成员表按房主优先、在线优先排', () {
      const WatchPartyMember host = WatchPartyMember(
        clientId: 'c1',
        name: '房主',
        isHost: true,
        online: true,
      );
      const WatchPartyMember guest = WatchPartyMember(
        clientId: 'c2',
        name: '客人',
        isHost: false,
        online: true,
      );
      const WatchPartyMember gone = WatchPartyMember(
        clientId: 'c3',
        name: '走了',
        isHost: false,
        online: false,
      );
      final List<WatchPartyMember> sorted = <WatchPartyMember>[
        gone,
        guest,
        host,
      ]..sort(WatchPartyMember.compare);
      expect(sorted.map((WatchPartyMember m) => m.clientId).toList(), <String>[
        'c1',
        'c2',
        'c3',
      ]);
    });
  });

  group('剧集轨道', () {
    test('copyWith 保留 itemId，只换地址与密钥', () {
      const WatchPartyTrack track = WatchPartyTrack(
        title: '第 1 集',
        itemId: 'vid-1',
      );
      final WatchPartyTrack next = track.copyWith(
        url: 'https://cdn/x.m3u8',
        keyHex: 'ab',
        headers: <String, String>{'Referer': 'https://s'},
      );
      expect(next.itemId, 'vid-1');
      expect(next.url, 'https://cdn/x.m3u8');
      expect(next.keyHex, 'ab');
      expect(next.headers['Referer'], 'https://s');
      expect(next.title, '第 1 集');
    });
  });
  _hostLeaveTests();
}

void _hostLeaveTests() {
  group('房主退房', () {
    const WatchPartyMember hostOn = WatchPartyMember(
      clientId: 'h1',
      name: '房主',
      isHost: true,
      online: true,
    );
    const WatchPartyMember hostOff = WatchPartyMember(
      clientId: 'h1',
      name: '房主',
      isHost: true,
      online: false,
    );
    const WatchPartyMember guest = WatchPartyMember(
      clientId: 'g1',
      name: '客人',
      isHost: false,
      online: true,
    );
    test('房主在线时才算在房间', () {
      expect(WatchPartyMember.hostOnline(<WatchPartyMember>[hostOn, guest]), isTrue);
      expect(WatchPartyMember.hostOnline(<WatchPartyMember>[hostOff, guest]), isFalse);
      expect(WatchPartyMember.hostOnline(<WatchPartyMember>[guest]), isFalse);
      expect(WatchPartyMember.hostOnline(<WatchPartyMember>[]), isFalse);
    });

    test('名单里出现过房主才算见过房主,免得客人先到被误判成房主走了', () {
      expect(WatchPartyMember.hostSeen(<WatchPartyMember>[guest]), isFalse);
      expect(WatchPartyMember.hostSeen(<WatchPartyMember>[hostOff]), isTrue);
      expect(WatchPartyMember.hostSeen(<WatchPartyMember>[]), isFalse);
    });

    test('房主走了以后不再跟任何播放指令', () {
      for (final String type in <String>[
        WatchPartyProtocol.typeSync,
        WatchPartyProtocol.typePlay,
        WatchPartyProtocol.typeSeek,
        WatchPartyProtocol.typePause,
        WatchPartyProtocol.typeResume,
      ]) {
        expect(
          WatchPartyMember.shouldFollowRemote(
            isHost: false,
            hostGone: true,
            type: type,
          ),
          isFalse,
          reason: '$type 不该再跟随',
        );
        expect(
          WatchPartyMember.shouldFollowRemote(
            isHost: false,
            hostGone: false,
            type: type,
          ),
          isTrue,
          reason: '$type 房主还在时要跟随',
        );
      }
      // 聊天、成员进出这些不归它管，房主走了也照常收。
      expect(
        WatchPartyMember.shouldFollowRemote(
          isHost: false,
          hostGone: false,
          type: WatchPartyProtocol.typeChat,
        ),
        isFalse,
      );
      expect(
        WatchPartyMember.shouldFollowRemote(
          isHost: true,
          hostGone: false,
          type: WatchPartyProtocol.typeSync,
        ),
        isFalse,
      );
    });

    test('bye 带 host 标记,老版本不带就查名单', () {
      final Map<String, dynamic> body = WatchPartyProtocol.decode(
        '{"t":"bye","from":"h1","host":true}',
      );
      expect(body['t'], WatchPartyProtocol.typeBye);
      expect(WatchPartyProtocol.readBool(body['host']), isTrue);
      final Map<String, dynamic> legacy = WatchPartyProtocol.decode(
        '{"t":"bye","from":"h1"}',
      );
      expect(WatchPartyProtocol.readBool(legacy['host']), isFalse);
    });
  });

  group('房间服务器通道', () {
    test('国内节点排在最前面', () {
      expect(WatchPartyProtocol.brokers.first, contains('broker-cn.emqx.io'));
      expect(WatchPartyProtocol.brokers.length, greaterThanOrEqualTo(3));
    });

    test('没有历史记录时,第一波是列表最前面两条', () {
      final List<List<String>> waves = WatchPartyProtocol.brokerWaves();
      expect(waves.first.length, WatchPartyProtocol.fastLaneCount);
      expect(
        waves.first,
        WatchPartyProtocol.brokers.take(WatchPartyProtocol.fastLaneCount),
      );
    });

    test('上次连通的通道会提到第一波第一个', () {
      final String last = WatchPartyProtocol.brokers.last;
      final List<List<String>> waves = WatchPartyProtocol.brokerWaves(
        preferred: last,
      );
      expect(waves.first.first, last);
      expect(waves.first.length, WatchPartyProtocol.fastLaneCount);
    });

    test('两波合起来不重不漏,覆盖全部通道', () {
      for (final String? preferred in <String?>[
        null,
        WatchPartyProtocol.brokers.first,
        WatchPartyProtocol.brokers.last,
        'wss://not-in-list.example/mqtt',
      ]) {
        final List<String> flat = <String>[
          for (final List<String> wave in WatchPartyProtocol.brokerWaves(
            preferred: preferred,
          ))
            ...wave,
        ];
        expect(flat.length, WatchPartyProtocol.brokers.length);
        expect(flat.toSet().length, flat.length);
        expect(flat.toSet(), WatchPartyProtocol.brokers.toSet());
      }
    });
  });
}
