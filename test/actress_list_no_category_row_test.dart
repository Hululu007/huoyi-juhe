// 名单页分类片行摘除验收（2026-12-02 用户令）：
// 女优库名单页以「三册全部」开头的那整排分类片（三册全部/
// 中文字幕/最近更新/新作上市/无码流出/…）整栏删除，名单
// 默认全量、不再按分类筛。本文件钉住：
// ①分类片整栏不在（框架分类名一个都不出）；
// ②名单默认全量：作品分属不同主分类的人都在名单里，
//   查询不带分类条件；
// ③其余入口行为不变：性别切换（全部/女优/男优）与排序
//   入口照常在、照常生效。
// 分类作品页本身不动（演员库首页/详情页直达），不在本
// 文件范围。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_list_page.dart';
import 'package:fqapp/actress/actress_models.dart';

import 'actress_fixtures.dart';

Future<MemoryActressDatabase> _seedDb() async {
  final db = MemoryActressDatabase();
  Future<void> seed(String name, String sex, String category) async {
    final person = await db.upsertRosterPerson(
      RosterPerson(
        source: ActressRosterSourceId.chaoliu,
        sourceId: 'id-$name',
        name: name,
        sex: sex,
      ),
    );
    await db.upsertWorks(person!.localId, [
      RosterFilm(code: 'TST-$name', title: '$name 的作品', category: category),
    ]);
  }

  // 三个人的作品分属三个不同主分类：分类片在时点不同片只
  // 出各自的人，摘除后必须三人全出（默认全量、不带过滤）。
  await seed('中字女', 'female', '中文字幕');
  await seed('无码女', 'female', '无码流出');
  await seed('新作男', 'male', '新作上市');
  return db;
}

Future<void> _pumpList(WidgetTester tester, MemoryActressDatabase db) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: ActressListPage(
        repository: FixtureRepository(),
        store: LocalStore(),
        database: db,
      ),
    ),
  );
  // 合并段是异步网络口径，测试里不 settle，定步把本地名单
  // 那几轮查询跑完即可（与 actress_list_bg_test 同口径）。
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('名单页无分类片行：框架分类名一个都不出', (tester) async {
    final db = await _seedDb();
    await _pumpList(tester, db);
    for (final label in [
      '三册全部',
      '中文字幕',
      '新作上市',
      '无码流出',
      '类型',
      '发行商',
      '女优一览',
    ]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    // 分类未就绪空态（随分类片一并摘除）也不许再出现。
    expect(find.byKey(const ValueKey('actress-list-facets-retry')), findsNothing);
    expect(find.text('这个分类的名单还在准备中'), findsNothing);
  });

  testWidgets('名单默认全量：不同主分类的人都在', (tester) async {
    final db = await _seedDb();
    await _pumpList(tester, db);
    expect(find.text('中字女'), findsOneWidget);
    expect(find.text('无码女'), findsOneWidget);
    expect(find.text('新作男'), findsOneWidget);
  });

  testWidgets('其余入口不变：性别切换与排序入口照常生效', (tester) async {
    final db = await _seedDb();
    await _pumpList(tester, db);
    expect(find.byKey(const ValueKey('actress-sort-menu')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('actress-sex-male')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('新作男'), findsOneWidget);
    expect(find.text('中字女'), findsNothing);
    expect(find.text('无码女'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('actress-sex-all')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.text('中字女'), findsOneWidget);
    expect(find.text('无码女'), findsOneWidget);
    expect(find.text('新作男'), findsOneWidget);
  });
}
