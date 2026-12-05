/// whos 一键爬取 XP 窗口测试：设置全长在窗口里（模式切换
/// 显隐分组）、上设置下日志、设置持久化恢复、爬取中表单
/// 收起成摘要行＋日志框加高＋页数百分比、标题栏最小化小
/// 条与终局恢复（2026-12-05 两报修复：日志看不见＋按钮
/// 重复，与鸿蒙影视线自修同口径）。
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

double _logBoxHeight(WidgetTester tester) {
  return tester
      .getSize(find.byKey(const ValueKey('whos-crawl-log-box')))
      .height;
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

  testWidgets('选站：拉选窗口点选影视站，按女优模式消失、站点持久化', (tester) async {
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

  testWidgets('爬取中：表单收起成摘要、日志加高、百分比、标题栏最小化与终局恢复', (tester) async {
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
    // 表单整块收起：只剩一行摘要（目标站 · 模式），设置
    // 本体不在树上、不占可视区。
    expect(
      find.byKey(const ValueKey('whos-crawl-run-summary')),
      findsOneWidget,
    );
    expect(find.textContaining('whos · 整站全量'), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-site-name')), findsNothing);
    expect(find.text('按分类爬'), findsNothing);
    // 日志就在窗内直接可见（不用滚）：日志行在、日志框
    // 加高到 250 拿主要可视区；进度固定在下方、百分比在。
    expect(find.text('[影片库] 第 1 页 ✓ 12 条'), findsOneWidget);
    expect(_logBoxHeight(tester), 250);
    expect(find.textContaining('3.0%'), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-cancel')), findsOneWidget);
    expect(find.text('取消爬取'), findsOneWidget);
    // 按钮行没有文字「最小化」「关闭」（只走标题栏）。
    expect(find.text('最小化'), findsNothing);
    expect(find.text('关闭'), findsNothing);

    // 标题栏 — 最小化：窗口收起、小条带进度出现。
    await tester.tap(find.byKey(const ValueKey('whos-crawl-title-minimize')));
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

    // 重新打开窗口：表单原样恢复（站点行回来了、摘要行
    // 不在）、日志框回到未爬高度 170。
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-site-name')), findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-run-summary')), findsNothing);
    expect(_logBoxHeight(tester), 170);
    ImportJobService.instance.dismissResult();
  });

  testWidgets('未爬与终局：钮行无最小化/关闭文字钮，标题栏 ✕ 关窗并销终局账', (tester) async {
    // 注入上一轮的终局（失败）状态：打开窗口应摆结果，
    // 标题栏 ✕ 关窗时一并销账（旧文字「关闭」钮的动作）。
    ImportJobService.instance.state.value = const ImportJobState(
      phase: ImportJobPhase.failed,
      sourceName: whosCrawlJobName,
      error: '网络断了',
    );
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
    expect(find.text('网络断了'), findsOneWidget);
    expect(find.text('最小化'), findsNothing);
    expect(find.text('关闭'), findsNothing);
    expect(find.byKey(const ValueKey('whos-crawl-start')), findsOneWidget);
    expect(_logBoxHeight(tester), 170);

    await tester.tap(find.byKey(const ValueKey('whos-crawl-title-close')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsNothing);
    // 终局账已销：状态回到 idle，下次打开不再摆旧结果。
    expect(ImportJobService.instance.state.value.phase, ImportJobPhase.idle);
  });

  testWidgets('并发线程栏：whos 设置区在位、默认 3、存档值打开恢复', (tester) async {
    // 默认存档 saveDir 为空：窗口算默认保存路径要走原生
    // 通道 fqapp/public_folder，假时钟区里没挂 mock 会永
    // 不回话、_loadSettings 卡住（既有用例靠存档里带
    // saveDir 绕开了这条路）。本例补挂这个通道的 mock。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('fqapp/public_folder'),
          (call) async => '/storage/emulated/0',
        );
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('并发线程'), findsOneWidget);
    final defaultField = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == '3',
    );
    expect(defaultField, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('whos-crawl-title-close')));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }

    await WhosCrawlSettingsStore.save(const WhosCrawlSettings(threadCount: 7));
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    final savedField = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == '7',
    );
    expect(savedField, findsOneWidget);
  });

  testWidgets('爬取中：暂停钮在位、已暂停态翻继续、摘要行带并发线程数', (tester) async {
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
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 摘要行三件齐：目标站 · 模式 · 并发线程数。
    expect(find.textContaining('whos · 整站全量 · 并发 3 线程'), findsOneWidget);
    // 按钮行 [暂停]＋[取消爬取]，未暂停时不显「已暂停」。
    expect(find.byKey(const ValueKey('whos-crawl-pause')), findsOneWidget);
    expect(find.text('暂停'), findsOneWidget);
    expect(find.text('继续'), findsNothing);
    expect(find.textContaining('已暂停'), findsNothing);
    expect(find.byKey(const ValueKey('whos-crawl-cancel')), findsOneWidget);

    // 状态面翻到暂停：钮变「继续」、状态行带「已暂停」。
    whosCrawlStatus.value = const WhosCrawlRunStatus(
      stageLabel: '影片库',
      stageDone: 1,
      stageTotal: 28487,
      pagesDone: 3,
      pagesTotal: 100,
      fraction: 0.03,
      paused: true,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('继续'), findsOneWidget);
    expect(find.text('暂停'), findsNothing);
    expect(find.textContaining('已暂停'), findsOneWidget);
    ImportJobService.instance.dismissResult();
  });

  testWidgets('并发线程栏：苹果CMS 设置区同样在位、存档值打开恢复', (tester) async {
    // 前一例注入的「运行中」状态会残留在任务机单例里
    // （dismissResult 不销运行态），本例要的是设置形态，
    // 先把状态面复位到 idle，免得窗口一打开就是运行态。
    ImportJobService.instance.state.value = const ImportJobState();
    await WhosCrawlSettingsStore.save(
      const WhosCrawlSettings(
        siteId: 'baofengzy',
        mode: WhosCrawlMode.category,
        threadCount: 6,
        saveDir: '/storage/emulated/0/MYTV/db',
      ),
    );
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    // 不许用 pumpAndSettle：按分类模式下分类区带加载转
    // 圈，它永不落定。定步推进——顺带把分类现拉的探活重
    // 试（取页器 2 秒延迟×候选数）排空，免得收尾挂定时器。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
    // 真的切到了影视站（按女优是 whos 专属、不出现）。
    expect(find.textContaining('暴风资源（苹果CMS 通用爬法'), findsOneWidget);
    expect(find.text('按女优爬'), findsNothing);
    // 线程栏对苹果CMS 同样在位，值是存档里的 6（真生效、
    // 不是摆设）：两台跑批器吃同一个 threadCount 设置。
    expect(find.text('并发线程'), findsOneWidget);
    final field = find.byWidgetPredicate(
      (w) => w is TextField && w.controller?.text == '6',
    );
    expect(field, findsOneWidget);
    expect(find.byKey(const ValueKey('whos-crawl-dialog')), findsOneWidget);
  });

  testWidgets('爬取中（苹果CMS）：摘要行带真实线程数、暂停钮在位、已暂停态翻继续', (tester) async {
    await WhosCrawlSettingsStore.save(
      const WhosCrawlSettings(
        siteId: 'baofengzy',
        mode: WhosCrawlMode.full,
        threadCount: 4,
        saveDir: '/storage/emulated/0/MYTV/db',
      ),
    );
    // 注入「爬取中」状态（见文件头注）。
    ImportJobService.instance.state.value = const ImportJobState(
      phase: ImportJobPhase.running,
      sourceName: whosCrawlJobName,
      progress: ImportJobProgress(
        kind: 'site',
        phaseLabel: '列表（暴风资源） 第 1/8 页',
        statements: 0,
        fraction: 0.03,
      ),
    );
    whosCrawlStatus.value = const WhosCrawlRunStatus(
      jobLabel: '暴风资源',
      stageLabel: '列表（暴风资源）',
      stageDone: 1,
      stageTotal: 8,
      pagesDone: 1,
      pagesTotal: 8,
      fraction: 0.03,
    );
    await _pumpHost(tester);
    await tester.tap(find.text('打开'));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 摘要行三件齐：目标站 · 模式 · 并发线程数——苹果CMS
    // 不再缺席，念的是存档里这一轮的真实值 4。
    expect(find.textContaining('暴风资源 · 整站全量 · 并发 4 线程'), findsOneWidget);
    // 按钮行 [暂停]＋[取消爬取]（暂停闸已接苹果CMS 跑批器）。
    expect(find.byKey(const ValueKey('whos-crawl-pause')), findsOneWidget);
    expect(find.text('暂停'), findsOneWidget);
    expect(find.textContaining('已暂停'), findsNothing);

    // 状态面翻到暂停：钮变「继续」、状态行带「已暂停」。
    whosCrawlStatus.value = const WhosCrawlRunStatus(
      jobLabel: '暴风资源',
      stageLabel: '列表（暴风资源）',
      stageDone: 1,
      stageTotal: 8,
      pagesDone: 1,
      pagesTotal: 8,
      fraction: 0.03,
      paused: true,
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('继续'), findsOneWidget);
    expect(find.text('暂停'), findsNothing);
    expect(find.textContaining('已暂停'), findsOneWidget);
    ImportJobService.instance.dismissResult();

    // 收尾排空：窗口开着时后台还在给影视站拉分类（探活
    // 重试带 2 秒延迟定时器），把假时钟推完再结束，免得
    // 挂着 pending timer 被框架判失败（产品真机无此问题）。
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  });
}
