// 名单页分类片整栏摘除（2026-12-02 用户令）回归用例：
// - 名单页顶部「三册全部」开头那整行分类片（MissAV 框架行）
//   整栏不存在（抽查三册全部/中文字幕/无码流出/新作上市）；
// - 名单默认全量出：不按分类筛，四位不同标签的人都在；
// - 查名单永不带分类条件：假库记录每次 listPersons 的
//   categoryNames/categoryBrands，断言恒为空（筛选接线已摘）；
// - 名单页其余功能不变：女优/男优切换、排序菜单、搜索照常。
//
// 独立成文件的原因：actress_test.dart 里名单页渲染用例在整
// 份跑时有既存串扰（基线同文件 4 条既存失败、含两条名单页渲
// 染用例），本文件照 actress_nvku_loadfix_test 的隔离口径自
// 带假库＋缓存清理＋runAsync 真时间轮询，单文件自洽。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_list_page.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_fixtures.dart';

/// 可编程假库：listPersons 按真实语义过滤（性别/搜索词/排
/// 序），并记录每次调用收到的分类条件，供断言恒空。
class _FakeDb implements ActressDatabase {
  // 只编排名单相关成员，其余走 noSuchMethod 响亮失败。
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} 未编排');

  static const roster = [
    ActressPerson(
      localId: 1,
      displayName: '有码女',
      sex: 'female',
      worksCount: 5,
      exactWorks: 5,
      tags: ['有码'],
    ),
    ActressPerson(
      localId: 2,
      displayName: '无码男',
      sex: 'male',
      worksCount: 4,
      exactWorks: 4,
      tags: ['无码'],
    ),
    ActressPerson(
      localId: 3,
      displayName: '欧美女',
      sex: 'female',
      worksCount: 3,
      exactWorks: 3,
      tags: ['欧美'],
    ),
    ActressPerson(
      localId: 4,
      displayName: '无标签者',
      sex: 'female',
      worksCount: 2,
      exactWorks: 2,
    ),
  ];

  /// 历次 listPersons 收到的 (categoryNames, categoryBrands)。
  final categoryArgsSeen = <(List<String>, List<String>)>[];

  @override
  Future<List<ActressPerson>> listPersons({
    required ActressSexFilter sex,
    required ActressSort sort,
    required String query,
    required int offset,
    required int limit,
    String tag = '',
    String category = '',
    String videoTag = '',
    List<String> categoryNames = const [],
    List<String> categoryBrands = const [],
  }) async {
    categoryArgsSeen.add((categoryNames, categoryBrands));
    var rows = roster.where((p) {
      if (sex == ActressSexFilter.female && p.sex != 'female') return false;
      if (sex == ActressSexFilter.male && p.sex != 'male') return false;
      if (query.isNotEmpty && !p.displayName.contains(query)) return false;
      return true;
    }).toList();
    switch (sort) {
      case ActressSort.worksDesc:
        rows.sort((a, b) => b.worksCount.compareTo(a.worksCount));
      case ActressSort.nameAsc:
        rows.sort((a, b) => a.displayName.compareTo(b.displayName));
      case ActressSort.recentDesc:
        rows.sort((a, b) => b.worksCount.compareTo(a.worksCount));
    }
    if (offset >= rows.length) return const [];
    rows = rows.sublist(offset);
    return rows.length > limit ? rows.sublist(0, limit) : rows;
  }

  @override
  Future<int> countPersons({
    required ActressSexFilter sex,
    required String query,
    String tag = '',
    String videoTag = '',
  }) async => 0;

  @override
  Future<List<({String name, int count})>> mainCategoryFacets() async =>
      const [];

  @override
  Future<List<({String brand, int count})>> brandFacets() async => const [];

  @override
  Future<List<ActressPerson>> allPersonsForRanking({
    required ActressSexFilter sex,
  }) async => const [];

  @override
  Future<ActressPerson?> personById(int localId) async => null;

  @override
  Future<ActressSyncOverview> overview() async => const ActressSyncOverview(
    persons: 4,
    personsWithWorks: 4,
    works: 14,
    sources: {},
    lastUpdatedAt: 0,
  );

  @override
  Future<({bool reloaded, String? error})> reloadIfChanged({
    bool force = false,
  }) async => (reloaded: false, error: null);

  @override
  Future<void> close() async {}
}

Future<LocalStore> _makeStore() async {
  SharedPreferences.setMockInitialValues({});
  final store = LocalStore();
  addTearDown(store.dispose);
  return store;
}

/// 真异步沉降：bootstrap 有真文件 IO，FakeAsync 定步 pump 等
/// 不到，在 runAsync 里用真时间轮询到条件成立（照
/// actress_nvku_loadfix_test 的 _settleUntil 口径），并要求连
/// 续多轮稳定，熬过合并段同步的瞬时换表。
Future<void> _until(
  WidgetTester tester,
  bool Function() done, {
  int stableRounds = 3,
  int maxRounds = 80,
}) async {
  await tester.runAsync(() async {
    var stable = 0;
    for (var i = 0; i < maxRounds; i++) {
      if (done()) {
        stable++;
        if (stable >= stableRounds) return;
      } else {
        stable = 0;
      }
      await Future.delayed(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}

void main() {
  setUp(() {
    NvkuEntryCache.clear();
    ActressListPage.listTimeoutOverride = null;
  });

  testWidgets('名单页无分类片整栏、默认全量、查名单不带分类条件', (
    tester,
  ) async {
    final store = await _makeStore();
    final db = _FakeDb();
    await tester.pumpWidget(
      MaterialApp(
        home: ActressListPage(
          repository: FixtureRepository(),
          store: store,
          database: db,
        ),
      ),
    );
    await _until(
      tester,
      () =>
          find.text('有码女').evaluate().isNotEmpty &&
          find.text('无码男').evaluate().isNotEmpty &&
          find.text('欧美女').evaluate().isNotEmpty &&
          find.text('无标签者').evaluate().isNotEmpty,
    );
    // 分类片整栏不存在（抽查行头与三个框架分类）。
    expect(find.text('三册全部'), findsNothing);
    expect(find.text('中文字幕'), findsNothing);
    expect(find.text('无码流出'), findsNothing);
    expect(find.text('新作上市'), findsNothing);
    // 名单默认全量：四人都在。
    expect(find.text('有码女'), findsOneWidget);
    expect(find.text('无码男'), findsOneWidget);
    expect(find.text('欧美女'), findsOneWidget);
    expect(find.text('无标签者'), findsOneWidget);
    // 筛选接线已摘：历次查名单的分类条件恒为空。
    expect(db.categoryArgsSeen, isNotEmpty);
    for (final (names, brands) in db.categoryArgsSeen) {
      expect(names, isEmpty, reason: '名单页查名单不许再带主分类条件');
      expect(brands, isEmpty, reason: '名单页查名单不许再带厂牌条件');
    }

    // 性别切换仍工作。
    await tester.tap(find.byKey(const ValueKey('actress-sex-male')));
    await _until(
      tester,
      () =>
          find.text('无码男').evaluate().isNotEmpty &&
          find.text('有码女').evaluate().isEmpty,
    );
    await tester.pump();
    expect(find.text('无码男'), findsOneWidget);
    expect(find.text('有码女'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('actress-sex-all')));
    await _until(
      tester,
      () =>
          find.text('有码女').evaluate().isNotEmpty &&
          find.text('无码男').evaluate().isNotEmpty,
    );
    expect(find.text('有码女'), findsOneWidget);

    // 排序切换仍工作：切「按名字」后名单照常出。
    await tester.tap(find.byKey(const ValueKey('actress-sort-menu')));
    await _until(tester, () => find.text('按名字').evaluate().isNotEmpty);
    await tester.tap(find.text('按名字'));
    await _until(
      tester,
      () =>
          find.text('有码女').evaluate().isNotEmpty &&
          find.text('无标签者').evaluate().isNotEmpty,
    );
    expect(find.text('有码女'), findsOneWidget);
    expect(find.text('无标签者'), findsOneWidget);

    // 搜索仍工作。
    await tester.enterText(
      find.byKey(const ValueKey('actress-search')),
      '欧美',
    );
    await _until(
      tester,
      () =>
          find.text('欧美女').evaluate().isNotEmpty &&
          find.text('有码女').evaluate().isEmpty,
    );
    await tester.pump();
    expect(find.text('欧美女'), findsOneWidget);
    expect(find.text('有码女'), findsNothing);
    // 全程分类条件恒空（切换/排序/搜索后复核）。
    for (final (names, brands) in db.categoryArgsSeen) {
      expect(names, isEmpty);
      expect(brands, isEmpty);
    }
  });
}
