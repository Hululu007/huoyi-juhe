import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/live_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 直播页无门禁（2026-12-05 修仙体系摘除）：进页直接显示内置源
/// （按火蚁TV：源名在当前卡「切换直播源」框里，不再是横向源 chips）。

/// R15/R16 收口（2026-12-04）：LiveSources.sqlSources 已删，注入夹具整件去掉；
/// 内置源只剩原生两行（whos_lib＋bilibili），相关断言按两源口径调整。

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpLive(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: LivePage()));
    // 多推几帧让 loadImportedChannels 的 Future 完成并把
    // _loading 置 false，免得还停在转圈上。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
  }

  testWidgets('无门禁：进页不露上锁提示与已删的聚合源', (tester) async {
    await pumpLive(tester);

    expect(find.text('直播源需要元婴期'), findsNothing);
    expect(find.text('去我的页看进度'), findsNothing);
    expect(find.text('秀果'), findsNothing);
    expect(find.text('欲火聚合'), findsNothing);
    expect(find.text('百年直播'), findsNothing);
    expect(find.text('成人点播'), findsNothing);
    expect(find.text('内置直播源'), findsNothing);
    expect(find.text('导入的 m3u 频道'), findsNothing);
  });

  testWidgets('正常显示两个内置源（内置片库＋哔哩哔哩）', (tester) async {
    await pumpLive(tester);
    expect(find.text('直播源需要元婴期'), findsNothing);
    // 源 chips 已按火蚁TV去掉：源名只在「切换直播源」框与房间列表的
    // 平台列里，当前卡副标题只显示“分组 · 序号/总数”，不再带平台名。
    expect(find.text('内置直播源'), findsNothing);
    await tester.tap(find.byTooltip('切换直播源'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('切换直播源'), findsOneWidget);
    expect(find.text('内置片库'), findsOneWidget);
    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('秀果'), findsNothing);
  });
}
