import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/audio_page.dart';
import 'package:fqapp/services/audio_page_theme.dart';
import 'package:fqapp/services/audio_preferences.dart';
import 'package:fqapp/widgets/audio/audio_sections.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

// 听书换源钮（2026-12-03 漫画批同病延伸）：官方宇宙 AudioPage 顶栏
// 此前没有换源参数与按钮，详情页两处构造均无入口。本批给 AudioPage
// 加 onSwitchSource、顶栏（AudioTopBar）加「换源」钮，与站源链
// ListenModePage 同款：传入回调时出现、点后回调当前节目下标；
// 不传时不显示。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    AudioPreferences.instance.resetForTest();
    // 切后台时控制器会查悬浮窗权限（NativePlayer.canDrawOverlays）：
    // 测试里没人回包会挂一个 10 秒 FakeTimer，mock 成直接回 null。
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

  testWidgets('顶栏换源钮出现且点按回调', (tester) async {
    var called = false;
    await tester.pumpWidget(
      MaterialApp(
        home: AudioPageThemeScope(
          theme: AudioPageTheme.fallback,
          child: Scaffold(
            body: AudioTopBar(
              onCollapse: () {},
              onMore: () {},
              onSwitchSource: () => called = true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('换源'), findsOneWidget);
    expect(find.byTooltip('更多'), findsOneWidget);
    await tester.tap(find.byTooltip('换源'));
    await tester.pump();
    expect(called, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('顶栏不传回调时不显示换源钮', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AudioPageThemeScope(
          theme: AudioPageTheme.fallback,
          child: Scaffold(
            body: AudioTopBar(onCollapse: () {}, onMore: () {}),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('换源'), findsNothing);
    expect(find.byTooltip('更多'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('听书页传入回调时顶栏换源钮回调当前节目下标', (tester) async {
    var calledWith = -1;
    final session = _Session(
      startIndex: 1,
      onSwitchSource: (index) => calledWith = index,
    );
    await _mount(tester, session);
    expect(find.byTooltip('换源'), findsOneWidget);
    await tester.tap(find.byTooltip('换源'));
    await tester.pump();
    expect(calledWith, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('听书页不传回调时不显示换源钮', (tester) async {
    final session = _Session();
    await _mount(tester, session);
    expect(find.byTooltip('换源'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

AudioSource _source(String id, String? toneId) => AudioSource(
  itemId: id,
  url: 'https://example.invalid/$id-${toneId ?? '0'}.mp3',
  toneId: toneId ?? '0',
);

Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> _mount(WidgetTester tester, _Session session) async {
  await tester.binding.setSurfaceSize(const Size(430, 932));
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await _flush(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.binding.setSurfaceSize(null);
  });
  await tester.pumpWidget(session.app());
  await _flush(tester);
}

class _Session {
  final int startIndex;
  final void Function(int index)? onSwitchSource;
  final ControlledReaderStore store = ControlledReaderStore();
  final players = <ControlledNativePlayer>[];

  _Session({this.startIndex = 0, this.onSwitchSource});

  Widget app() => MaterialApp(
    home: AudioPage(
      bookId: 'book',
      title: '测试听书',
      chapters: [
        for (var index = 1; index <= 3; index++)
          Chapter(itemId: '$index', title: '第$index章', volumeName: '第一卷'),
      ],
      startIndex: startIndex,
      historyStore: store,
      sourceLoader: (id, {toneId}) async => _source(id, toneId),
      voicesLoader: () async => const [],
      playerFactory: () {
        final player = ControlledNativePlayer();
        players.add(player);
        return player;
      },
      onSwitchSource: onSwitchSource,
    ),
  );
}
