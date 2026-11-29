// 后台导入修复批测试（2026-11-29）：用户实报「切换界面就没
// 动」——查实结论是任务与页面早已解绑、真缺口在①前台服务
// 启动无回执（起没起来无人知道）②终局状态只在内存（进程
// 被杀后回来接不上）。本文件钉这两件的修法：
// - 前台服务确认：桥的 confirmRunning 回执进服务状态；
// - 终局落盘：成功/失败结果落盘，新进程（新服务实例）启动
//   识别能恢复显示；关掉提示连落盘一起清；
// - 进度检查点：进行中标记带百分比，中断恢复报得出停在哪；
// - 页面级：导入页销毁后任务照常推进、回页接续显示进度与
//   最终结果。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeBridge implements ImportForegroundBridge {
  FakeBridge({this.confirmResult = true});

  final bool confirmResult;
  var confirmCalls = 0;

  @override
  Future<void> start(String text) async {}

  @override
  Future<void> update(String text, double fraction) async {}

  @override
  Future<void> stop({required bool success, required String text}) async {}

  @override
  Future<bool> confirmRunning() async {
    confirmCalls++;
    return confirmResult;
  }
}

Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('waitFor 超时');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('import_job_bg_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ImportJobService makeService({ImportForegroundBridge? bridge}) {
    return ImportJobService(
      supportDirectoryProvider: () async => tempDir,
      foreground: bridge ?? FakeBridge(),
    );
  }

  File lastResultFile() =>
      File('${tempDir.path}/${ImportJobService.lastResultFileName}');
  File markerFile() =>
      File('${tempDir.path}/${ImportJobService.markerFileName}');

  test('终局落盘（成功）：新服务实例启动识别恢复，关掉提示连落盘清', () async {
    final a = makeService();
    final ok = await a.start(
      sourceName: '大文件.sql',
      runner: (onProgress, isCancelled) async => const ImportJobOutcome(
        ok: true,
        message: '数据库导入成功，已激活：测试库',
        detailMessage: '导入成功，已激活：10 部作品',
      ),
    );
    expect(ok, isTrue);
    await waitFor(() => lastResultFile().existsSync());

    // 模拟进程重启：全新服务实例、同支持目录。
    final b = makeService();
    await b.ensureStartupChecked();
    expect(b.state.value.phase, ImportJobPhase.succeeded);
    expect(b.state.value.message, '数据库导入成功，已激活：测试库');
    expect(b.state.value.detailMessage, '导入成功，已激活：10 部作品');
    expect(b.state.value.sourceName, '大文件.sql');

    // 用户关掉提示：落盘一并清，下次启动不再恢复。
    b.dismissResult();
    await waitFor(() => !lastResultFile().existsSync());
    final c = makeService();
    await c.ensureStartupChecked();
    expect(c.state.value.phase, ImportJobPhase.idle);
  });

  test('终局落盘（失败）：失败结果跨进程恢复，原因只落中文', () async {
    final a = makeService();
    await a.start(
      sourceName: '坏文件.sql',
      runner: (onProgress, isCancelled) async => const ImportJobOutcome(
        ok: false,
        error: '数据库没有导入：文件内容有损坏或编码不对，导入已停止',
      ),
    );
    await waitFor(() => lastResultFile().existsSync());

    final b = makeService();
    await b.ensureStartupChecked();
    expect(b.state.value.phase, ImportJobPhase.failed);
    expect(
      b.state.value.error,
      '数据库没有导入：文件内容有损坏或编码不对，导入已停止',
    );
  });

  test('进度检查点：中断恢复带回停在哪（分数＋条数）', () async {
    final a = makeService();
    final gate = Completer<void>();
    final started = a.start(
      sourceName: '大文件.sql',
      runner: (onProgress, isCancelled) async {
        onProgress(
          const ImportJobProgress(
            kind: 'actress',
            phaseLabel: '正在导入',
            statements: 777,
            fraction: 0.42,
          ),
        );
        await gate.future; // 模拟进程在此被杀：任务永不落终局
        return const ImportJobOutcome(ok: true);
      },
    );
    // 检查点写进进行中标记（节流后首报必写）。
    await waitFor(() {
      if (!markerFile().existsSync()) return false;
      try {
        final decoded = jsonDecode(markerFile().readAsStringSync());
        return decoded is Map && decoded['statements'] == 777;
      } catch (_) {
        return false;
      }
    });

    // 模拟进程重启后启动识别：认中断、带回检查点。
    final b = makeService();
    await b.ensureStartupChecked();
    expect(b.state.value.phase, ImportJobPhase.interrupted);
    expect(b.state.value.error, ImportJobService.interruptedHintZh);
    expect(b.state.value.progress?.fraction, 0.42);
    expect(b.state.value.progress?.statements, 777);
    expect(b.state.value.sourceName, '大文件.sql');

    gate.complete();
    expect(await started, isTrue);
  });

  test('中断优先：进行中标记与旧终局记录并存时认中断、清旧记录', () async {
    markerFile().writeAsStringSync(
      jsonEncode({
        'sourceName': 'x.sql',
        'kind': 'actress',
        'phaseLabel': '正在导入',
        'statements': 10,
        'fraction': 0.5,
      }),
    );
    lastResultFile().writeAsStringSync(
      jsonEncode({'phase': 'succeeded', 'message': '旧结果'}),
    );
    final b = makeService();
    await b.ensureStartupChecked();
    expect(b.state.value.phase, ImportJobPhase.interrupted);
    expect(b.state.value.progress?.fraction, 0.5);
    expect(lastResultFile().existsSync(), isFalse);
  });

  test('前台服务确认：确认到置 true、确认不到置 false（不挡导入）', () async {
    final bridgeOk = FakeBridge(confirmResult: true);
    final a = makeService(bridge: bridgeOk);
    await a.start(
      sourceName: 'x.sql',
      runner: (onProgress, isCancelled) async =>
          const ImportJobOutcome(ok: true),
    );
    await a.foregroundConfirmation;
    expect(a.foregroundConfirmed, isTrue);
    expect(bridgeOk.confirmCalls, greaterThanOrEqualTo(1));

    final bridgeDown = FakeBridge(confirmResult: false);
    final b = makeService(bridge: bridgeDown);
    final ok = await b.start(
      sourceName: 'x.sql',
      runner: (onProgress, isCancelled) async =>
          const ImportJobOutcome(ok: true),
    );
    await b.foregroundConfirmation;
    expect(ok, isTrue); // 确认不到也绝不反噬导入结果
    expect(b.foregroundConfirmed, isFalse);
    expect(bridgeDown.confirmCalls, 6); // 轮询满 6 次才下结论
  });

  test('通道桥回执：start 投递成败与 status 解析', () async {
    final bridge = MethodChannelImportForegroundBridge(
      invoke: (method, args) async {
        if (method == 'start') return true;
        if (method == 'status') return {'running': true, 'sinceMs': 123};
        return null;
      },
    );
    await bridge.start('x');
    expect(bridge.lastStartDelivered, isTrue);
    expect(await bridge.confirmRunning(), isTrue);

    final dead = MethodChannelImportForegroundBridge(
      invoke: (method, args) async => throw StateError('no channel'),
    );
    await dead.start('x');
    expect(dead.lastStartDelivered, isFalse);
    expect(await dead.confirmRunning(), isFalse);
  });

  testWidgets('导入页销毁后任务照常推进，回页接续进度与结果', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final externalDb = '${tempDir.path}/external.db';
    final importedDb = '${tempDir.path}/actress/imported.db';
    Directory('${tempDir.path}/actress').createSync(recursive: true);
    File(externalDb).writeAsStringSync('EXTDB');
    final source = ActressDbSource(
      externalPath: () async => externalDb,
      importedPath: () async => importedDb,
      worksCounter: (_) async => 42,
      isIOS: () => false,
    );
    final jobService = makeService();
    // 发起与门（Completer）都必须在 runAsync 的真异步区里
    // 建：在 testWidgets 本体（假时钟区）里建的 Completer，
    // complete 后 runner 的续跑回调会被登记进假区微任务队
    // 列、真延迟冲不动，进度推不过门（本批探针实测卡点）。
    var runnerFinished = false;

    Widget page() => MaterialApp(
      home: ActressDbManagePage(
        source: source,
        importService: ActressDbImportService(
          source: source,
          dbValidator: (_) async =>
              const ActressDbValidation(ok: true, works: 1),
        ),
        importJobService: jobService,
        onLibraryChanged: () async {},
        magnetLibrariesLoader: () async => const [],
      ),
    );

    // 页面 initState 有真实 IO（状态读取），放进 runAsync 真
    // 时间跑（与 import_job_preview_test 同口径）。
    await tester.runAsync(() async {
      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await Future.delayed(const Duration(milliseconds: 50));
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      final gate1 = Completer<void>();
      final gate2 = Completer<void>();
      final started = jobService.start(
        sourceName: '大文件.sql',
        runner: (onProgress, isCancelled) async {
          onProgress(
            const ImportJobProgress(
              kind: 'actress',
              phaseLabel: '正在导入',
              statements: 111,
              fraction: 0.3,
            ),
          );
          await gate1.future;
          onProgress(
            const ImportJobProgress(
              kind: 'actress',
              phaseLabel: '正在导入',
              statements: 222,
              fraction: 0.6,
            ),
          );
          await gate2.future;
          runnerFinished = true;
          return const ImportJobOutcome(
            ok: true,
            message: '数据库导入成功，已激活：测试库',
            needsRefresh: true,
          );
        },
      );
      await waitFor(() => jobService.state.value.progress?.statements == 111);
      await tester.pumpWidget(page());
      await settle();
      expect(find.textContaining('已处理 111 条'), findsOneWidget);

      // 销毁导入页（切走界面）：任务在服务里照常推进。
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      gate1.complete();
      await waitFor(() => jobService.state.value.progress?.statements == 222);

      // 回页：进度接续显示最新值，不是发起时的旧值。
      await tester.pumpWidget(page());
      await settle();
      expect(find.textContaining('已处理 222 条'), findsOneWidget);

      // 再销毁页面，让任务在无页面时跑完。
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));
      await tester.pump();
      gate2.complete();
      expect(await started, isTrue);
      expect(runnerFinished, isTrue);
      expect(jobService.state.value.phase, ImportJobPhase.succeeded);

      // 回页：最终结果直接可见（同进程接续）。
      await tester.pumpWidget(page());
      await settle();
      expect(
        find.byKey(const ValueKey('unified-import-result')),
        findsOneWidget,
      );
      expect(find.text('数据库导入成功，已激活：测试库'), findsOneWidget);
    });
  });
}
