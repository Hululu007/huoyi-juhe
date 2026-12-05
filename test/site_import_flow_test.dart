import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/local_file_import.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';
import 'package:fqapp/widgets/site_import_flow.dart';

/// 切站弹窗 + 钮导入分流（2026-11-29 本批，照魔蚁形态）：
/// 分流框两路、远程「添加接口」框的渲染/空提交/拉取失败中文
/// 提示、远程可达配置整批登记（服务层）、本地多选的进度回调
/// 与逐个登记 + 汇总 + 新站 id（服务层），以及重开弹窗的
/// focusSiteId 滚动定位。
const _videoPy = '''
class Spider:
    def getName(self):
        return "flow-video"
    def homeContent(self, filter):
        return {"class": [{"type_id": "1", "type_name": "电影"}], "list": []}
    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": "https://example.test/a.m3u8", "header": {}}
''';

/// 本地 TVBox 配置：一个接口站 + 一个内联规则的 XBPQ 站
/// （与 local_file_import_test 同款夹具）。
const _tvboxJson = '''
{"sites": [
  {"key": "a1", "name": "接口站", "api": "https://example.test/api.php"},
  {"key": "x1", "name": "规则站", "api": "csp_XBPQ", "ext": "{\\"base\\": \\"https://example.test/\\", \\"cateUrl\\": \\"https://example.test/cate\\"}"}
]}
''';

/// 直通覆盖：createHttpClient 走基类实现（真客户端），供
/// runZoned 绕开测试绑定的 HTTP 替身。
class _RealHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    SourceRegistry.instance.debugResetForTest();
    temp = await Directory.systemTemp.createTemp('site_import_flow_');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') {
        return temp.path;
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });
    const pyChannel = MethodChannel('juhe/pybridge');
    messenger.setMockMethodCallHandler(pyChannel, (call) async {
      if (call.method == 'status') {
        return jsonEncode({'available': false});
      }
      if (call.method == 'validate') {
        return jsonEncode({
          'ok': true,
          'hasSpider': true,
          'missing': [],
          'error': '',
        });
      }
      return null;
    });
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pyChannel, null);
    });
  });

  tearDown(() async {
    if (await temp.exists()) await temp.delete(recursive: true);
  });

  group('服务层：本地多选（进度/逐个登记/汇总/新站 id）', () {
    test('好坏混合一批：进度逐个回调、好站立刻登记、坏文件只记不中断', () async {
      final progress = <String>[];
      final batch = await LocalFileImportService.instance.importPickedFiles(
        [
          (name: 'good.py', bytes: utf8.encode(_videoPy), error: null),
          (name: 'bad.txt', bytes: utf8.encode('hello world'), error: null),
        ],
        onProgress: (index, total, fileName) {
          progress.add('$index/$total:$fileName');
        },
      );
      expect(progress, ['0/2:good.py', '1/2:bad.txt']);
      expect(batch.successCount, 1);
      expect(batch.failureCount, 1);
      expect(batch.results.last.error, contains('无法识别'));
      expect(batch.summaryText, contains('成功 1 个，失败 1 个'));
      // 好站已登记且 id 进结果（调用方靠它重开弹窗落区定位）。
      expect(batch.importedSiteIds.length, 1);
      final registered = SourceRegistry.instance.customById(
        batch.importedSiteIds.single,
      );
      expect(registered, isNotNull);
      expect(registered!.name, 'good');
    });
  });

  group('服务层：远程配置整批登记', () {
    test('可达配置 URL：整批展开登记，子站带 remoteConfigId', () async {
      // 测试绑定的 HTTP 替身是 zone 级覆盖（全局摘不掉）：在
      // runZoned 里换回真客户端，才能真拉本地服务器。
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) {
        if (request.uri.path == '/missing.json') {
          request.response
            ..statusCode = 404
            ..close();
          return;
        }
        request.response
          ..statusCode = 200
          ..headers.set('content-type', 'application/json; charset=utf-8')
          ..add(utf8.encode(_tvboxJson))
          ..close();
      });
      await HttpOverrides.runZoned(
        () async {
          final url = 'http://127.0.0.1:${server.port}/config.json';
          final parent = await SourceRegistry.instance.addRemoteJson(
            '测试配置',
            url,
          );
          expect(parent.detail, contains('已展开 2 个站'));
          final children = [
            for (final e in SourceRegistry.instance.custom)
              if (e.extra['remoteConfigId'] == parent.id) e,
          ];
          expect(
            children.map((e) => e.name),
            containsAll(['接口站', '规则站']),
          );
          // 拉不到（404）→ 中文原因，不静默。
          await expectLater(
            SourceRegistry.instance.addRemoteJson(
              '坏配置',
              'http://127.0.0.1:${server.port}/missing.json',
            ),
            throwsA(
              isA<StateError>().having(
                (e) => e.message,
                'message',
                contains('拉取失败：HTTP 404'),
              ),
            ),
          );
        },
        // 不能写 HttpClient()：工厂会回到本回调自递归爆栈；
        // 走直通覆盖的基类实现建真客户端。
        createHttpClient: (context) =>
            _RealHttpOverrides().createHttpClient(context),
      );
    });
  });

  group('分流框与远程框（界面）', () {
    Widget host(void Function(SiteImportFlowResult) onDone) {
      return MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () async {
                  onDone(await runSiteImportFlow(context));
                },
                child: const Text('开始导入流'),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('分流框：两路都在、副标题对、取消返回空结果', (tester) async {
      SiteImportFlowResult? result;
      await tester.pumpWidget(host((r) => result = r));
      await tester.tap(find.text('开始导入流'));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-import-route-dialog')),
        findsOneWidget,
      );
      expect(find.text('导入本地文件'), findsOneWidget);
      expect(find.text('从手机里选 .py/.json/.html 文件，可多选批量导入'), findsOneWidget);
      expect(find.text('添加远程配置'), findsOneWidget);
      expect(find.text('填 TVBox 配置地址或选本地配置文件'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('site-import-route-cancel')));
      await tester.pumpAndSettle();
      expect(result, isNotNull);
      expect(result!.hasImported, isFalse);
    });

    testWidgets('远程框：三口齐全、空提交给中文错且不关框', (tester) async {
      await tester.pumpWidget(host((_) {}));
      await tester.tap(find.text('开始导入流'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('site-import-route-remote')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-import-remote-dialog')),
        findsOneWidget,
      );
      expect(find.text('配置名称（选填）'), findsOneWidget);
      expect(find.text('接口地址'), findsOneWidget);
      expect(find.text('选择本地文件'), findsOneWidget);
      expect(find.text('支持在线配置链接或本地 JSON 文件'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('site-import-remote-submit')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-import-remote-dialog')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('site-import-remote-error')),
        findsOneWidget,
      );
      expect(find.text('填一个配置地址，或选一个本地配置文件'), findsOneWidget);
    });

    testWidgets('远程框：提交失败给中文原因且不关框（不露英文原文）', (
      tester,
    ) async {
      await tester.pumpWidget(host((_) {}));
      // 先把登记表 load 预热（addRemoteJson 开头会 await load，
      // 其中的真实文件 IO 在 widget 测试的假时钟里完不成，先在
      // runAsync 里跑完，之后 load 直接返回、校验同步抛错）。
      await tester.runAsync(() => SourceRegistry.instance.load());
      await tester.tap(find.text('开始导入流'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('site-import-route-remote')));
      await tester.pumpAndSettle();
      // 非 http 地址：登记表同步抛中文 StateError（不走网络，
      // 结果确定）——验提交接线、中文原因、框不关三件事。
      await tester.enterText(
        find.byKey(const ValueKey('site-import-remote-url')),
        'notaurl',
      );
      await tester.tap(find.byKey(const ValueKey('site-import-remote-submit')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('site-import-remote-dialog')),
        findsOneWidget,
      );
      final error = find.byKey(const ValueKey('site-import-remote-error'));
      expect(error, findsOneWidget);
      expect(
        tester.widget<Text>(error).data,
        contains('需要以 http 开头'),
      );
    });
  });

  group('重开弹窗定位', () {
    testWidgets('focusSiteId：深位站卡被滚进可视区', (tester) async {
      final entries = <SiteGridEntry>[
        for (var i = 0; i < 30; i++)
          (
            id: 'imp_$i',
            name: '导入站$i',
            zone: SiteGridZone.import,
            group: SiteGridGroup.video,
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Center(
                child: ElevatedButton(
                  onPressed: () => showSiteGridDialog(
                    context: context,
                    sites: entries,
                    initialZone: SiteGridZone.import,
                    focusSiteId: 'imp_29',
                  ),
                  child: const Text('打开切站'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开切站'));
      await tester.pumpAndSettle();
      final tile = find.byKey(const ValueKey('site-grid-row-imp_29'));
      expect(tile, findsOneWidget);
      final dialogRect = tester.getRect(
        find.byKey(const ValueKey('site-grid-dialog')),
      );
      final tileRect = tester.getRect(tile);
      // 被定位滚动后，目标卡应落在弹窗可视范围内（未滚动时它在
      // 弹窗下方一千多像素处）。
      expect(dialogRect.overlaps(tileRect), isTrue);
    });
  });
}
