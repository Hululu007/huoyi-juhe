import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/all_files_access_prompt.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 全部文件访问权限主动提醒的决策级测试。
///
/// 本机/CI 的 widget 宿主不是安卓真机，这里用注入缝验证完整
/// 决策：未授予才弹、已授予不弹、iOS 不查不弹、同场景只弹
/// 一次、主按钮确实走 requestPermission、设置页打不开时弹窗
/// 内出现手动路径。真机设置页跳转仍待真机验。
void main() {
  group('allFilesAccessPromptDecision', () {
    test('安卓未授予且本场景未提醒过 → 弹', () {
      expect(
        allFilesAccessPromptDecision(
          isIOS: false,
          granted: false,
          alreadyShownForScene: false,
        ),
        isTrue,
      );
    });

    test('已授予 → 不弹', () {
      expect(
        allFilesAccessPromptDecision(
          isIOS: false,
          granted: true,
          alreadyShownForScene: false,
        ),
        isFalse,
      );
    });

    test('同场景已提醒过 → 不重弹', () {
      expect(
        allFilesAccessPromptDecision(
          isIOS: false,
          granted: false,
          alreadyShownForScene: true,
        ),
        isFalse,
      );
    });

    test('iOS → 不弹', () {
      expect(
        allFilesAccessPromptDecision(
          isIOS: true,
          granted: false,
          alreadyShownForScene: false,
        ),
        isFalse,
      );
    });
  });

  group('权限拒绝文案识别', () {
    test('只认明确的权限拒绝，不误伤普通导入失败', () {
      expect(
        isAllFilesAccessDeniedText(
          'PathAccessException: Cannot open file, path = \'/x.db\' (OS Error: Permission denied, errno = 13)',
        ),
        isTrue,
      );
      expect(
        isAllFilesAccessDeniedText('系统不让读这个文件（没有读取权限）'),
        isTrue,
      );
      expect(isAllFilesAccessDeniedText('没有全部文件访问权限：未找到外置数据库'), isTrue);
      expect(isAllFilesAccessDeniedText('文件内容有损坏或编码不对'), isFalse);
      expect(isAllFilesAccessDeniedText('手机存储空间不足'), isFalse);
      expect(isAllFilesAccessDeniedText(null), isFalse);
    });
  });

  group('ActressMytvBind.hasAllFilesAccess', () {
    test('安卓回注入的授权检查结果', () async {
      final grantedBind = ActressMytvBind(
        hasAllFilesAccess: () async => true,
        isIOS: () => false,
      );
      final deniedBind = ActressMytvBind(
        hasAllFilesAccess: () async => false,
        isIOS: () => false,
      );
      expect(await grantedBind.hasAllFilesAccess(), isTrue);
      expect(await deniedBind.hasAllFilesAccess(), isFalse);
    });

    test('iOS 恒 false 且不调授权检查通道', () async {
      var called = false;
      final bind = ActressMytvBind(
        hasAllFilesAccess: () async {
          called = true;
          return true;
        },
        isIOS: () => true,
      );
      expect(bind.isIOSPlatform, isTrue);
      expect(await bind.hasAllFilesAccess(), isFalse);
      expect(called, isFalse);
    });
  });

  test('ActressDbSource.status 把外置权限结论带给界面', () async {
    SharedPreferences.setMockInitialValues({});
    final source = ActressDbSource(
      externalPath: () async => '',
      importedPath: () async => '',
      externalNeedsPermission: () async => true,
      preferences: SharedPreferences.getInstance,
      isIOS: () => false,
    );
    final status = await source.status();
    expect(status.externalNeedsPermission, isTrue);
  });

  group('AllFilesAccessPromptCoordinator', () {
    Future<BuildContext> pumpHost(WidgetTester tester) async {
      late BuildContext captured;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      return captured;
    }

    testWidgets('已授予时不弹，也不走获取权限', (tester) async {
      var requestCalls = 0;
      final coordinator = AllFilesAccessPromptCoordinator(
        hasAllFilesAccess: () async => true,
        requestAllFilesAccess: () async {
          requestCalls++;
          return true;
        },
        isIOS: () => false,
      );
      final context = await pumpHost(tester);
      final shown = await coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.mytvBind,
      );
      await tester.pump();
      expect(shown, isFalse);
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsNothing);
      expect(requestCalls, 0);
    });

    testWidgets('iOS 时不查授权、不弹窗', (tester) async {
      var checkerCalls = 0;
      final coordinator = AllFilesAccessPromptCoordinator(
        hasAllFilesAccess: () async {
          checkerCalls++;
          return false;
        },
        requestAllFilesAccess: () async => true,
        isIOS: () => true,
      );
      final context = await pumpHost(tester);
      final shown = await coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.databaseImport,
      );
      await tester.pump();
      expect(shown, isFalse);
      expect(checkerCalls, 0);
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsNothing);
    });

    testWidgets('未授予时弹一次；同场景关掉后不重弹，换场景仍可弹', (tester) async {
      final coordinator = AllFilesAccessPromptCoordinator(
        hasAllFilesAccess: () async => false,
        requestAllFilesAccess: () async => true,
        isIOS: () => false,
      );
      final context = await pumpHost(tester);

      final first = coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.mytvBind,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsOneWidget);
      expect(find.text('获取全部文件权限'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('all-files-access-dismiss')));
      await tester.pumpAndSettle();
      expect(await first, isTrue);

      final second = await coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.mytvBind,
      );
      await tester.pump();
      expect(second, isFalse);
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsNothing);

      final otherScene = coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.databaseImport,
      );
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('all-files-access-dismiss')));
      await tester.pumpAndSettle();
      expect(await otherScene, isTrue);
    });

    testWidgets('点「获取全部文件权限」走 requestPermission，打开后关弹窗', (
      tester,
    ) async {
      var requestCalls = 0;
      final coordinator = AllFilesAccessPromptCoordinator(
        hasAllFilesAccess: () async => false,
        requestAllFilesAccess: () async {
          requestCalls++;
          return true;
        },
        isIOS: () => false,
      );
      final context = await pumpHost(tester);
      final shown = coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.externalLibrary,
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('all-files-access-grant')));
      await tester.pumpAndSettle();
      expect(await shown, isTrue);
      expect(requestCalls, 1);
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsNothing);
    });

    testWidgets('设置页打不开时弹窗内给手动路径，不静默关闭', (tester) async {
      final coordinator = AllFilesAccessPromptCoordinator(
        hasAllFilesAccess: () async => false,
        requestAllFilesAccess: () async => false,
        isIOS: () => false,
      );
      final context = await pumpHost(tester);
      final shown = coordinator.maybeShow(
        context,
        scene: AllFilesAccessPromptScene.databaseImport,
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('all-files-access-grant')));
      await tester.pump();
      await tester.pump();
      expect(find.byKey(const ValueKey('all-files-access-prompt')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('all-files-access-manual-path')),
        findsOneWidget,
      );
      expect(find.textContaining(allFilesAccessManualPathZh), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('all-files-access-dismiss')));
      await tester.pumpAndSettle();
      expect(await shown, isTrue);
    });
  });
}
