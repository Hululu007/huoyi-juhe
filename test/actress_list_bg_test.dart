// 名单页「白底白字」修复验收（2026-12-02 真机实报）：
// v2026.12.3 名单页在浅色主题下整片浅底 + AvStyle 白字，
// 演员名 / 作品数 / 未选分类全看不见。根因：名单页内层
// Scaffold 没设底色、默认吃主题 scaffoldBackgroundColor
// （浅色 #EAF2F8），整片盖住宿主女优库页的渐变底；分类
// 作品页同病（无底色 + AvStyle 次字直落浅面）。本批钉住：
// ①名单页 Scaffold 恒透明：独立打开时自铺 MoyiPageBack-
//   ground 同款渐变、内嵌时不自铺（透出宿主那层、与页顶
//   同底）；排序钮文字走 AvStyle 深底口径、不再是主题墨色。
// ②分类作品页 Scaffold / AppBar 恒 AvStyle.bg。
// ③色值钉子：AvStyle.bg 与渐变同源；主要文字色（正文 /
//   次档 / 次字 / 强调）在渐变各档与 AvStyle.bg 上对比达标。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_av_style.dart';
import 'package:fqapp/actress/actress_category_works_page.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_list_page.dart';
import 'package:fqapp/actress/missav_categories.dart';
import 'package:fqapp/widgets/series_detail/moyi_detail_theme.dart';

import 'actress_fixtures.dart';

/// 文字色（可带 alpha）压在底色上的实际对比度：先按 alpha
/// 混合成实色，再算相对亮度比。
double _contrastOn(Color fg, Color bg) {
  final blended = Color.alphaBlend(fg, bg);
  final l1 = blended.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('色值与对比度（纯单测）', () {
    test('AvStyle.bg 与页面渐变同源（渐变中档同色）', () {
      expect(AvStyle.bg, moyiSheetFill);
      expect(moyiPageGradient.colors, contains(AvStyle.bg));
    });

    test('主要文字色在渐变各档与 AvStyle.bg 上对比达标', () {
      final backgrounds = [...moyiPageGradient.colors, AvStyle.bg];
      for (final bg in backgrounds) {
        expect(
          _contrastOn(AvStyle.text, bg),
          greaterThan(7),
          reason: '正文白字 vs $bg',
        );
        expect(
          _contrastOn(AvStyle.warm, bg),
          greaterThan(4.5),
          reason: '正文次档 vs $bg',
        );
        expect(
          _contrastOn(AvStyle.dim, bg),
          greaterThan(4.0),
          reason: '次字 vs $bg',
        );
        expect(
          _contrastOn(AvStyle.accent, bg),
          greaterThan(3.0),
          reason: '强调粉 vs $bg',
        );
      }
    });
  });

  testWidgets('名单页独立打开：Scaffold 透明 + 自铺同款渐变（浅色主题下复现）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        // 故意用浅色主题复现真机环境：修复前内层 Scaffold
        // 会把浅色 scaffoldBackgroundColor 整片涂上。
        theme: ThemeData.light(),
        home: ActressListPage(
          repository: FixtureRepository(),
          store: LocalStore(),
          database: MemoryActressDatabase(),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, Colors.transparent);
    expect(find.byType(MoyiPageBackground), findsOneWidget);
    // 排序钮文字走 AvStyle 深底口径（修复前是无色值、吃主题墨色）。
    final sortText = tester.widget<Text>(find.text('按作品数'));
    expect(sortText.style?.color, AvStyle.warm);
  });

  testWidgets('名单页内嵌：Scaffold 透明、不自铺渐变（透出宿主底）', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final search = TextEditingController();
    addTearDown(search.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: MoyiPageBackground(
          child: ActressListPage(
            repository: FixtureRepository(),
            store: LocalStore(),
            database: MemoryActressDatabase(),
            showTitle: false,
            externalSearch: search,
            onLeadingChanged: (_) {},
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, Colors.transparent);
    // 全页只有宿主那一层渐变；名单页再自铺一层会色阶错位。
    expect(find.byType(MoyiPageBackground), findsOneWidget);
  });

  testWidgets('分类作品页：Scaffold 与 AppBar 恒 AvStyle.bg（浅色主题下复现）', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: ActressCategoryWorksPage(
          category: const MissavCategory('chinese-subtitle', '中文字幕'),
          repository: FixtureRepository(),
          store: LocalStore(),
          database: MemoryActressDatabase(),
          localLoader: (category, actress) async => const [],
          mountedLoader: (category, actress) async => const [],
          onlineLoader: (category, page) async => const [],
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold).first);
    expect(scaffold.backgroundColor, AvStyle.bg);
    final appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.backgroundColor, AvStyle.bg);
    expect(appBar.foregroundColor, AvStyle.text);
  });
}
