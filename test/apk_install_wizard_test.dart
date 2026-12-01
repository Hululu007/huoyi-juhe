import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/widgets/apk_install_wizard.dart';

/// 安装向导组件测：标题/阶段文案/按钮态随状态机切换——进行时
/// 是阶段列表（勾/转圈/待办）+「取消」，装完换成汇总 +「完成」，
/// 点完成关窗并回结果。批量安装走 debugApkWizardBatchRunner
/// 测试接缝（真安装链的文件 IO 在 testWidgets 假异步区无法
/// 推进，链本身由 apk_plugin_stations_test 的 31 例覆盖）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory workDir;
  late File wizardFile;
  var runnerCalls = 0;

  setUp(() async {
    workDir = await Directory.systemTemp.createTemp('wizard_work');
    wizardFile = File('${workDir.path}/wizard.exe');
    await wizardFile.writeAsBytes([1, 2, 3], flush: true);
    runnerCalls = 0;
    debugApkWizardBatchRunner =
        (
          files, {
          onProgress,
          cancelToken,
        }) async {
          runnerCalls++;
          onProgress?.call(
            0,
            1,
            const ApkInstallProgress(ApkInstallPhase.reading),
          );
          onProgress?.call(
            0,
            1,
            const ApkInstallProgress(ApkInstallPhase.unpacking),
          );
          // 假区定时器：普通 pump 不推进它，pump(Duration) 才走完。
          await Future<void>.delayed(const Duration(milliseconds: 10));
          onProgress?.call(
            0,
            1,
            const ApkInstallProgress(ApkInstallPhase.done),
          );
          return [
            ApkBatchItemResult(file: files.single, ok: true, name: '向导包'),
          ];
        };
  });

  tearDown(() async {
    debugApkWizardBatchRunner = null;
    if (await workDir.exists()) await workDir.delete(recursive: true);
  });

  testWidgets('向导状态机：进行时阶段列表+取消 → 完成态汇总+完成按钮', (
    tester,
  ) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    List<ApkBatchItemResult>? wizardResults;
    showApkInstallWizard(
      captured,
      [wizardFile],
    ).then((results) => wizardResults = results);
    await tester.pump();
    await tester.pump();
    expect(runnerCalls, 1);
    // 进行时：标题「正在安装 …」、四阶段文案在列、底部是「取消」、
    // 没有「完成」。
    expect(find.byKey(const ValueKey('apk-install-wizard')), findsOneWidget);
    expect(find.textContaining('正在安装'), findsOneWidget);
    expect(find.text('读取插件包'), findsOneWidget);
    expect(find.text('校验包完整性'), findsOneWidget);
    expect(find.text('解包落盘'), findsOneWidget);
    expect(find.text('注册站点'), findsOneWidget);
    expect(find.byKey(const ValueKey('apk-wizard-cancel')), findsOneWidget);
    expect(find.byKey(const ValueKey('apk-wizard-done')), findsNothing);

    // 放行批量队列走完（推进假区定时器）。
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    // 终态：标题「安装完成」、汇总行「向导包：已装入」、底部换
    // 「完成」、「取消」消失。
    expect(find.text('安装完成'), findsOneWidget);
    expect(find.text('向导包：已装入'), findsOneWidget);
    expect(find.byKey(const ValueKey('apk-wizard-cancel')), findsNothing);
    expect(find.byKey(const ValueKey('apk-wizard-done')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('apk-wizard-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('apk-install-wizard')), findsNothing);
    expect(wizardResults, hasLength(1));
    expect(wizardResults!.single.ok, isTrue);
    expect(wizardResults!.single.name, '向导包');
  });

  testWidgets('向导弹窗底材中性：无白膜无默认阴影，窗体画满弹窗区域', (
    tester,
  ) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    showApkInstallWizard(captured, [wizardFile]).ignore();
    await tester.pump();
    await tester.pump();

    // Dialog 本身：透明底、零高度、无表面着色、形状与窗体同圆角。
    // 缺任何一项，M3 底材就会在窗体四周漏出一圈白边（用户实报）。
    final dialog = tester.widget<Dialog>(
      find.byKey(const ValueKey('apk-install-wizard')),
    );
    expect(dialog.backgroundColor, Colors.transparent);
    expect(dialog.elevation, 0);
    expect(dialog.surfaceTintColor, Colors.transparent);
    expect(
      dialog.shape,
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    );

    // Dialog 内部底材 Material 同步中性：颜色全透明、高度为零。
    final materialFinder = find
        .descendant(
          of: find.byKey(const ValueKey('apk-install-wizard')),
          matching: find.byType(Material),
        )
        .first;
    final material = tester.widget<Material>(materialFinder);
    expect(material.color, Colors.transparent);
    expect(material.elevation, 0);

    // 窗体画满：窗体本体尺寸与底材尺寸逐像素一致，中间不留缝。
    final bodyFinder = find
        .descendant(
          of: find.byKey(const ValueKey('apk-install-wizard')),
          matching: find.byType(Container),
        )
        .first;
    expect(tester.getSize(bodyFinder), tester.getSize(materialFinder));

    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('apk-wizard-done')));
    await tester.pumpAndSettle();
  });

  testWidgets('投放夹点装汇总：源文件已移除如实写明', (tester) async {
    debugApkWizardBatchRunner =
        (files, {onProgress, cancelToken}) async {
          await Future<void>.delayed(const Duration(milliseconds: 10));
          return [
            ApkBatchItemResult(
              file: files.single,
              ok: true,
              name: '向导包',
              sourceRemoved: true,
            ),
          ];
        };
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    showApkInstallWizard(
      captured,
      [wizardFile],
      removeSourceOnSuccess: true,
    ).ignore();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump();
    expect(find.text('安装完成'), findsOneWidget);
    expect(find.text('向导包：已装入，源文件已移除'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('apk-wizard-done')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('apk-install-wizard')), findsNothing);
  });
}
