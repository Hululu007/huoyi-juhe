import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/listen_mode_page.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_site_play.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/midnight_gate.dart';
import 'package:fqapp/services/source_registry.dart';

import 'support/fakes.dart';

/// 2026-12-02 用户定版「各区域的源都可以切换、各有各的源都在
/// 各自区域」的组表级测试：
/// - 分区换源候选单点 zoneSwitchCandidates：登记行候选＋本区
///   核心阅读站（含内置成人源）合并，归属只读类型字段；
/// - 小说/听书/漫画三区各自只出本区源，列表与候选同口径；
/// - 内置成人源进名单走 MidnightGate 既有规则（名字带 🔞、
///   按名过滤能拦住、门开能放行），不在组表里硬藏；
/// - 听书播放页补换源入口：传 onSwitchSource 才显示换源钮。

SourceEntry _entry(
  String id,
  SourceKind kind,
  String contentType, {
  bool enabled = true,
}) {
  return SourceEntry(
    id: id,
    name: id,
    kind: kind,
    enabled: enabled,
    extra: {'contentType': contentType},
  );
}

List<String> _ids(List<SourceEntry> entries) => [for (final e in entries) e.id];

void main() {
  group('分区候选单点 zoneSwitchCandidates', () {
    final registry = [
      _entry('leg-novel', SourceKind.legadoImport, 'novel'),
      _entry('leg-audio', SourceKind.legadoImport, 'audio'),
      _entry('py-mixed', SourceKind.pyImport, 'mixed'),
      _entry('jar-audio-plugin', SourceKind.jarImport, 'audio'),
      _entry('py-video', SourceKind.pyImport, 'video'),
      _entry('leg-off', SourceKind.legadoImport, 'novel', enabled: false),
    ];

    test('小说区：登记行小说/综合＋核心小说站全量（成人 12 站在内）', () {
      final result = zoneSwitchCandidates(
        registry,
        types: {ContentType.novel, ContentType.mixed},
      );
      final ids = _ids(result);
      expect(ids, containsAll(['leg-novel', 'py-mixed']));
      // 核心小说站 14 个一个不少，内置成人小说源全在名单里。
      final coreNovel = [
        for (final id in coreReadingSiteIds)
          if (coreReadingKinds[id] == 'novel') id,
      ];
      expect(coreNovel, hasLength(14));
      expect(ids, containsAll(coreNovel));
      expect(ids, containsAll(['1000novel', '69story', 'yinse', 'ssxxs']));
      // 不串区：听书/漫画/视频源不进。
      expect(ids, isNot(contains('leg-audio')));
      expect(ids, isNot(contains('jar-audio-plugin')));
      expect(ids, isNot(contains('py-video')));
      expect(ids, isNot(contains('hsvoice31')));
      expect(ids, isNot(contains('55comics')));
      // 关掉的登记行不进。
      expect(ids, isNot(contains('leg-off')));
    });

    test('听书区：登记行听书/综合＋核心听书站全量（成人 4 站在内）', () {
      final result = zoneSwitchCandidates(
        registry,
        types: {ContentType.audio, ContentType.mixed},
      );
      final ids = _ids(result);
      expect(ids, containsAll(['leg-audio', 'jar-audio-plugin', 'py-mixed']));
      final coreAudio = [
        for (final id in coreReadingSiteIds)
          if (coreReadingKinds[id] == 'audio') id,
      ];
      expect(coreAudio, hasLength(13));
      expect(ids, containsAll(coreAudio));
      // 内置成人听书源：黄色有声小说、H有声小说、ASMR 两站都在名单里。
      expect(ids, containsAll(['hsvoice31', 'hysxs', 'asmrmoon', 'asmrhoney']));
      expect(ids, isNot(contains('leg-novel')));
      expect(ids, isNot(contains('1000novel')));
      expect(ids, isNot(contains('modu18')));
    });

    test('漫画区：核心漫画站全量（成人 4 站在内）、不串小说听书', () {
      final result = zoneSwitchCandidates(
        registry,
        types: {ContentType.comic, ContentType.mixed},
      );
      final ids = _ids(result);
      final coreComic = [
        for (final id in coreReadingSiteIds)
          if (coreReadingKinds[id] == 'comic') id,
      ];
      expect(coreComic, hasLength(11));
      expect(ids, containsAll(coreComic));
      expect(ids, containsAll(['55comics', 'csmanhua', 'ho5ho', 'modu18']));
      expect(ids, contains('py-mixed'));
      expect(ids, isNot(contains('1000novel')));
      expect(ids, isNot(contains('hsvoice31')));
    });

    test('types 为空：核心阅读站 31 个全量＋登记行候选全量', () {
      final result = zoneSwitchCandidates(registry);
      final ids = _ids(result);
      expect(ids, containsAll(coreReadingSiteIds));
      expect(
        ids,
        containsAll([
          'leg-novel',
          'leg-audio',
          'py-mixed',
          'jar-audio-plugin',
          'py-video',
        ]),
      );
    });

    test('同 id 撞名：登记行优先，核心行不重复进表', () {
      final result = zoneSwitchCandidates(
        [_entry('aabook', SourceKind.legadoImport, 'novel')],
        types: {ContentType.novel, ContentType.mixed},
      );
      final aabook = result.where((e) => e.id == 'aabook').toList();
      expect(aabook, hasLength(1));
      expect(aabook.single.kind, SourceKind.legadoImport);
      expect(aabook.single.extra['readingCore'], isNot(true));
    });

    test('核心候选行形态：readingCore 标记＋类型＋显示名与站表一致', () {
      final adult = coreReadingSwitchEntry('1000novel');
      expect(adult.extra['readingCore'], isTrue);
      expect(adult.contentType, ContentType.novel);
      expect(adult.name, coreReadingSiteNames['1000novel']);
      final audio = coreReadingSwitchEntry('hsvoice31');
      expect(audio.contentType, ContentType.audio);
      expect(audio.name, coreReadingSiteNames['hsvoice31']);
    });
  });

  group('内置成人源走成人锁既有规则（按名走 MidnightGate）', () {
    test('成人核心站名带 🔞、非成人不带——与登记行同一条过滤规则', () {
      // showEngineSourceSwitch 的现行过滤：gateOpen 或名字不带
      // 🔞 才列。核心成人源的名字必须能被这条规则拦住（不绕
      // 锁），门开时又必须能放行（不硬藏）。
      for (final id in coreAdultReadingSiteIds) {
        final entry = coreReadingSwitchEntry(id);
        expect(
          MidnightGate.isAdultName(entry.name),
          isTrue,
          reason: '$id 应被成人名规则识别',
        );
      }
      for (final id in ['aabook', 'ylxs', 'tingyou', 'ximalaya', 'kuaikan']) {
        final entry = coreReadingSwitchEntry(id);
        expect(
          MidnightGate.isAdultName(entry.name),
          isFalse,
          reason: '$id 不是成人站、不许误拦',
        );
      }
      // 本线门恒开（2026-11-30 门禁删除后的兼容层）：成人源
      // 在现行规则下照常进名单，不是被组表硬藏。
      expect(MidnightGate.activated.value, isTrue);
    });
  });

  group('听书播放页换源入口', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({'player_playback_rate': 1.0});
      AudioPreferences.instance.resetForTest();
    });

    Future<void> pumpListen(
      WidgetTester tester, {
      void Function(int index)? onSwitchSource,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ListenModePage(
            seriesTitle: '测试听书',
            coverUrl: '',
            episodes: [
              Chapter(itemId: 'ep1', title: '第一集', volumeName: ''),
              Chapter(itemId: 'ep2', title: '第二集', volumeName: ''),
            ],
            initialIndex: 1,
            resolveSource: (_) async => EpisodeSource('https://x.example/a.mp3', ''),
            playerFactory: FakeNativePlayer.new,
            onSwitchSource: onSwitchSource,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('传 onSwitchSource：顶栏出现换源钮、点按回当前集下标', (
      tester,
    ) async {
      int? switchedAt;
      await pumpListen(tester, onSwitchSource: (i) => switchedAt = i);
      final button = find.byKey(const ValueKey('listen-page-switch-source'));
      expect(button, findsOneWidget);
      await tester.tap(button);
      expect(switchedAt, 1);
    });

    testWidgets('不传 onSwitchSource（原站听书）：不显示换源钮', (
      tester,
    ) async {
      await pumpListen(tester);
      expect(
        find.byKey(const ValueKey('listen-page-switch-source')),
        findsNothing,
      );
    });
  });
}
