import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/all_files_access_reminder.dart';

/// 「所有文件访问权限」主动提醒（2026-12-01 用户定版）测试：
/// - needsPermission + 安卓：弹窗出现，文案说清用途与去向；
/// - 点主按钮「获取全部文件权限」：调注入的 requestPermission
///   （生产走绑定单例跳系统设置页）；
/// - 点「暂不」：关弹窗、不调 requestPermission；
/// - 同进程不重复弹：弹过一次后同条件再触发直接回 false；
/// - needsPermission 为假 / 非安卓：不弹。
/// 进程级已弹标记每个用例前重置（debugResetForTest）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    AllFilesAccessReminder.debugResetForTest();
    debugAllFilesReminderIsAndroidOverride = true;
  });

  tearDown(() {
    debugAllFilesReminderIsAndroidOverride = null;
    AllFilesAccessReminder.debugResetForTest();
  });

  Future<BuildContext> pumpHarness(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: SizedBox.expand())),
    );
    await tester.pump();
    return tester.element(find.byType(Scaffold));
  }

  testWidgets('needsPermission：弹窗出现、点主按钮调 requestPermission', (
    tester,
  ) async {
    final context = await pumpHarness(tester);
    var calls = 0;
    final shown = AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async {
        calls++;
        return true;
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('需要全部文件访问权限'), findsOneWidget);
    expect(find.textContaining('MYTV/db'), findsWidgets);
    expect(find.byKey(const ValueKey('all-files-reminder-go')), findsOneWidget);
    expect(find.text('获取全部文件权限'), findsOneWidget);
    expect(find.text('暂不'), findsOneWidget);
    expect(AllFilesAccessReminder.shownThisProcess, isTrue);

    await tester.tap(find.byKey(const ValueKey('all-files-reminder-go')));
    await tester.pumpAndSettle();
    expect(await shown, isTrue);
    expect(calls, 1);
    expect(find.text('需要全部文件访问权限'), findsNothing);
  });

  testWidgets('点「暂不」：关弹窗、不调 requestPermission', (tester) async {
    final context = await pumpHarness(tester);
    var calls = 0;
    final shown = AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async {
        calls++;
        return true;
      },
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('暂不'));
    await tester.pumpAndSettle();
    expect(await shown, isTrue);
    expect(calls, 0);
    expect(find.text('需要全部文件访问权限'), findsNothing);
  });

  testWidgets('同进程不重复弹：弹过一次后同条件再触发不弹', (tester) async {
    final context = await pumpHarness(tester);
    final first = AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async => true,
    );
    await tester.pumpAndSettle();
    expect(find.text('需要全部文件访问权限'), findsOneWidget);
    await tester.tap(find.text('暂不'));
    await tester.pumpAndSettle();
    expect(await first, isTrue);

    final second = await AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async => true,
    );
    await tester.pump();
    expect(second, isFalse);
    expect(find.text('需要全部文件访问权限'), findsNothing);
  });

  testWidgets('设置页打不开：点主按钮后出手动路径提示、不静默', (tester) async {
    final context = await pumpHarness(tester);
    final shown = AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async => false,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('all-files-reminder-go')));
    await tester.pumpAndSettle();
    expect(await shown, isTrue);
    expect(find.textContaining('系统设置页打不开'), findsOneWidget);
    expect(find.textContaining('应用 → 凡人影视 → 权限'), findsOneWidget);
    // 冲掉 SnackBar 的停留计时，免用例尾挂着未决 Timer。
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('needsPermission 为假：不弹、回 false、不占已弹标记', (
    tester,
  ) async {
    final context = await pumpHarness(tester);
    final shown = await AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: false,
      requestPermission: () async => true,
    );
    await tester.pump();
    expect(shown, isFalse);
    expect(AllFilesAccessReminder.shownThisProcess, isFalse);
    expect(find.text('需要全部文件访问权限'), findsNothing);
  });

  testWidgets('非安卓：needsPermission 为真也不弹', (tester) async {
    debugAllFilesReminderIsAndroidOverride = false;
    final context = await pumpHarness(tester);
    final shown = await AllFilesAccessReminder.maybeShow(
      context,
      needsPermission: true,
      requestPermission: () async => true,
    );
    await tester.pump();
    expect(shown, isFalse);
    expect(find.text('需要全部文件访问权限'), findsNothing);
  });
}
