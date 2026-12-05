// XP 弹窗外圈「白色透明框」回归（2026-12-03 用户截图）：
//
// 现象：插件市场卸载确认框外面罩着一个半透明大圆角空框，高度几乎顶到
// 屏底，宽窄跟弹窗差不多。
//
// 根因两条：
// ① 全局 dialogTheme 给所有 Dialog 都配了「圆角 22 + 一条描边」，XP 弹窗
//    用的是 Dialog(backgroundColor: transparent)，底色透明但描边照画 →
//    外面多出一圈边框；
// ② XpWindowFrame 外层是 Center，有界父约束下直接撑满，Dialog 的底板被
//    拉到整屏高，于是那圈描边是个「半屏大空框」。
//
// 这两条各锁一条断言，谁改回去谁红。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

/// 模拟 App 真实主题：Dialog 统一带描边（深色下就是那圈淡白边）。
ThemeData themedWithDialogBorder() {
  return ThemeData(
    useMaterial3: true,
    dialogTheme: const DialogThemeData(
      backgroundColor: Color(0xFF1A0F3C),
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(22)),
        side: BorderSide(color: Color(0x593A3860), width: 0.6),
      ),
    ),
  );
}

void main() {
  testWidgets('XP 弹窗宿主不吃主题的圆角描边', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: themedWithDialogBorder(),
        home: const Scaffold(
          body: Center(
            child: XpAlertDialog(
              title: Text('卸载插件'),
              content: Text('确定卸载吗？'),
            ),
          ),
        ),
      ),
    );

    final dialog = tester.widget<Dialog>(find.byType(Dialog).first);
    expect(dialog.backgroundColor, Colors.transparent,
        reason: 'XP 窗体自己画底，宿主不能再铺一层');
    expect(dialog.elevation, 0);

    final shape = dialog.shape;
    expect(shape, isA<RoundedRectangleBorder>(),
        reason: '必须显式覆盖 dialogTheme 的 shape');
    expect((shape! as RoundedRectangleBorder).side, BorderSide.none,
        reason: '主题描边就是用户截图里那圈白框');
    expect((shape as RoundedRectangleBorder).borderRadius, BorderRadius.zero);
  });

  testWidgets('窗框高度跟内容，不把宿主撑满整屏', (tester) async {
    // 父级给「上限 700、不强制 700」——Dialog 里就是这个形态：
    // Center 时代这里会被撑成 700，宿主底板跟着拉成一个大空框。
    await tester.pumpWidget(
      MaterialApp(
        theme: themedWithDialogBorder(),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              height: 700,
              child: Align(
                alignment: Alignment.topCenter,
                child: XpWindowFrame(
                  child: Text('一行字'),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    final frameHeight = tester.getSize(find.byType(XpWindowFrame)).height;
    expect(frameHeight, lessThan(120),
        reason: 'Center 撑满时这个值会接近 700，宿主底板就跟着变成大空框');

    final container = tester.widget<Container>(
      find.descendant(
        of: find.byType(XpWindowFrame),
        matching: find.byType(Container),
      ).first,
    );
    final decoration = container.decoration as BoxDecoration?;
    expect(decoration?.border, isNotNull, reason: 'XP 蓝框必须还在');
  });

  testWidgets('真实弹窗里窗框只占内容高度（不是半屏空框）', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: themedWithDialogBorder(),
        home: const Scaffold(
          body: Center(
            child: XpAlertDialog(
              title: Text('卸载插件'),
              content: Text('确定卸载「番茄助手」吗？'),
              actions: [TextButton(onPressed: null, child: Text('确定'))],
            ),
          ),
        ),
      ),
    );

    final screen = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    final frameHeight = tester.getSize(find.byType(XpWindowFrame)).height;
    expect(frameHeight, lessThan(screen * 0.5),
        reason: '窗体外面那圈大空框就是宿主底板被撑满画出来的');
  });

  testWidgets('弹窗宽度仍撑满可用宽（只收高度，不收宽度）', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: themedWithDialogBorder(),
        home: const Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 700,
              child: XpWindowFrame(
                maxWidth: 420,
                child: Text('一行字'),
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byType(XpWindowFrame)).width, 400);
  });
}
