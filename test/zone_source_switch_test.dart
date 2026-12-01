import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/drama_site_play.dart';
import 'package:fqapp/services/midnight_gate.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 2026-12-01 用户定版「源按区域区分＋空区不弹列表」的决策级测试：
/// - 首页头像切站归属：只有影视/短剧两区挂点按，其余区不弹别区站表；
/// - 切站弹窗守卫：站表为空/只有当前站 → 不可切（不弹）；
/// - 四区过滤：影视站表、短剧站表、换源候选在多区混合数据下
///   各自只含本区源（归属只看 contentType/zone 数据字段）。

SiteGridEntry _grid(String id) => (
  id: id,
  name: id,
  zone: SiteGridZone.import,
  group: SiteGridGroup.video,
);

SourceEntry _entry(
  String id,
  String name,
  SourceKind kind,
  String contentType, {
  Map<String, dynamic> extra = const {},
}) {
  return SourceEntry(
    id: id,
    name: name,
    kind: kind,
    extra: {'contentType': contentType, ...extra},
  );
}

void main() {
  group('切站弹窗守卫 hasSwitchableSiteGridEntry', () {
    test('站表为空：不可切（当前站有无都不弹）', () {
      expect(hasSwitchableSiteGridEntry(const [], 'a'), isFalse);
      expect(hasSwitchableSiteGridEntry(const [], null), isFalse);
    });

    test('只有当前站一个：不可切', () {
      expect(hasSwitchableSiteGridEntry([_grid('a')], 'a'), isFalse);
    });

    test('当前站之外还有别的站：可切', () {
      expect(
        hasSwitchableSiteGridEntry([_grid('a'), _grid('b')], 'a'),
        isTrue,
      );
    });

    test('当前站不在表里（野 id）：表里有站即可切', () {
      expect(hasSwitchableSiteGridEntry([_grid('b')], 'a'), isTrue);
      expect(hasSwitchableSiteGridEntry([_grid('b')], null), isTrue);
    });
  });

  group('首页头像切站归属 homeAvatarHasSiteSwitch', () {
    test('只有影视/短剧两区挂点按', () {
      expect(homeAvatarHasSiteSwitch('影视'), isTrue);
      expect(homeAvatarHasSiteSwitch('短剧'), isTrue);
    });

    test('其余区不挂点按（不许弹短剧站表）', () {
      for (final label in ['推荐', '小说', '漫剧', '漫画', '听书', '网盘']) {
        expect(homeAvatarHasSiteSwitch(label), isFalse, reason: label);
      }
      expect(homeAvatarHasSiteSwitch(null), isFalse);
      expect(homeAvatarHasSiteSwitch(''), isFalse);
    });
  });

  group('影视站表：多区混合数据只出影视源', () {
    final entries = <SourceEntry>[
      _entry('film1', '影视一站', SourceKind.pyImport, 'video'),
      _entry('mixfilm', '综合影视站', SourceKind.jarImport, 'mixed'),
      _entry(
        'apk_film',
        '插件影视站',
        SourceKind.pyImport,
        'video',
        extra: {'zone': 'video', 'apkPluginManaged': true},
      ),
      // 短剧站（名带短剧）：contentType 是 video 也要被短剧判据摘掉。
      _entry('drama1', '天天短剧', SourceKind.pyImport, 'video'),
      _entry('novel1', '小说站', SourceKind.pyImport, 'novel'),
      _entry('audio1', '听书站', SourceKind.pyImport, 'audio'),
      _entry(
        'apk_audio1',
        '听书插件站',
        SourceKind.pyImport,
        'audio',
        extra: {'zone': 'audio', 'apkPluginManaged': true},
      ),
      _entry('comic1', '漫画站', SourceKind.legadoImport, 'comic'),
    ];

    test('videoZoneSiteEntries 只含影视（含 mixed 与视频插件行）', () {
      final ids = [
        for (final e in videoZoneSiteEntries(
          entries,
          isBuiltinEnabled: (_) => true,
        ))
          e.id,
      ];
      expect(ids, containsAll(['film1', 'mixfilm', 'apk_film']));
      for (final other in [
        'drama1',
        'novel1',
        'audio1',
        'apk_audio1',
        'comic1',
      ]) {
        expect(ids, isNot(contains(other)), reason: other);
      }
    });
  });

  group('换源候选：四区各只出本区源', () {
    final entries = <SourceEntry>[
      _entry('n1', '小说源一', SourceKind.pyImport, 'novel'),
      _entry('a1', '听书源一', SourceKind.pyImport, 'audio'),
      _entry('c1', '漫画源一', SourceKind.pyImport, 'comic'),
      _entry('v1', '影视源一', SourceKind.pyImport, 'video'),
      _entry('m1', '综合源一', SourceKind.pyImport, 'mixed'),
    ];

    List<String> idsFor(Set<ContentType> types) => [
      for (final e in engineSwitchCandidates(entries, types: types)) e.id,
    ];

    test('小说换源：只有小说＋综合', () {
      expect(
        idsFor({ContentType.novel, ContentType.mixed}),
        ['n1', 'm1'],
      );
    });

    test('听书换源：只有听书＋综合', () {
      expect(
        idsFor({ContentType.audio, ContentType.mixed}),
        ['a1', 'm1'],
      );
    });

    test('漫画换源：只有漫画＋综合', () {
      expect(
        idsFor({ContentType.comic, ContentType.mixed}),
        ['c1', 'm1'],
      );
    });

    test('不带综合时严格单区：小说只出小说、听书只出听书', () {
      expect(idsFor({ContentType.novel}), ['n1']);
      expect(idsFor({ContentType.audio}), ['a1']);
      expect(idsFor({ContentType.video}), ['v1']);
    });
  });

  group('短剧站表：多区混合数据只出短剧源', () {
    setUpAll(() async {
      SourceRegistry.instance.debugResetForTest();
      SharedPreferences.setMockInitialValues({
        'juhe_custom_sources': jsonEncode([
          _entry(
            'userfilm',
            '用户影视站',
            SourceKind.pyImport,
            'video',
          ).toJson(),
          _entry(
            'userdrama',
            '用户短剧站',
            SourceKind.pyImport,
            'video',
          ).toJson(),
          _entry(
            'usernovel',
            '用户小说站',
            SourceKind.pyImport,
            'novel',
          ).toJson(),
          _entry(
            'useraudio',
            '用户听书站',
            SourceKind.pyImport,
            'audio',
          ).toJson(),
        ]),
      });
      await SourceRegistry.instance.load();
    });

    test('visibleShortDramaSites 只含短剧站', () {
      final ids = [
        for (final site in SourceRegistry.instance.visibleShortDramaSites(
          types: {ContentType.video, ContentType.mixed},
        ))
          site.id,
      ];
      expect(ids, contains('userdrama'));
      for (final other in ['userfilm', 'usernovel', 'useraudio']) {
        expect(ids, isNot(contains(other)), reason: other);
      }
    });
  });

  group('换源弹窗：空区不弹、有源照常弹', () {
    // 登记表 load 内部有真实 IO 对账，必须在 runAsync 里做，
    // 不能在 testWidgets 的假时钟区里直接 await（会死锁）。
    Future<void> seedRegistry(
      WidgetTester tester,
      Map<String, Object> values,
    ) async {
      await tester.runAsync(() async {
        SourceRegistry.instance.debugResetForTest();
        SharedPreferences.setMockInitialValues(values);
        await SourceRegistry.instance.load();
        await MidnightGate.ensureLoaded();
      });
    }

    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext hostContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              hostContext = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      return hostContext;
    }

    // 2026-12-02 新定版改写：小说/漫画/听书三区的核心内置源
    // 恒在可切换名单（zoneSwitchCandidates），这三区永不为空
    // 区、「登记表为空就不弹」对它们不再成立（组表级实证见
    // zone_switch_candidates_test）。「空区不弹」守卫只对没有
    // 内置源的类型成立——下面两例改用视频类型（核心阅读站
    // 里没有视频站）验证守卫本身不串区、不误弹。
    testWidgets('登记表为空＋该类型无内置源：点换源不弹窗、无占位字', (
      tester,
    ) async {
      await seedRegistry(tester, {});
      final context = await pumpHost(tester);

      unawaited(
        showEngineSourceSwitch(
          context,
          title: '某个视频',
          currentIndex: 0,
          currentSiteId: '',
          types: {ContentType.video},
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('没有其他可换源的导入站'), findsNothing);
    });

    testWidgets('只有别区的源：无内置源的类型换源照样不弹（不许串区）', (
      tester,
    ) async {
      await seedRegistry(tester, {
        'juhe_custom_sources': jsonEncode([
          _entry(
            'onlyaudio',
            '只有听书源',
            SourceKind.pyImport,
            'audio',
          ).toJson(),
        ]),
      });
      final context = await pumpHost(tester);

      unawaited(
        showEngineSourceSwitch(
          context,
          title: '某个视频',
          currentIndex: 0,
          currentSiteId: '',
          types: {ContentType.video},
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('本区有其他源：照常弹窗（守卫不误伤）', (tester) async {
      await seedRegistry(tester, {
        'juhe_custom_sources': jsonEncode([
          // 不带 path：clientFor 立即回 null，弹窗照常出、
          // 列表落「没搜到同名内容」，不触发真实 IO。
          _entry('novelx', '小说源X', SourceKind.pyImport, 'novel').toJson(),
        ]),
      });
      final context = await pumpHost(tester);

      final shown = showEngineSourceSwitch(
        context,
        title: '某本书',
        currentIndex: 0,
        currentSiteId: '',
        types: {ContentType.novel, ContentType.mixed},
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.text('换源'), findsOneWidget);

      // 关弹窗收尾：点遮罩关闭，函数应正常返回。
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(AlertDialog), findsNothing);
      await shown;
    });
  });
}
