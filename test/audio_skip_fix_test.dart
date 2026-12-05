// 听书跳过片头/片尾修复（2026-12-04）的验收用例。
//
// 断点背景：
// - 官方链（AudioPage）：「开章瞬间时长未知」时片头跳点永久落空
//   （P6 锁住补跳修复）；设置两行改为与面板其余行同一口径——
//   先关面板再开选择面（P1）。
// - 站源链（ListenModePage）：此前整条链未接——没有设置入口、
//   没有按作品账、播放无跳过判定（L1–L4 锁住接入）。
// 两条链共用 AudioSkipPoints 判定与 AudioPreferences 按书账。
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/pages/listen_mode_page.dart';
import 'package:fqapp/services/audio_playback_choice.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/services/episode_source_cache.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

class _Probe {
  final players = <ControlledNativePlayer>[];
  final requests = <String>[];
  final ControlledReaderStore store;

  _Probe({Map<String, dynamic>? entry})
    : store = ControlledReaderStore(entry: entry);

  Widget app() => MaterialApp(
    home: AudioPage(
      bookId: 'book',
      title: '修复验收听书',
      chapters: [
        for (var i = 1; i <= 3; i++)
          Chapter(itemId: '$i', title: '第$i章', volumeName: '第一卷'),
      ],
      historyStore: store,
      sourceLoader: (id, {toneId}) {
        requests.add(id);
        return Future.value(
          AudioSource(
            itemId: id,
            url: 'https://example.invalid/$id.mp3',
            toneId: toneId ?? '0',
          ),
        );
      },
      voicesLoader: () async => const [],
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
    ),
  );
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/native_player'),
          (call) async => null,
        );
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('fqapp/native_player'),
            null,
          ),
    );
  });

  Future<void> mount(WidgetTester tester, _Probe probe) async {
    await tester.binding.setSurfaceSize(const Size(430, 932));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await _flush(tester);
      await tester.binding.setSurfaceSize(null);
    });
    await tester.pumpWidget(probe.app());
    await _flush(tester);
  }

  group('官方链 AudioPage', () {
    testWidgets('P1 设置层：面板里能选片头秒数并落盘、重开面板回显', (tester) async {
      final probe = _Probe();
      await mount(tester, probe);
      await tester.tap(find.byTooltip('更多'));
      await _flush(tester);
      expect(find.text('播放设置'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('audio_skip_intro')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('audio_skip_intro')));
      await tester.pumpAndSettle();
      // 选择面出现且「15 秒」选项落在屏幕内。
      expect(find.text('15 秒'), findsOneWidget);
      final optRect = tester.getRect(find.text('15 秒'));
      expect(optRect.top, greaterThanOrEqualTo(0));
      expect(optRect.bottom, lessThanOrEqualTo(932));
      await tester.tap(find.text('15 秒'));
      await tester.pumpAndSettle();
      await _flush(tester);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getInt('audio_skip_intro_book'), 15);
      // 重新打开面板应回显 15 秒。
      await tester.tap(find.byTooltip('更多'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('audio_skip_intro')));
      await tester.pumpAndSettle();
      expect(find.text('15 秒'), findsWidgets);
    });

    testWidgets('P2 持久化：重启后（清内存态）面板回显已存值', (tester) async {
      SharedPreferences.setMockInitialValues({
        'audio_skip_intro_book': 15,
        'audio_skip_outro_book': 20,
      });
      AudioPreferences.instance.resetForTest();
      final probe = _Probe();
      await mount(tester, probe);
      await tester.tap(find.byTooltip('更多'));
      await _flush(tester);
      expect(find.text('15 秒'), findsWidgets);
      expect(find.text('20 秒'), findsWidgets);
    });

    testWidgets('P3 生效层片头：从头开章自动 seek 到片头跳点', (tester) async {
      SharedPreferences.setMockInitialValues({'audio_skip_intro_book': 15});
      AudioPreferences.instance.resetForTest();
      final probe = _Probe();
      await mount(tester, probe);
      expect(probe.players.single.calls, contains('seek:15000ms'));
    });

    testWidgets('P4 生效层片尾：进入片尾区间切下一章', (tester) async {
      SharedPreferences.setMockInitialValues({'audio_skip_outro_book': 20});
      AudioPreferences.instance.resetForTest();
      final probe = _Probe();
      await mount(tester, probe);
      final player = probe.players.single;
      // 总时长 120 秒、片尾 20 秒：播到 101 秒触发完成→连播下一章。
      player.emitPosition(const Duration(seconds: 101));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(probe.requests, contains('2'));
    });

    testWidgets('P6 片头补跳：开章时长未知、时长晚到后补跳', (tester) async {
      SharedPreferences.setMockInitialValues({'audio_skip_intro_book': 15});
      AudioPreferences.instance.resetForTest();
      final players = <ControlledNativePlayer>[];
      await tester.binding.setSurfaceSize(const Size(430, 932));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await _flush(tester);
        await tester.binding.setSurfaceSize(null);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: AudioPage(
            bookId: 'book',
            title: '修复验收听书',
            chapters: [
              for (var i = 1; i <= 3; i++)
                Chapter(itemId: '$i', title: '第$i章', volumeName: '第一卷'),
            ],
            historyStore: ControlledReaderStore(),
            sourceLoader: (id, {toneId}) => Future.value(
              AudioSource(
                itemId: id,
                url: 'https://example.invalid/$id.mp3',
                toneId: toneId ?? '0',
              ),
            ),
            voicesLoader: () async => const [],
            playerFactory: () {
              final player = ControlledNativePlayer()
                ..totalDuration = Duration.zero;
              players.add(player);
              return player;
            },
          ),
        ),
      );
      await _flush(tester);
      final player = players.single;
      expect(player.calls, isNot(contains('seek:15000ms')));
      // 时长晚到（120 秒），此时播放位置仍在片头内 → 补跳兑现。
      player.emitDuration(const Duration(seconds: 120));
      player.emitPosition(const Duration(seconds: 2));
      await _flush(tester);
      expect(player.calls, contains('seek:15000ms'));
    });

    testWidgets('P7 片尾播放态门：暂停拖进片尾区不跳、恢复播放才判', (tester) async {
      SharedPreferences.setMockInitialValues({'audio_skip_outro_book': 20});
      AudioPreferences.instance.resetForTest();
      final probe = _Probe();
      await mount(tester, probe);
      final player = probe.players.single;
      // 暂停态把位置推到片尾区（120 秒总长、片尾 20 秒）：不切章。
      await player.pause();
      player.emitPosition(const Duration(seconds: 101));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(probe.requests, isNot(contains('2')));
      // 恢复播放后位置仍在片尾区：到点切下一章。
      await player.play();
      player.emitPosition(const Duration(seconds: 102));
      await _flush(tester);
      await tester.pump(const Duration(seconds: 5));
      await _flush(tester);
      expect(probe.requests, contains('2'));
    });

    testWidgets('P5 续听优先：续听位置在片头区间内时不被片头跳点覆盖', (tester) async {
      SharedPreferences.setMockInitialValues({'audio_skip_intro_book': 15});
      AudioPreferences.instance.resetForTest();
      final probe = _Probe(
        entry: {
          'kind': 'audio',
          'chapterId': '1',
          'episode': 0,
          'position': 10.0,
        },
      );
      await mount(tester, probe);
      final player = probe.players.single;
      // 续听落点 10 秒（在 15 秒片头区间内）：只 seek 到续听点。
      expect(player.calls, contains('seek:10000ms'));
      expect(player.calls, isNot(contains('seek:15000ms')));
    });
  });

  group('判定防呆（AudioSkipPoints，两链共用）', () {
    test('片尾不小于总时长不判；正常片尾照判', () {
      const points = AudioSkipPoints(outroSeconds: 180);
      // 总长 120 秒、片尾设 180：任何位置都不判（防短章误设跳空）。
      expect(
        points.atOutro(
          const Duration(seconds: 119),
          const Duration(seconds: 120),
        ),
        isFalse,
      );
      expect(
        points.atOutro(
          const Duration(seconds: 1),
          const Duration(seconds: 120),
        ),
        isFalse,
      );
      const normal = AudioSkipPoints(outroSeconds: 20);
      expect(
        normal.atOutro(
          const Duration(seconds: 101),
          const Duration(seconds: 120),
        ),
        isTrue,
      );
      expect(
        normal.atOutro(
          const Duration(seconds: 50),
          const Duration(seconds: 120),
        ),
        isFalse,
      );
      // 片尾恰等于总时长同样不判。
      const equal = AudioSkipPoints(outroSeconds: 120);
      expect(
        equal.atOutro(
          const Duration(seconds: 60),
          const Duration(seconds: 120),
        ),
        isFalse,
      );
    });
  });

  group('站源链 ListenModePage', () {
    final episodes = [
      Chapter(itemId: 'ep1', title: '第一集', volumeName: ''),
      Chapter(itemId: 'ep2', title: '第二集', volumeName: ''),
      Chapter(itemId: 'ep3', title: '第三集', volumeName: ''),
    ];

    Future<List<FakeNativePlayer>> pumpListen(
      WidgetTester tester, {
      Map<String, Object> seed = const {},
      int initialIndex = 0,
      bool zeroDuration = false,
    }) async {
      SharedPreferences.setMockInitialValues({
        'player_playback_rate': 1.0,
        ...seed,
      });
      AudioPreferences.instance.resetForTest();
      // 与真机同尺寸（默认 800×600 测试面下选择面会溢出，非产品问题）。
      await tester.binding.setSurfaceSize(const Size(430, 932));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final created = <FakeNativePlayer>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ListenModePage(
            seriesTitle: '站源听书',
            coverUrl: '',
            episodes: episodes,
            initialIndex: initialIndex,
            skipBookId: 'engine:site1:series1',
            resolveSource: (episode) async => EpisodeSource('u1', 'k1'),
            playerFactory: () {
              final fake = FakeNativePlayer(
                totalDuration: zeroDuration
                    ? Duration.zero
                    : const Duration(seconds: 120),
              )..currentPosition = Duration.zero;
              created.add(fake);
              return fake;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      return created;
    }

    testWidgets('L1 片头：开集自动 seek 到片头跳点', (tester) async {
      final created = await pumpListen(
        tester,
        seed: {'audio_skip_intro_engine:site1:series1': 15},
      );
      expect(created.single.calls, contains('seek:15'));
    });

    testWidgets('L1b 片头补跳：时长晚到后补跳', (tester) async {
      final created = await pumpListen(
        tester,
        seed: {'audio_skip_intro_engine:site1:series1': 15},
        zeroDuration: true,
      );
      final fake = created.single;
      expect(fake.calls, isNot(contains('seek:15')));
      fake.totalDuration = const Duration(seconds: 120);
      fake.durations.add(const Duration(seconds: 120));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('seek:15'));
    });

    testWidgets('L2 片尾：进入片尾区间切下一集', (tester) async {
      final created = await pumpListen(
        tester,
        seed: {'audio_skip_outro_engine:site1:series1': 20},
      );
      // 总时长 120 秒、片尾 20 秒 → 播过 100 秒切下一集。
      created.single.positions.add(const Duration(seconds: 101));
      await tester.pumpAndSettle();
      expect(created.length, 2);
    });

    testWidgets('L3 末集片尾：不切集、暂停停住', (tester) async {
      final created = await pumpListen(
        tester,
        seed: {'audio_skip_outro_engine:site1:series1': 20},
        initialIndex: 2,
      );
      created.single.positions.add(const Duration(seconds: 101));
      await tester.pumpAndSettle();
      expect(created.length, 1);
      expect(created.single.calls, contains('pause'));
    });

    testWidgets('L5 片尾播放态门：暂停拖进片尾区不跳、恢复播放才判', (tester) async {
      final created = await pumpListen(
        tester,
        seed: {'audio_skip_outro_engine:site1:series1': 20},
      );
      final fake = created.single;
      await fake.pause();
      fake.positions.add(const Duration(seconds: 101));
      await tester.pumpAndSettle();
      expect(created.length, 1);
      await fake.play();
      fake.positions.add(const Duration(seconds: 102));
      await tester.pumpAndSettle();
      expect(created.length, 2);
    });

    testWidgets('L4 设置入口：能打开播放设置、选片头秒数并落盘', (tester) async {
      await pumpListen(tester);
      await tester.tap(find.byKey(const ValueKey('listen-settings')));
      await tester.pumpAndSettle();
      final row = find.byKey(const ValueKey('audio_skip_intro'));
      expect(row, findsOneWidget);
      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.text('15 秒'));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt('audio_skip_intro_engine:site1:series1'), 15);
    });
  });
}
