// 取消（2026-12-03 用户报「无法取消」）回归测试。
//
// 三个不变量：
// ① 按取消后当前任务立刻收到 isCancelled=true，任务收尾。
// ② 批量导入里取消是「粘性」的：下一份 start() 不会把标志重置，
//    循环能靠 cancelRequested 整批收手（原来会接着导下一份，
//    看着就像取消没生效）。
// ③ 进度窗点了取消：立刻换文案，任务落终局后窗自己关掉——原来
//    取消与「终局自动关窗」共用一个标志，取消后窗永远关不掉。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/widgets/xp/xp_import_progress_dialog.dart';

class _QuietBridge implements ImportForegroundBridge {
  @override
  Future<void> start(String text) async {}

  @override
  Future<void> update(String text, double fraction) async {}

  @override
  Future<void> stop({required bool success, required String text}) async {}

  @override
  Future<bool> confirmRunning() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('import_cancel_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ImportJobService makeService() => ImportJobService(
    supportDirectoryProvider: () async => tempDir,
    foreground: _QuietBridge(),
  );

  test('①取消：任务在跑时按取消，导入器拿到的 isCancelled 立刻为真', () async {
    final service = makeService();
    final gate = Completer<void>();
    var sawCancel = false;

    final running = service.start(
      sourceName: 'actress-db.sql',
      runner: (onProgress, isCancelled) async {
        onProgress(
          const ImportJobProgress(
            kind: 'actress',
            phaseLabel: '正在导入',
            statements: 100,
            fraction: 0.1,
          ),
        );
        await gate.future;
        sawCancel = isCancelled();
        return const ImportJobOutcome(ok: false, error: '导入已取消');
      },
    );

    expect(service.isRunning, isTrue);
    expect(service.cancelRequested, isFalse);

    service.cancel();
    expect(service.cancelRequested, isTrue);

    gate.complete();
    await running;

    expect(sawCancel, isTrue, reason: '取消标志必须传到导入器');
    expect(service.state.value.phase, ImportJobPhase.failed);
  });

  test('②批量：取消后下一份 start() 不会重置标志（整批能停）', () async {
    final service = makeService();

    // 第一份：跑到一半被取消。
    final gate = Completer<void>();
    final first = service.start(
      sourceName: 'a.sql',
      runner: (onProgress, isCancelled) async {
        await gate.future;
        return ImportJobOutcome(
          ok: false,
          error: isCancelled() ? '导入已取消' : '不该走到这',
        );
      },
    );
    service.cancel();
    gate.complete();
    await first;

    // 第二份：取消是粘性的，一开跑 isCancelled 就是真。
    var sawCancelAtEntry = false;
    await service.start(
      sourceName: 'b.sql',
      runner: (onProgress, isCancelled) async {
        sawCancelAtEntry = isCancelled();
        return const ImportJobOutcome(ok: false, error: '导入已取消');
      },
    );
    expect(sawCancelAtEntry, isTrue, reason: '批量里下一次 start 必须继承取消');
    expect(service.cancelRequested, isTrue);
  });

  test('③clearCancel：新一轮导入不受上一轮的取消影响', () async {
    final service = makeService();
    service.cancel();
    expect(service.cancelRequested, isTrue);

    service.clearCancel();
    expect(service.cancelRequested, isFalse);

    var sawCancel = true;
    await service.start(
      sourceName: 'c.sql',
      runner: (onProgress, isCancelled) async {
        sawCancel = isCancelled();
        return const ImportJobOutcome(ok: true, message: '导入成功');
      },
    );
    expect(sawCancel, isFalse);
    expect(service.state.value.phase, ImportJobPhase.succeeded);
  });

  testWidgets('④进度窗：点取消有反馈，任务落终局后窗自己关掉', (tester) async {
    final job = ValueNotifier<ImportJobState>(
      const ImportJobState(
        phase: ImportJobPhase.running,
        sourceName: 'actress-db-20261125-v3-clean.sql',
        progress: ImportJobProgress(
          kind: 'actress',
          phaseLabel: '正在导入',
          statements: 72885,
          fraction: 0.42,
        ),
      ),
    );
    addTearDown(job.dispose);

    var cancelCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => XpImportProgressDialog(
                    job: job,
                    onCancel: () => cancelCalls++,
                  ),
                ),
                child: const Text('开窗'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('开窗'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('正在导入数据库'), findsOneWidget);
    expect(find.byKey(const ValueKey('xp-import-cancel')), findsOneWidget);

    // 动画在跑：搬运示意的画笔每帧都是新的一支（progress 在变），
    // 这就是「文件从左往右飘」的证据——原来那张图是静态的，刷帧
    // 时画笔对象一直是同一个。
    CustomPaint transfer() => tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(const ValueKey('xp-import-transfer')),
        matching: find.byType(CustomPaint),
      ),
    );
    final painterBefore = transfer().painter;
    await tester.pump(const Duration(milliseconds: 200));
    final painterAfter = transfer().painter;
    expect(identical(painterBefore, painterAfter), isFalse);

    // 点取消：回调立刻发出，按钮变「正在取消…」，剩余时间不再倒数。
    await tester.tap(find.byKey(const ValueKey('xp-import-cancel')));
    await tester.pump();
    expect(cancelCalls, 1);
    expect(find.text('正在取消…'), findsOneWidget);
    expect(find.textContaining('正在取消，等当前这一批'), findsOneWidget);
    expect(find.textContaining('估计剩余时间 ——'), findsOneWidget);

    // 再点没反应（不重复取消）。
    await tester.tap(find.byKey(const ValueKey('xp-import-cancel')));
    await tester.pump();
    expect(cancelCalls, 1);

    // 任务收尾：窗必须自己关掉（原来卡在这里）。
    job.value = const ImportJobState(
      phase: ImportJobPhase.failed,
      sourceName: 'actress-db-20261125-v3-clean.sql',
      error: '女优库：已取消，数据库未改动',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();

    expect(find.text('正在导入数据库'), findsNothing, reason: '终局后进度窗必须自己关');
  });
}
