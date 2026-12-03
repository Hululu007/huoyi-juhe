/// whos 一键爬取 XP 窗口测试：设置全长在窗口里（模式切换
/// 显隐分组）、上设置下日志、设置持久化恢复、爬取中设置区
/// 置灰＋日志逐条出现＋页数百分比、最小化小条与终局解锁。
///
/// 注：爬取中一态用状态注入驱动——testWidgets 的假时钟区
/// 里发起的真实文件 IO 永不完成，ImportJobService 真跑在
/// 宿主上起不来（环境限制）；服务真跑＋取消真停已由
/// whos_crawl_runner_test 在真实异步区覆盖。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/whos_crawl.dart';
import 'package:fqapp/actress/whos_crawl_service.dart';
import 'package:fqapp/widgets/whos_crawl_face.dart';

Future<void> _pumpHost(WidgetTester tester) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => showWhosCrawlWindow(context),
            child: const Text('打开'),
          ),
        ),
      ),
    ),
  );
}

bool _settingsLocked(WidgetTester tester) {
  final dialog = find.byKey(const ValueKey('whos-crawl-dialog'));
  final locks = tester.widgetList<IgnorePointer>(
    find.descendant(of: dialog, matching: find.byType(IgnorePointer)),
  );
  return locks.any((l) => l.ignoring);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    WhosCrawlFace.minimized.value = false;
    WhosCrawlLogBus.clear();
    whosCrawlStatus.value = const WhosCrawlRunStatus();
    ImportJobService.instance.dismissResult();
    // path_provider 通道 mock（窗口读默认保存路径要用）。
    final support = Directory(
      '${Platform.environment['HOME']}/workspace/'
      'xiuxian_whos_oneclick_20261203/tmp_tests/face_support',
    )..createSync(recursive: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => support.path,
        );
  });

  testWidgets('窗口：设置区在上、日志框在下，模式切换显隐分组', (tester) async {
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('一键爬取'), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-site-name')), findsOneWidget);
    expect(find.textContaining('whos（专用爬法'), findsOneWidget);
    expect(find.text('整站全量'), findsOneWidget);
    expect(find.text('按分类爬'), findsOneWidget);
    expect(find.text('按女优爬'), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-save-dir')), findsOneWidget);
    expect(find.textContaining('日志会打在这里'), findsOneWidget);
    // 默认整站全量：分类勾选与女优输入都不显。
    expect(find.text('影片库'), findsNothing);
    expect(find.text('女优名'), findsNothing);

    await tester.tap(find.text('按分类爬'));
    await tester.pumpAndSettle();
    expect(find.text('影片库'), findsOneWidget);
    expect(find.text('排行榜'), findsOneWidget);
    expect(find.text('帧探索'), findsOneWidget);
    expect(find.text('专题'), findsOneWidget);

    await tester.tap(find.text('按女优爬'));
    await tester.pumpAndSettle();
    expect(find.text('女优名'), findsOneWidget);
    expect(find.text('影片库'), findsNothing);
  });

  testWidgets('选站：拉选窗口点选影视站，按女优模式消失、站点持久化', (
    tester,
  ) async {
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('按女优爬'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('whos-crawl-pick-site')));
    await tester.pumpAndSettle();
    expect(find.text('选择站点（都是已有爬法的站）'), findsOneWidget);
    // 拉选清单里有 whos 与资源站，拉选窗里没有填网址的入口。
    expect(find.text('暴风资源'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextField),
      ),
      findsNothing,
    );

    await tester.tap(find.text('暴风资源'));
    await tester.pumpAndSettle();
    expect(find.textContaining('暴风资源（苹果CMS 通用爬法'), findsOneWidget);
    // 影视站没有「按女优」模式（whos 专属）。
    expect(find.text('按女优爬'), findsNothing);
    expect(find.text('整站全量'), findsOneWidget);
    expect(find.text('按分类爬'), findsOneWidget);

    // 站点选择已持久化。
    final saved = await WhosCrawlSettingsStore.load();
    expect(saved.siteId, 'baofengzy');

    // 分类现拉在测试环境取不到（HttpClient 被测试框架
    // 挡下）：把重试的假时钟推完，窗口不许卡死。
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
  });

  testWidgets('设置持久化：打开窗口就是上次的样子', (tester) async {
    await WhosCrawlSettingsStore.save(
      const WhosCrawlSettings(
        mode: WhosCrawlMode.actress,
        actressName: '星冬香',
        actressPageLimit: 3,
        saveDir: '/storage/emulated/0/MYTV/db',
      ),
    );
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final nameField = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == '星冬香',
    );
    expect(nameField, findsOneWidget);
    expect(find.text('实际保存到：/storage/emulated/0/MYTV/db'), findsOneWidget);
  });

  testWidgets('爬取中：设置区置灰、日志逐条、百分比、最小化与解锁', (
    tester,
  ) async {
    // 注入「爬取中」状态（见文件头注）。
    ImportJobService.instance.state.value = const ImportJobState(
      phase: ImportJobPhase.running,
      sourceName: whosCrawlJobName,
      progress: ImportJobProgress(
        kind: 'videos',
        phaseLabel: '影片库 第 1/28487 页',
        statements: 0,
        fraction: 0.03,
      ),
    );
    whosCrawlStatus.value = const WhosCrawlRunStatus(
      stageLabel: '影片库',
      stageDone: 1,
      stageTotal: 28487,
      pagesDone: 3,
      pagesTotal: 100,
      fraction: 0.03,
    );
    WhosCrawlLogBus.add('[影片库] 第 1 页 ✓ 12 条');

    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
    expect(_settingsLocked(tester), isTrue);
    expect(find.text('[影片库] 第 1 页 ✓ 12 条'), findsOneWidget);
    expect(find.textContaining('3.0%'), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-cancel')), findsOneWidget);

    // 最小化：窗口收起、小条带进度出现。
    await tester.ensureVisible(find.text('最小化'));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.text('最小化'));
    // 退场动画要几帧才把窗口移出树。
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(WhosCrawlFace.minimized.value, isTrue);
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsNothing);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Stack(children: [WhosCrawlStrip()])),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('whos 爬取中 3%'), findsOneWidget);

    // 任务终局（失败/取消同态）：小条变终局提示，关掉后消失。
    ImportJobService.instance.state.value = const ImportJobState(
      phase: ImportJobPhase.failed,
      sourceName: whosCrawlJobName,
      error: '已取消',
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('whos 爬取失败'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('whos-crawl-strip-close')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const ValueKey('whos-crawl-strip')), findsNothing);

    // 重新打开窗口：设置区已解锁。
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
    expect(_settingsLocked(tester), isFalse);
    ImportJobService.instance.dismissResult();
  });
}
