import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/live_subscriptions.dart';
import 'package:fqapp/services/routed_file_import.dart';
import 'package:fqapp/services/source_registry.dart';

/// intake 内容嗅探分流（2026-12-02）验收：
/// - 插件包（FXPK）/存量 zip（PK）/真二进制（MZ）回 null 走装载器；
/// - py 蜘蛛（含被改名 .exe 的 intake 拷贝件）走站源登记落账；
/// - 无 Spider 的 .py 给蜘蛛口径报错，不被泛化文案吞；
/// - legado JSON 走书源登记；m3u 走直播订阅；
/// - 批量安装（向导链）里分流与装载器各行其道、互不污染；
/// - 投放夹扫描把 .py 列待装（合成 peek），坏 .exe 仍无法识别。
const _videoPy = '''
class Spider:
    def getName(self):
        return "routed-video"
    def homeContent(self, filter):
        return {"class": [{"type_id": "1", "type_name": "电影"}], "list": []}
    def homeVideoContent(self):
        return {"list": []}
    def categoryContent(self, tid, pg, filter, extend):
        return {"list": [], "page": 1, "pagecount": 1, "limit": 20, "total": 0}
    def detailContent(self, ids):
        return {"list": []}
    def searchContent(self, key, quick, pg):
        return {"list": []}
    def playerContent(self, flag, id, vipFlags):
        return {"parse": 0, "url": "https://example.test/a.m3u8", "header": {}}
    def isVideoFormat(self, url):
        return True
    def manualVideoCheck(self):
        return True
    def localProxy(self, param):
        return [200, "text/plain", None, ""]
''';

const _legadoJson =
    '{"bookSourceName": "分流书源", "bookSourceUrl": "https://example.test/", "bookSourceType": 0}';

const _m3u = '''
#EXTM3U
#EXTINF:-1 group-title="央视",CCTV-1
https://example.test/cctv1.m3u8
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  late Directory supportDir;
  late Directory workDir;
  late Directory dropDir;
  final stations = ApkPluginStations.instance;
  final registry = SourceRegistry.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docsDir = await Directory.systemTemp.createTemp('routed_docs');
    supportDir = await Directory.systemTemp.createTemp('routed_support');
    workDir = await Directory.systemTemp.createTemp('routed_work');
    dropDir = await Directory.systemTemp.createTemp('routed_drop');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async {
            switch (call.method) {
              case 'getApplicationDocumentsDirectory':
                return docsDir.path;
              case 'getApplicationSupportDirectory':
                return supportDir.path;
              case 'getTemporaryDirectory':
                return docsDir.path;
              default:
                return null;
            }
          },
        );
    ApkPluginStations.debugSupportDirectoryProvider = () async => supportDir;
    ApkPluginStations.debugDropDirectoryProvider = () async => dropDir;
    stations.debugResetForTest();
    registry.debugResetForTest();
    await LiveSubscriptionStore.instance.load();
  });

  tearDown(() {
    ApkPluginStations.debugSupportDirectoryProvider = null;
    ApkPluginStations.debugDropDirectoryProvider = null;
  });

  Future<File> writeWork(String name, List<int> bytes) async {
    final file = File('${workDir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  group('importRoutedFile 分流判据', () {
    test('FXPK 插件包回 null（归装载器）', () async {
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.py.routedprobe',
        name: '分流探针',
        version: '1.0.0',
        stations: const [],
        payloads: [
          (type: 'py', name: 'probe.py', bytes: utf8.encode(_videoPy)),
        ],
      );
      final file = await writeWork('probe.exe', bytes);
      expect(await importRoutedFile(file), isNull);
    });

    test('PK zip 回 null（归装载器存量通道）', () async {
      final file = await writeWork('old.zip', [0x50, 0x4B, 0x03, 0x04, 1, 2]);
      expect(await importRoutedFile(file), isNull);
    });

    test('真 MZ 二进制回 null（归装载器报不是凡人站点包）', () async {
      final file = await writeWork('real.exe', [
        0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00, 0x04, 0x00,
      ]);
      expect(await importRoutedFile(file), isNull);
    });

    test('py 蜘蛛落站源登记（pyImport 行 + imported_py 落盘）', () async {
      final file = await writeWork('myspider.py', utf8.encode(_videoPy));
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(outcome!.ok, isTrue);
      expect(outcome.kind, RoutedFileKind.py);
      final entries = registry.custom.where(
        (e) => e.kind == SourceKind.pyImport && e.name == 'myspider',
      );
      expect(entries, hasLength(1));
      final stored = File('${supportDir.path}/imported_py/myspider.py');
      expect(await stored.exists(), isTrue);
      expect(await stored.readAsString(), contains('class Spider'));
    });

    test('被改名 .exe 的 py 拷贝件照样按内容分流', () async {
      final file = await writeWork(
        'intake_1796172469030.exe',
        utf8.encode(_videoPy),
      );
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(outcome!.ok, isTrue);
      expect(outcome.kind, RoutedFileKind.py);
    });

    test('没有 class Spider 的 .py 给蜘蛛口径报错', () async {
      final file = await writeWork('bad.py', utf8.encode('print("hello")\n'));
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(outcome!.ok, isFalse);
      expect(outcome.error, contains('class Spider'));
      expect(outcome.error, contains('bad.py'));
    });

    test('legado JSON 走书源登记', () async {
      final file = await writeWork('sources.json', utf8.encode(_legadoJson));
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(outcome!.ok, isTrue);
      expect(outcome.kind, RoutedFileKind.json);
      expect(outcome.name, '分流书源');
    });

    test('m3u 走直播订阅', () async {
      final file = await writeWork('live.m3u', utf8.encode(_m3u));
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(outcome!.ok, isTrue);
      expect(outcome.kind, RoutedFileKind.m3u);
      expect(LiveSubscriptionStore.instance.items, hasLength(1));
      expect(
        LiveSubscriptionStore.instance.items.single.channelCount,
        1,
      );
    });

    test('DS 直播配置包（lives JSON）逐条进同一本订阅账', () async {
      // 形态照仓里 iptv-ccsh-1.1.0.json 实物（name/url/ua/epg）。
      const livesJson = '{"lives": ['
          '{"name": "IPTV 全量", "url": "https://example.test/live.m3u", "ua": ""}, '
          '{"name": "IPTV 精简", "url": "https://example.test/lite.m3u", "ua": ""}'
          ']}';
      LiveSubscriptionStore.fetchTextForTest = (url) async => _m3u;
      try {
        // 订阅账跨用例常驻内存，断言按增量算（前面 m3u 用例的
        // 1 条还在账上）。
        final before = LiveSubscriptionStore.instance.items.length;
        final file = await writeWork(
          'iptv-ccsh.json',
          utf8.encode(livesJson),
        );
        final outcome = await importRoutedFile(file);
        expect(outcome, isNotNull);
        expect(outcome!.ok, isTrue);
        expect(outcome.kind, RoutedFileKind.m3u);
        final added = LiveSubscriptionStore.instance.items.skip(before).toList();
        expect(added, hasLength(2));
        expect(added.every((s) => s.kind == LiveSubscription.kindUrl), isTrue);
        expect(added.map((s) => s.url), [
          'https://example.test/live.m3u',
          'https://example.test/lite.m3u',
        ]);
      } finally {
        LiveSubscriptionStore.fetchTextForTest = null;
      }
    });

    test('lives JSON 订阅全拉不到：回失败、账上零新增', () async {
      const livesJson =
          '{"lives": [{"name": "坏源", "url": "https://example.test/x.m3u"}]}';
      LiveSubscriptionStore.fetchTextForTest = (url) async {
        throw StateError('订阅拉取失败');
      };
      try {
        final before = LiveSubscriptionStore.instance.items.length;
        final file = await writeWork('badlives.json', utf8.encode(livesJson));
        final outcome = await importRoutedFile(file);
        expect(outcome, isNotNull);
        expect(outcome!.ok, isFalse);
        expect(outcome.kind, RoutedFileKind.m3u);
        expect(outcome.error, contains('都没导入成功'));
        expect(LiveSubscriptionStore.instance.items, hasLength(before));
      } finally {
        LiveSubscriptionStore.fetchTextForTest = null;
      }
    });

    test('lives 里没有 http 地址的 JSON 不拦、照旧走原分类', () async {
      const livesJson = '{"lives": [{"name": "空", "url": ""}]}';
      final before = LiveSubscriptionStore.instance.items.length;
      final file = await writeWork('emptylives.json', utf8.encode(livesJson));
      final outcome = await importRoutedFile(file);
      expect(outcome, isNotNull);
      expect(LiveSubscriptionStore.instance.items, hasLength(before));
      // 没被直播路吞掉：结果来自原导入服务（认不出给失败）。
      expect(outcome!.ok, isFalse);
      expect(outcome.kind, isNot(RoutedFileKind.m3u));
    });
  });

  group('installPackagesBatch 向导链分流', () {
    test('py 与真 exe 混批：py 落账、exe 报不是凡人站点包', () async {
      final pyFile = await writeWork('batch_spider.py', utf8.encode(_videoPy));
      final mzFile = await writeWork('batch_real.exe', [
        0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00, 0x04, 0x00,
      ]);
      final results = await stations.installPackagesBatch([pyFile, mzFile]);
      expect(results, hasLength(2));
      expect(results[0].ok, isTrue);
      expect(results[0].name, 'batch_spider');
      expect(results[1].ok, isFalse);
      expect(results[1].error, contains('不是凡人站点包'));
    });
  });

  group('scanDropFolder 投放夹', () {
    test('.py 列待装（合成 peek）、坏 .exe 仍无法识别', () async {
      await File(
        '${dropDir.path}/drop_spider.py',
      ).writeAsString(_videoPy, flush: true);
      await File(
        '${dropDir.path}/broken.exe',
      ).writeAsString('not a package', flush: true);
      final scan = await stations.scanDropFolder();
      final pyEntry = scan.singleWhere((e) => e.fileName == 'drop_spider.py');
      expect(pyEntry.status, ApkDropStatus.pending);
      expect(pyEntry.peek, isNotNull);
      expect(pyEntry.peek!.name, 'drop_spider');
      final badEntry = scan.singleWhere((e) => e.fileName == 'broken.exe');
      expect(badEntry.status, ApkDropStatus.unrecognized);
    });
  });
}
