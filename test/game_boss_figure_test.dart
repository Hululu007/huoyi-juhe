// Boss 人头怪身部件测试：怪身组至少四款（蚁/蛇/兽/蛛）、
// 每款底图各异；渲染时人头图 = 绑定者形象图、名牌 = 绑定
// 者登记名（图是谁、名是谁、爆谁三者一致）；素人绑定走
// 本人作品影片图当人头。
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/actress_drop_service.dart';
import 'package:fqapp/widgets/game_boss_figure.dart';

import 'actress_fixtures.dart';

class _StubRandom implements math.Random {
  _StubRandom({this.intValue = 0});

  final int intValue;

  @override
  double nextDouble() => 0.999;

  @override
  int nextInt(int max) => max <= 0 ? 0 : intValue % max;

  @override
  bool nextBool() => false;
}

class _FakePoolSource implements ActressDropPoolSource {
  _FakePoolSource(this.pool);

  final List<ActressDropEntry>? pool;

  @override
  Future<List<ActressDropEntry>?> loadPool() async => pool;
}

late Uint8List _redPng;
late Uint8List _bluePng;

/// 掉落服务初始化要读 SharedPreferences（真异步），部件里的
/// 网络图/底图加载也是真异步——在 widget 测试的 FakeAsync 区
/// 里直接 await 会挂住（仓内 2026-11-18 课）。统一走
/// runAsync 真时间初始化 + 轮询 pump 等图落定。
Future<void> _pumpFigure(
  WidgetTester tester,
  ActressDropService service,
) async {
  await tester.runAsync(() async {
    await service.ensureInitialized();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: GameBossFigure(width: 200, service: service)),
    ),
  );
  await tester.runAsync(() async {
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 50));
    }
  });
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    _redPng = await fakeComicPagePng(Colors.red);
    _bluePng = await fakeComicPagePng(Colors.blue);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  tearDown(() {
    HttpOverrides.global = null;
  });

  test('怪身组：至少四款、含蛇/兽/蛛、底图互不相同', () {
    expect(gameBossBodies.length, greaterThanOrEqualTo(4));
    final ids = gameBossBodies.map((b) => b.id).toSet();
    expect(ids, containsAll(['ant', 'snake', 'beast', 'spider']));
    final assets = gameBossBodies.map((b) => b.asset).toSet();
    expect(assets.length, gameBossBodies.length);
    expect(
      ActressDropService.bossBodyVariants,
      gameBossBodies.length,
      reason: '服务出的配身序号范围必须与怪身表对齐',
    );
  });

  test('名牌纯函数：绑定者登记名、无绑定回空', () {
    const entry = ActressDropEntry(name: '演员甲');
    expect(gameBossDisplayName(entry), '演员甲');
    expect(gameBossDisplayName(null), '');
  });

  testWidgets('渲染：人头图与名牌都对位绑定者（真头像路）', (tester) async {
    const avatarUrl = 'https://x.test/boss-a.jpg';
    HttpOverrides.global = FakeNetworkImageOverrides({
      avatarUrl: _redPng,
    });
    final service = ActressDropService.forTest(
      source: _FakePoolSource(const [
        ActressDropEntry(
          name: '绑定的甲',
          avatar: avatarUrl,
          sex: 'female',
          workCount: 3,
        ),
      ]),
      random: _StubRandom(intValue: 1),
    );
    await _pumpFigure(tester, service);
    expect(service.bossBinding?.name, '绑定的甲');

    // 怪身底图 = 配身序号对应的那款（替身随机定在 1 = 蛇身）。
    final body = gameBossBodyAt(1);
    final assetImages = tester
        .widgetList<Image>(find.byType(Image))
        .where(
          (img) => img.image is AssetImage &&
              (img.image as AssetImage).assetName == body.asset,
        );
    expect(assetImages, hasLength(1));
    // 人头图 = 绑定者本人头像。
    final headImages = tester
        .widgetList<Image>(find.byType(Image))
        .where(
          (img) => img.image is NetworkImage &&
              (img.image as NetworkImage).url == avatarUrl,
        );
    expect(headImages, hasLength(1));
    // 名牌 = 绑定者登记名。
    expect(find.text('绑定的甲'), findsOneWidget);
  });

  testWidgets('渲染：素人绑定走本人作品影片图当人头', (tester) async {
    const workUrl = 'https://x.test/boss-work.jpg';
    HttpOverrides.global = FakeNetworkImageOverrides({
      workUrl: _bluePng,
    });
    final service = ActressDropService.forTest(
      source: _FakePoolSource(const [
        ActressDropEntry(
          name: '素人乙',
          sex: 'female',
          workCount: 2,
          workImages: [workUrl],
        ),
      ]),
      random: _StubRandom(intValue: 2),
    );
    await _pumpFigure(tester, service);
    expect(service.bossBinding?.name, '素人乙');
    expect(service.bossHeadImage?.kind, ActressDropImageKind.workImage);

    final headImages = tester
        .widgetList<Image>(find.byType(Image))
        .where(
          (img) => img.image is NetworkImage &&
              (img.image as NetworkImage).url == workUrl,
        );
    expect(headImages, hasLength(1));
    expect(find.text('素人乙'), findsOneWidget);
    // 配身序号 2 = 兽身底图在场。
    final bodyImages = tester
        .widgetList<Image>(find.byType(Image))
        .where(
          (img) => img.image is AssetImage &&
              (img.image as AssetImage).assetName ==
                  gameBossBodyAt(2).asset,
        );
    expect(bodyImages, hasLength(1));
  });

  testWidgets('无绑定（池未导入）：只剩怪身、无名牌不崩', (tester) async {
    final service = ActressDropService.forTest(
      source: _FakePoolSource(null),
      random: _StubRandom(),
    );
    await _pumpFigure(tester, service);
    expect(find.byType(GameBossFigure), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
