// 女优 tab 第二排分类行（2026-11-29 MissAV 合并批改版）：
// - 第二排只出 MissAV 分类框架（全部 + 34 项原序），原
//   ActressTagFilter 固定枚举行（三册全部/有码/…/其他）与
//   独立「标签」行均按用户令撤除；ActressTagFilter 枚举本
//   身保留在 models 里（历史口径），页面不再用它。
// - 点内容分类按映射集合筛人：映射命中的分类只留有该类
//   作品的人；映射为空的分类如实空名单，不拿未过滤名单
//   冒充；非作品分类（女优一览/排行/热门）不筛人。
// - 男优：性别筛选接线不变；男优头像走 ActressAvatar +
//   库里 avatarUrl，有就显示照片。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_list_page.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_widgets.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_fixtures.dart';

Future<LocalStore> _makeStore() async {
  SharedPreferences.setMockInitialValues({});
  final store = LocalStore();
  addTearDown(store.dispose);
  return store;
}

/// 首屏 _bootstrap 里有真异步文件 IO（绑目录/读库选择/叠加断点），
/// FakeAsync 里定步 pump 永远等不到它完成（见 AGENTS.md 2026-11-18
/// 条：testWidgets 里 async dart:io 会挂住）；必须在 runAsync 里
/// 用真时间轮询、块内 pump。点胶囊后的重载是纯内存库查询，假
/// 时间 pump 就够，见 _waitFor。顶栏有输入框（光标动画一直动），
/// 不能用 pumpAndSettle。
Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 30; i++) {
      await Future.delayed(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}

/// 首屏链路（_bootstrap → 概览 → 列表）要跑好几轮异步查询，定步
/// 20 次有时不够：在上限内一直 pump 到目标出现为止。
Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// _waitFor 的反向：一直 pump 到目标消失为止。点“男优”后不能等
/// 男优出现（首屏全部里他本来就在），要等女演员卡片被新列表换掉。
Future<void> _waitForGone(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 60; i++) {
    if (finder.evaluate().isEmpty) return;
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  group('ActressTagFilter 枚举（已退役出页面，口径留痕）', () {
    test('顺序：全部/有码/无码/欧美/国产/4K/动漫/三级/其他', () {
      expect(
        ActressTagFilter.values.map((f) => f.label).toList(),
        ['三册全部', '有码', '无码', '欧美', '国产', '4K', '动漫', '三级', '其他'],
      );
    });

    test('tagValue 与数据库主分类名一致', () {
      expect(ActressTagFilter.domestic.tagValue, '国产');
      expect(ActressTagFilter.fourK.tagValue, '4K');
      expect(ActressTagFilter.anime.tagValue, '动漫');
      expect(ActressTagFilter.sanji.tagValue, '三级');
      expect(ActressTagFilter.other.tagValue, '其他');
      expect(ActressTagFilter.all.tagValue, '');
    });
  });

  group('女优 tab 框架分类行', () {
    late MemoryActressDatabase db;
    late LocalStore store;

    setUp(() async {
      db = MemoryActressDatabase();
      store = await _makeStore();
    });

    Future<ActressPerson> seedPerson(
      String name, {
      String sex = 'female',
      int works = 0,
      String avatarUrl = '',
      List<RosterFilm> films = const [],
    }) async {
      final person = (await db.upsertRosterPerson(
        RosterPerson(
          source: ActressRosterSourceId.chaoliu,
          sourceId: 'id-$name',
          name: name,
          sex: sex,
          avatarUrl: avatarUrl,
          worksHint: works,
        ),
      ))!;
      final rows = films.isNotEmpty
          ? films
          : [
              for (var i = 0; i < works; i++) RosterFilm(code: 'TST-${i + 1}'),
            ];
      if (rows.isNotEmpty) {
        await db.upsertWorks(
          person.localId,
          rows,
          site: ActressRosterSourceId.chaoliu.name,
        );
      }
      return (await db.personById(person.localId))!;
    }

    Future<void> pumpPage(WidgetTester tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ActressListPage(
            repository: FixtureRepository(),
            store: store,
            database: db,
          ),
        ),
      );
      await _settle(tester);
    }

    testWidgets('框架行在位：全部+MissAV 分类，旧三册行与标签行已删', (tester) async {
      await seedPerson('甲女', works: 3);
      await pumpPage(tester);
      await _waitFor(tester, find.text('甲女'));
      // 框架抽查（横滑行内胶囊都在树里）。「全部」文本在
      // 本页有三处（性别行/站源行/框架行），按 key 认框架
      // 的那一枚，其余按文本抽查。
      expect(
        find.byKey(const ValueKey('actress-missav-category-all')),
        findsOneWidget,
      );
      for (final label in ['中文字幕', '无码流出', 'FC2', '麻豆传媒']) {
        expect(find.text(label), findsOneWidget, reason: '框架行缺 $label');
      }
      expect(
        find.byKey(const ValueKey('actress-missav-category-missav:fc2')),
        findsOneWidget,
      );
      // 旧行撤除：三册全部胶囊、标签入口都不在。
      expect(find.text('三册全部'), findsNothing);
      expect(find.byKey(const ValueKey('actress-tag-open')), findsNothing);
      expect(find.text('甲女'), findsOneWidget);
    });

    testWidgets('点无码流出只留有无码作品的人；点中文字幕（映射空）如实空；点全部恢复',
        (tester) async {
      await seedPerson(
        '无码女',
        films: const [RosterFilm(code: 'IPX-707', category: '无码')],
      );
      await seedPerson(
        '有码女',
        films: const [RosterFilm(code: 'SSIS-001', category: '有码')],
      );
      await pumpPage(tester);
      await _waitFor(tester, find.text('无码女'));
      await tester.tap(find.text('无码流出'));
      await _waitForGone(tester, find.text('有码女'));
      expect(find.text('无码女'), findsOneWidget);
      expect(find.text('有码女'), findsNothing);
      await tester.tap(find.text('中文字幕'));
      await _waitFor(tester, find.text('暂无人物'));
      expect(find.text('暂无人物'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('actress-missav-category-all')),
      );
      await _waitFor(tester, find.text('有码女'));
      expect(find.text('无码女'), findsOneWidget);
      expect(find.text('有码女'), findsOneWidget);
    });

    testWidgets('点男优只留男优，头像走库里的 avatarUrl', (tester) async {
      const maleAvatar =
          'https://c0.jdbstatic.com/avatars/mm/MmXaX.jpg';
      await seedPerson(
        '黒田悠斗',
        sex: 'male',
        works: 5,
        avatarUrl: maleAvatar,
      );
      await seedPerson('女演员甲', works: 30);
      await pumpPage(tester);
      await tester.tap(find.text('男优'));
      await _waitForGone(tester, find.text('女演员甲'));
      expect(find.text('黒田悠斗'), findsOneWidget);
      expect(find.text('女演员甲'), findsNothing);
      // 卡片里有一张 Image，用的就是库里的头像地址（测试环境没网，
      // 图本身加载失败会回落占位，但 Image 节点必须带着这个地址）。
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is Image &&
              w.image is NetworkImage &&
              (w.image as NetworkImage).url == maleAvatar,
        ),
        findsOneWidget,
      );
    });

    testWidgets('无头像时回落名字首字圆圈', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: ActressAvatar(avatarUrl: '', name: '黒田悠斗'),
          ),
        ),
      );
      expect(find.text('黒'), findsOneWidget);
    });
  });
}
