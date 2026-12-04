/// XP 窗口同类清点收口测试（2026-12-05）：用户报 whos 爬取
/// 窗按钮重复后全树清点，收口三条口径——
/// ①对话框类窗口不摆死键：标题栏只剩一颗真 ✕，—/▢ 不出现、
///   在场的键 onTap 必须非空；
/// ②死键接真关闭：XpAlertDialog 与市场安装进度窗的 ✕ 此前
///   点了没反应，现在点了真关窗；
/// ③重复钮消失：「选择站点」窗底部文字「关闭」已删，关窗
///   只走标题栏 ✕（回 null）。
/// （点击区域窗的图标 ✕ 删除与标题栏关窗由
/// reader_tap_zone_sheet_test 的 closing 用例覆盖。）
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/source_picker_sheet.dart';
import 'package:fqapp/widgets/mine/plugin_market_xp.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';
import 'package:fqapp/widgets/xp/xp_dialog_shell.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

Finder _caption(XpCaptionGlyph glyph) =>
    find.byWidgetPredicate((w) => w is XpCaptionButton && w.glyph == glyph);

/// 断言 [scope] 内标题栏键只剩一颗 ✕、且是真动作（无死键）。
void _expectOnlyLiveClose(WidgetTester tester, Finder scope) {
  final buttons = tester.widgetList<XpCaptionButton>(
    find.descendant(of: scope, matching: find.byType(XpCaptionButton)),
  );
  expect(buttons, hasLength(1), reason: '对话框标题栏只应剩一颗键');
  expect(buttons.single.glyph, XpCaptionGlyph.close);
  expect(buttons.single.onTap, isNotNull, reason: '✕ 必须是真动作、不是死键');
}

Future<void> _openDialog(
  WidgetTester tester,
  Widget Function(BuildContext) builder,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              barrierDismissible: false,
              builder: builder,
            ),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('XpAlertDialog：标题栏只剩真 ✕，点了真关窗', (tester) async {
    await _openDialog(
      tester,
      (_) => const XpAlertDialog(
        title: Text('卸载插件'),
        content: Text('确定卸载吗？'),
        actions: [TextButton(onPressed: null, child: Text('取消'))],
      ),
    );
    expect(find.byType(XpAlertDialog), findsOneWidget);
    _expectOnlyLiveClose(tester, find.byType(XpAlertDialog));
    await tester.tap(_caption(XpCaptionGlyph.close));
    await tester.pumpAndSettle();
    expect(find.byType(XpAlertDialog), findsNothing);
  });

  testWidgets('XpDialogShell：标题栏只剩真 ✕，点了真关窗', (tester) async {
    await _openDialog(
      tester,
      (_) => const XpDialogShell(title: '测试窗', child: Text('内容')),
    );
    expect(find.byType(XpDialogShell), findsOneWidget);
    _expectOnlyLiveClose(tester, find.byType(XpDialogShell));
    await tester.tap(_caption(XpCaptionGlyph.close));
    await tester.pumpAndSettle();
    expect(find.byType(XpDialogShell), findsNothing);
  });

  testWidgets('市场安装进度窗：标题栏只剩真 ✕，点了关窗（安装侧不受伤）', (tester) async {
    final progress = ValueNotifier<double>(0.4);
    final label = ValueNotifier<String>('正在下载…');
    addTearDown(progress.dispose);
    addTearDown(label.dispose);
    await _openDialog(
      tester,
      (_) => XpInstallProgressDialog(
        title: '正在安装 测试插件',
        progress: progress,
        label: label,
      ),
    );
    expect(find.byType(XpInstallProgressDialog), findsOneWidget);
    _expectOnlyLiveClose(tester, find.byType(XpInstallProgressDialog));
    await tester.tap(_caption(XpCaptionGlyph.close));
    await tester.pumpAndSettle();
    expect(find.byType(XpInstallProgressDialog), findsNothing);
  });

  testWidgets('选择站点窗：底部文字「关闭」已删，标题栏 ✕ 关窗回 null', (tester) async {
    final picked = Completer<String?>();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                picked.complete(
                  await showSitePickerDialog(
                    context,
                    sectionName: '直播',
                    currentId: 'a',
                    groups: const [
                      SourcePickerGroup(
                        title: '',
                        entries: [
                          SourcePickerEntry(id: 'a', name: '甲源'),
                          SourcePickerEntry(id: 'b', name: '乙源'),
                        ],
                      ),
                    ],
                  ),
                );
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byType(SitePickerDialog), findsOneWidget);
    // 重复钮消失：旧 key 与「关闭」文字都不在。
    expect(find.byKey(const ValueKey('site-picker-close')), findsNothing);
    expect(find.text('关闭'), findsNothing);
    _expectOnlyLiveClose(tester, find.byType(SitePickerDialog));
    await tester.tap(_caption(XpCaptionGlyph.close));
    await tester.pumpAndSettle();
    expect(find.byType(SitePickerDialog), findsNothing);
    expect(await picked.future, isNull);
  });
}
