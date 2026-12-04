// R24 直达入口验收（段5 收口补）：演员库未导入数据库时，名单
// 上方的未导入细条里除了「导入 .sql」「数据库管理」，还必须有
// 「插件市场」直达钮——点它直接进插件市场独立页（装数据库包/
// 索引数据包），不必先绕「我的」页找市场区段。本文件钉住：
// ①无库态细条三钮齐全（市场钮带固定 key）；
// ②点市场钮真推 PluginMarketPage（页标题「插件市场」）。
//
// 造无库态的办法：注入 reload 报「还没有导入数据库」的内存库，
// 名单页接住后转无库态（本地侧为空、只出 JavDB 段＋上方细条）。
// bootstrap 先等 MYTV 绑定解析（平台通道），假时钟下不完成，
// 须先 runAsync 放行真实异步（段5 收口时实证：本树既有名单页
// 测试只断言 bootstrap 前的静态内容、没踩到这一层）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_list_page.dart';
import 'package:fqapp/widgets/mine/plugin_market_page.dart';

import 'actress_fixtures.dart';

/// 无库态内存库：reload 报「还没有导入数据库」，名单页据此
/// 转无库态（本地侧为空、只出 JavDB 段＋上方未导入细条）。
class _NoDbMemoryDatabase extends MemoryActressDatabase {
  @override
  Future<({bool reloaded, String? error})> reloadIfChanged({
    bool force = false,
  }) async => (reloaded: false, error: '还没有导入数据库：请在设置里导入 .sql 数据库');
}

Future<void> _pumpList(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 2000);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.runAsync(() async {
    await tester.pumpWidget(
      MaterialApp(
        home: ActressListPage(
          repository: FixtureRepository(),
          store: LocalStore(),
          database: _NoDbMemoryDatabase(),
        ),
      ),
    );
    // 等 MYTV 绑定解析＋开库重读在真实异步里跑完（测试环境
    // 平台通道缺失、绑定内部降级，不抛错），再泵一帧上屏。
    await Future<void>.delayed(const Duration(seconds: 3));
    await tester.pump();
  });
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('无库细条三钮齐全：导入/数据库管理/插件市场直达', (tester) async {
    await _pumpList(tester);
    expect(
      find.byKey(const ValueKey('actress-list-no-db-strip')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('actress-list-no-db-import')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('actress-list-no-db-manage')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('actress-list-no-db-market')),
      findsOneWidget,
    );
    expect(find.text('插件市场'), findsOneWidget);
  });

  testWidgets('点插件市场钮：直达插件市场独立页', (tester) async {
    await _pumpList(tester);
    await tester.tap(find.byKey(const ValueKey('actress-list-no-db-market')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byType(PluginMarketPage), findsOneWidget);
    expect(
      find.descendant(of: find.byType(AppBar), matching: find.text('插件市场')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
