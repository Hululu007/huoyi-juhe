import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/widgets/home/home_hero.dart';
import 'package:fqapp/widgets/home/home_tab_bar.dart';

/// 首页顶部「影视」tab：短剧与漫剧之间多一个影视 tab，点进去左上角
/// 切换器改切影视站（走影视区站表，含午夜区站，按修为分档过滤），
/// 内容是该站的目录网格，点卡片进现有影视详情页。
void main() {
  /// 一个内置导入影视站（py，builtin），进影视区统一站表；没有真实
  /// 客户端（path 为空），网格应报「该站源当前不可用」，不触网。
  void seedFilmSite() {
    SharedPreferences.setMockInitialValues({
      'juhe_custom_sources': jsonEncode([
        {
          'id': 'seed_testfilm',
          'name': '测试影视',
          'kind': 'pyImport',
          'address': 'testfilm.py',
          'detail': '测试',
          'enabled': true,
          'extra': {'builtin': true, 'contentType': 'video'},
        },
        {
          // 第二站：源分区定版（2026-12-01）下可切换站只有
          // 当前一个时点头像不弹切换器（只做回落校正），要验
          // 「点开切换器」必须至少两站（段5 收口补）。
          'id': 'seed_testfilm2',
          'name': '测试影视二',
          'kind': 'pyImport',
          'address': 'testfilm2.py',
          'detail': '测试',
          'enabled': true,
          'extra': {'builtin': true, 'contentType': 'video'},
        },
      ]),
      'video_zone_site_id': 'seed_testfilm',
    });
  }

  setUp(seedFilmSite);

  HomeNotifier testNotifier() => HomeNotifier(
    usesLocalTabs: true,
    homepageLoader:
        ({
          int tabType = 2,
          int offset = 0,
          String? sessionId,
        }) async => HomepagePage(
          items: const [],
          nextOffset: null,
          sessionId: null,
        ),
    searchLoader: (query, {int page = 1}) async => const [],
  );

  test('顶栏顺序：影视在短剧与漫剧之间', () {
    final labels = [for (final c in homeCategories) c.label];
    // 断言随现行顶栏定版对齐（段5 收口）：网盘档（底自带）与
    // 短篇档（R21，听书后、网盘前）入表后共九格，影视仍在
    // 短剧与漫剧之间——本断言的原意不变。
    expect(labels, [
      '推荐',
      '小说',
      '短剧',
      '影视',
      '漫剧',
      '漫画',
      '听书',
      '短篇',
      '网盘',
    ]);
    expect(
      labels.indexOf('影视'),
      labels.indexOf('短剧') + 1,
    );
    expect(
      labels.indexOf('影视'),
      labels.indexOf('漫剧') - 1,
    );
  });

  test('本地 tab 表：影视在下标 3，与顶栏一一对应', () {
    expect(HomeNotifier.tabs.indexOf('影视'), 3);
    expect(HomeNotifier.tabs.indexOf('短剧'), 2);
    expect(HomeNotifier.tabs.indexOf('漫剧'), 4);
    expect(HomeNotifier.tabs.indexOf('漫画'), 5);
    expect(HomeNotifier.tabs.indexOf('听书'), 6);
  });

  test('影视 tab 的身份：video 种类、无书城流（站驱动）', () {
    final container = ProviderContainer(
      overrides: [homeProvider.overrideWith(testNotifier)],
    );
    addTearDown(container.dispose);
    final notifier = container.read(homeProvider.notifier);
    final identity = notifier.identityOf(HomeNotifier.tabs.indexOf('影视'));
    expect(identity.name, '影视');
    expect(identity.kind, 'video');
    // 没有对应的书城流：内容不走 provider 的推荐流，走站目录网格。
    expect(identity.tabType, isNull);
  });

  testWidgets('点影视 tab：品牌行副标题切成影视站，点头像弹出影视站切换器', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 850));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [homeProvider.overrideWith(testNotifier)],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();
    final filmTab = find.byKey(const ValueKey('home_category_3'));
    await tester.ensureVisible(filmTab);
    await tester.pumpAndSettle();
    await tester.tap(filmTab);
    await tester.pumpAndSettle();
    // 副标题显示当前影视站名（不是短剧站名）；站点入口已并入头像，
    // 搜索行左端的药丸随搜索行一起删了。限定在 HomeHero 内，避免与
    // 影视区内容里同名站名重名。
    expect(
      find.descendant(
        of: find.byType(HomeHero),
        matching: find.text('测试影视'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    // 点头像弹出影视站切换器（站表来自影视区统一表）。
    // 切换器现行形态是 XP「站点库」宫格弹窗（底定版）：断言
    // 随之对齐——弹窗本体（固定 key）＋标题「站点库」，旧断言
    // 找的「切换站点」如今只是头像的 Tooltip 文案、不是文本
    // 控件（段5 收口时实证，基线 3063ae5 同败、属存量过期）。
    await tester.tap(find.byKey(const Key('home_brand_avatar')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
    expect(find.text('站点库'), findsOneWidget);
    expect(find.text('测试影视'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
