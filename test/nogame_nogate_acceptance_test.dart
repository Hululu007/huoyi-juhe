import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_favorites.dart';
import 'package:fqapp/main.dart';
import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/bottom_nav_prefs.dart';
import 'package:fqapp/services/drama_site_search.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/editable_bottom_nav_bar.dart';

/// 验收（用户 2026-11-30 17:38 令：删除游戏＋取消所有门禁）：
/// 零进度（全新安装、无任何存档）下——全区站点默认可见可用、
/// 演员库可进、底栏与各页无游戏入口；演员库收藏是普通用户收藏。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  SourceEntry entry({
    required String id,
    required SourceKind kind,
    Map<String, Object?> extra = const {},
  }) {
    return SourceEntry(
      id: id,
      name: id,
      kind: kind,
      address: '',
      detail: '',
      extra: extra,
    );
  }

  test('底栏默认页签无游戏，共 6 个；存量含 game 的顺序会被丢弃补位', () {
    expect(kBottomNavDefaultOrder, isNot(contains('game')));
    expect(kBottomNavDefaultOrder.length, 6);
    expect(bottomNavTabDefs(kBottomNavDefaultOrder).map((t) => t.id),
        kBottomNavDefaultOrder);

    final state = resolveBottomNavState(
      const ['game', 'mine', 'home'],
      const [],
    );
    expect(state.order, isNot(contains('game')));
    expect(state.order.first, 'mine');
    expect(state.order, contains('home'));
  });

  test('零进度：影视统一表与首页影视区全量（含原最高档站）', () {
    final rows = [
      entry(
        id: 'seed_missav',
        kind: SourceKind.pyImport,
        extra: const {'sqlManaged': true, 'sqlCanon': 'missav', 'bundled': true},
      ),
      entry(id: 'plain_py', kind: SourceKind.pyImport),
    ];
    final ids = visibleVideoZoneSites(rows).map((s) => s.id).toSet();
    expect(ids, containsAll(['seed_missav', 'plain_py']));
    final filmIds = visibleFilmZoneSites(rows).map((s) => s.id).toSet();
    expect(filmIds, contains('seed_missav'));
    // 阅读核心站全量在影视区列表里（漫画/听书/小说不再分档）。
    expect(filmIds.length, greaterThan(30));
  });

  test('零进度：全局搜索含原最高档成人站与阅读成人站', () {
    final ids = globalSearchTargets(
      dramaSiteRows: const [DramaSite('missav', '🔞MissAV')],
      customEntries: const [],
      isBuiltinEnabled: (_) => true,
    ).map((t) => t.id).toSet();
    expect(ids, contains('missav'));
    expect(ids, contains('hsvoice31'));
  });

  test('演员库普通收藏：用户星标什么就存什么，与游戏掉落无关', () async {
    SharedPreferences.setMockInitialValues({});
    final favorites = ActressFavorites.instance;
    await favorites.ensureLoaded();
    const drama = Drama(id: 'SSIS-123', source: 'test', title: '测试作品');
    expect(favorites.isFavorite('SSIS-123'), isFalse);
    await favorites.toggle(drama);
    expect(favorites.isFavorite('SSIS-123'), isTrue);
    expect(favorites.works.map((d) => d.id), ['SSIS-123']);
    await favorites.toggle(drama);
    expect(favorites.isFavorite('SSIS-123'), isFalse);
  });

  testWidgets('零进度冷启：壳直接进主界面，底栏无「游戏」', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(home: RootShell(backendStarter: () async {})),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();

    // 没有建档门槛、没有游戏页签；首页与演员库页签直接在。
    expect(find.text('创建道友档案'), findsNothing);
    expect(find.text('游戏'), findsNothing);
    final nav = find.byType(EditableBottomNavBar);
    expect(nav, findsOneWidget);
    expect(
      find.descendant(of: nav, matching: find.text('首页')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: nav, matching: find.text('演员库')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: nav, matching: find.text('直播')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    // 排空首页等页面的挂起计时器，免得收尾报 Timer 仍挂起。
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
  });
}
