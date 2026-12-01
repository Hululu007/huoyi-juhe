import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/actress_sql_import_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「所有文件访问权限」入口补回批（2026-12-01）测试：
/// 底层（绑定 requestPermission）一直在、界面零按钮调用它，
/// 本批在数据库管理页外置卡安卓授权钮组补第三个钮。本组验：
/// - 安卓（平台覆盖置 true）＋未授予：三钮齐、开启钮可点；
/// - 点开启钮：注入的 requester 被调、按回值出中文提示
///   （打开成功 → 设置页文案；打不开 → 手动路径文案）；
/// - 已授予：钮置灰显「所有文件访问权限已开启」；
/// - 非安卓（覆盖置 false）：授权钮整组不显示。
/// 另附导入失败话术的旧名断言（火蚁TV → 凡人影视）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late String externalDb;
  late String importedDb;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('all_files_entry_test_');
    externalDb = '${tempDir.path}/external.db';
    importedDb = '${tempDir.path}/actress/imported.db';
    Directory('${tempDir.path}/actress').createSync(recursive: true);
    File(externalDb).writeAsStringSync('EXTDB');
    File(importedDb).writeAsStringSync('IMPDB');
  });

  tearDown(() {
    debugDbManageIsAndroidOverride = null;
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ActressDbSource fakeSource() => ActressDbSource(
    externalPath: () async => externalDb,
    importedPath: () async => importedDb,
    worksCounter: (_) async => 42,
    isIOS: () => false,
  );

  Future<void> pumpPage(
    WidgetTester tester, {
    required bool android,
    bool granted = false,
    Future<bool> Function()? requester,
  }) async {
    debugDbManageIsAndroidOverride = android;
    // 整页变高后默认视口下卡片落到折叠线以下不构建，加高视口
    // 让整页都构建出来（与 actress_db_dual_test 同口径）。
    tester.view.physicalSize = const Size(800, 2800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final source = fakeSource();
    await tester.pumpWidget(
      MaterialApp(
        home: ActressDbManagePage(
          source: source,
          importService: ActressDbImportService(
            source: source,
            dbValidator: (_) async =>
                const ActressDbValidation(ok: true, works: 1),
            dbVersionChecker: (_) async => (
              info: const ActressLibraryVersionInfo(
                format: 'actress_library',
                formatVersion: '1',
                coreVersion: '2026.11.27',
                libraryVersion: '20261127v5',
              ),
              error: null,
            ),
          ),
          onLibraryChanged: () async {},
          // sqflite 在 flutter test 里跑不起来，磁力库列表走
          // 注入缝回空（与页面接缝注释同口径）。
          magnetLibrariesLoader: () async => const [],
          allFilesAccessChecker: () async => granted,
          allFilesAccessRequester: requester ?? () async => true,
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  /// 点钮后的整条链（跳设置页替身 → 真单例重绑在测试环境全
  /// 程失败兜底 → 刷新）有真异步，放进 runAsync 真时间里等
  /// 目标文案出现（与 dual 测试点导入同口径）。
  Future<void> tapAndWaitText(WidgetTester tester, String text) async {
    await tester.runAsync(() async {
      await tester.tap(find.byKey(const ValueKey('dual-grant-all-files')));
      for (var i = 0; i < 50; i++) {
        await Future.delayed(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 50));
        if (find.textContaining(text).evaluate().isNotEmpty) break;
      }
    });
  }

  testWidgets('安卓未授予：授权钮三件齐、开启钮可点显开启文案', (tester) async {
    await pumpPage(tester, android: true);
    expect(find.byKey(const ValueKey('dual-grant-folder')), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-grant-file')), findsOneWidget);
    expect(find.byKey(const ValueKey('dual-grant-all-files')), findsOneWidget);
    expect(find.text('开启所有文件访问权限'), findsOneWidget);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('dual-grant-all-files')),
    );
    expect(button.onPressed, isNotNull);
  });

  testWidgets('点开启钮（设置页打开）：requester 被调 + 出已打开提示', (tester) async {
    var calls = 0;
    await pumpPage(
      tester,
      android: true,
      requester: () async {
        calls++;
        return true;
      },
    );
    await tapAndWaitText(tester, '已打开系统设置');
    expect(calls, 1);
    expect(find.textContaining('已打开系统设置'), findsOneWidget);
    expect(find.textContaining('给凡人影视开启'), findsOneWidget);
  });

  testWidgets('点开启钮（设置页打不开）：出手动路径文案、不静默', (tester) async {
    var calls = 0;
    await pumpPage(
      tester,
      android: true,
      requester: () async {
        calls++;
        return false;
      },
    );
    await tapAndWaitText(tester, '系统设置页打不开');
    expect(calls, 1);
    expect(find.textContaining('系统设置页打不开'), findsOneWidget);
    expect(find.textContaining('应用 → 凡人影视 → 权限'), findsOneWidget);
  });

  testWidgets('安卓已授予：钮置灰显已开启、点不动', (tester) async {
    var calls = 0;
    await pumpPage(
      tester,
      android: true,
      granted: true,
      requester: () async {
        calls++;
        return true;
      },
    );
    expect(find.text('所有文件访问权限已开启'), findsOneWidget);
    expect(find.text('开启所有文件访问权限'), findsNothing);
    final button = tester.widget<OutlinedButton>(
      find.byKey(const ValueKey('dual-grant-all-files')),
    );
    expect(button.onPressed, isNull);
    expect(calls, 0);
  });

  testWidgets('非安卓：授权钮整组不显示（含新钮）', (tester) async {
    await pumpPage(tester, android: false);
    expect(find.byKey(const ValueKey('dual-grant-folder')), findsNothing);
    expect(find.byKey(const ValueKey('dual-grant-file')), findsNothing);
    expect(find.byKey(const ValueKey('dual-grant-all-files')), findsNothing);
    expect(find.text('开启所有文件访问权限'), findsNothing);
  });

  test('导入失败话术：权限被拒文案指本 App 现名「凡人影视」', () {
    final message = ActressDbTaskController.friendlySqlImportError(
      'PathAccessException: Cannot open file, path = '
      "'/storage/emulated/0/MYTV/db/x.sql' (OS Error: Permission denied, "
      'errno = 13)',
    );
    expect(message, contains('所有文件访问权限'));
    expect(message, contains('凡人影视'));
    expect(message, isNot(contains('火蚁TV')));
  });
}
