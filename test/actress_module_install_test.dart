// 演员库模块包消费链活体验收（2026-12-05 修复批）。
//
// 背景：老树此前没有模块包消费端——市场对 .module. 条目
// 一律判死、装载器见 module 载荷再抛，用户点「🔞演员库」
// 只能看到「不支持」。本文件钉死修复后的行为：
//
// 1. 真索引建条目：演员库模块条目由 blocked 转 modulePackage
//    可装、分类归「模块」；数据库包/索引数据包分流不回退。
// 2. 真模块包全链：装前 seed_missav 是内置种子行 → 装模块
//    后同 id 恰好一行且是模块行（文件内容＝模块包里的
//    missav.py）、clientFor 取得到 py 客户端、已装账在位、
//    落盘文件齐；再跑一程内置对账（模拟重启）不回退、不
//    双行；卸载后内置种子行被对账补回。
// 3. 真索引数据包经仓库流式下载（本地 HTTP 服务分块慢发）
//    装通：数据文件落盘带清单，链不回退。
// 4. 真数据库包仍能被装载器解析（data 载荷＋清单在位）。
// 5. 合成包解析器回归：未知模块/缺声明/清单对不上/载荷
//    篡改逐项给中文原因；站点链对 module 载荷的拒装保留。
//
// 真包来自诊断批证据目录（可用环境变量 FANREN_LIVE_EVIDENCE
// 覆盖）；证据不在时第 1–4 组自动跳过，第 5 组恒跑。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/index_data_store.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/builtin_stations.dart';
import 'package:fqapp/services/engine_site_content.dart';
import 'package:fqapp/services/module_install.dart';
import 'package:fqapp/services/plugin_market_store.dart';
import 'package:fqapp/services/site_health_tracking_client.dart';
import 'package:fqapp/services/source_registry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final evidenceDir = Directory(
    Platform.environment['FANREN_LIVE_EVIDENCE'] ??
        '/home/hatch/workspace/xiuxian_actress_install_diag_20261205/evidence',
  );
  File evidence(String name) => File('${evidenceDir.path}/$name');
  final hasEvidence =
      evidence('index_live.json').existsSync() &&
      evidence('actress.exe').existsSync() &&
      evidence('actress_index_data.exe').existsSync() &&
      evidence('actress_db.exe').existsSync();

  final registry = SourceRegistry.instance;
  final stations = ApkPluginStations.instance;

  late Directory docsDir;
  late Directory supportDir;
  late Directory moduleRoot;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docsDir = await Directory.systemTemp.createTemp('module_docs');
    supportDir = await Directory.systemTemp.createTemp('module_support');
    moduleRoot = await Directory.systemTemp.createTemp('module_root');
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
    registry.debugResetForTest();
    stations.debugResetForTest();
    BuiltinStations.instance.debugResetForTest();
    // 内置站走真资产文件（相对包根读盘）：真 manifest＋真
    // py 文件经真物化路落盘，与真机同形态。
    BuiltinStations.debugAssetLoader = (asset) => File(asset).readAsString();
    BuiltinStations.debugAssetBytesLoader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    BuiltinStations.debugSupportDirectoryProvider = () async => supportDir;
    FxpModuleInstaller.debugRootProvider = () async => moduleRoot;
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    BuiltinStations.debugAssetLoader = null;
    BuiltinStations.debugAssetBytesLoader = null;
    BuiltinStations.debugSupportDirectoryProvider = null;
    BuiltinStations.instance.debugResetForTest();
    FxpModuleInstaller.debugRootProvider = null;
    for (final dir in [docsDir, supportDir, moduleRoot]) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        // 后台残余 IO 未落定：临时目录留给系统清，不算失败。
      }
    }
  });

  group('真索引＋真包活体', () {
    test('真索引建条目：模块判绿归「模块」类、另两件分流不回退', () async {
      final text = await evidence('index_live.json').readAsString();
      final index = parseApkRepoIndex(text, indexUrl: apkPluginRepoIndexUrl);
      final entries = buildMarketEntries(index);
      MarketEntry byId(String pluginId) => entries.singleWhere(
        (e) => e.repoEntry?.pluginId == pluginId,
      );
      final module = byId('com.fanren.plugin.module.actress');
      expect(module.route, MarketEntryRoute.modulePackage);
      expect(module.usable, isTrue);
      expect(module.blockReason, isEmpty);
      expect(module.categoryLabel, '模块');
      final db = byId('com.fanren.plugin.data.actress_db');
      expect(db.route, MarketEntryRoute.dbPackage);
      expect(db.usable, isTrue);
      final data = byId('com.fanren.plugin.data.actress_index');
      expect(data.route, MarketEntryRoute.stationPackage);
      expect(data.usable, isTrue);
    });

    test('真模块包全链：判死转可装、登记在位、对账不回退、卸载补回内置', () async {
      // 装前：seed_missav/seed_chaoliu 是内置种子行。
      await registry.load();
      final builtinMissav = registry.customById('seed_missav');
      expect(builtinMissav, isNotNull);
      expect(builtinMissav!.extra['builtinManaged'], isTrue);
      expect(builtinMissav.extra['internal'], isTrue);

      final packageBytes = await evidence('actress.exe').readAsBytes();
      final parsed = parseFxpModulePackage(packageBytes);
      expect(parsed.moduleId, 'actress');
      expect(parsed.moduleFiles, [
        'module.json',
        'py/missav.py',
        'py/chaoliu.py',
      ]);

      final result = await FxpModuleInstaller.installFromBytes(packageBytes);
      expect(result.sources, 2);
      expect(result.files, 3);

      // 已装账在位。
      final ledger = await FxpModuleInstaller.ledger();
      final record = ledger['com.fanren.plugin.module.actress'];
      expect(record, isNotNull);
      expect(record!.moduleId, 'actress');
      expect(record.sourceIds, ['seed_missav', 'seed_chaoliu']);

      // 落盘文件齐。
      final dir = await FxpModuleInstaller.moduleDir(
        'com.fanren.plugin.module.actress',
      );
      expect(await File('${dir.path}/module.json').exists(), isTrue);
      expect(await File('${dir.path}/py/missav.py').exists(), isTrue);
      expect(await File('${dir.path}/py/chaoliu.py').exists(), isTrue);

      // 登记在位：同 id 恰好一行、是模块行、文件内容就是
      // 模块包里的 missav.py、internal 标记继承自内置行。
      final rows = registry.custom
          .where((e) => e.id == 'seed_missav')
          .toList();
      expect(rows.length, 1);
      final row = rows.single;
      expect(row.extra['moduleManaged'], isTrue);
      expect(
        row.extra['modulePluginId'],
        'com.fanren.plugin.module.actress',
      );
      expect(row.extra['internal'], isTrue);
      final landedPy = await File(row.extra['path'] as String).readAsString();
      final packagePy = utf8.decode(
        parsed.files['$fxpModuleDir/py/missav.py']!,
      );
      // 登记口径与 addPyImport 一致：源码 trim 后落盘（模块
      // 包 missav.py 尾部带空白），比对按 trim 后文本。
      expect(landedPy, packagePy.trim());
      expect(landedPy, contains('class Spider'));
      expect(
        registry.customById('seed_chaoliu')?.extra['moduleManaged'],
        isTrue,
      );

      // 演员库取站口真接通：clientFor 拿得到 py 客户端
      // （clientFor 恒包一层健康追踪壳，内层是 py 客户端）。
      final client = await registry.clientFor('seed_missav');
      expect(client, isNotNull);
      expect(client, isA<SiteHealthTrackingClient>());
      expect(
        (client! as SiteHealthTrackingClient).inner,
        isA<PySiteContentClient>(),
      );

      // 再跑一程内置对账（模拟重启对账）：模块行不被内置
      // 行顶掉、不出双行。
      await BuiltinStations.instance.syncBuiltinStations();
      final rowsAfter = registry.custom
          .where((e) => e.id == 'seed_missav')
          .toList();
      expect(rowsAfter.length, 1);
      expect(rowsAfter.single.extra['moduleManaged'], isTrue);

      // 卸载：摘源＋删目录＋销账，内置种子行被对账补回。
      final removed = await FxpModuleInstaller.uninstall(
        'com.fanren.plugin.module.actress',
      );
      expect(removed, 2);
      expect(await FxpModuleInstaller.ledger(), isEmpty);
      expect(await dir.exists(), isFalse);
      expect(registry.customById('seed_missav')?.extra['moduleManaged'],
          isNot(true));
      final restored = registry.customById('seed_missav');
      expect(restored, isNotNull);
      expect(restored!.extra['builtinManaged'], isTrue);
      expect(
        registry.custom.where((e) => e.id == 'seed_missav').length,
        1,
      );
      // 没装过再卸回 -1。
      expect(
        await FxpModuleInstaller.uninstall(
          'com.fanren.plugin.module.actress',
        ),
        -1,
      );
      // 本例要跑全量内置物化（约 41MB 资产），整机繁忙时
      // 默认 30 秒不够，放宽到 5 分钟（流式例同）。
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('真索引数据包经流式下载装通（本地服务分块慢发）', () async {
      final packageBytes = await evidence(
        'actress_index_data.exe',
      ).readAsBytes();
      final indexText = await evidence('index_live.json').readAsString();
      final index = parseApkRepoIndex(
        indexText,
        indexUrl: apkPluginRepoIndexUrl,
      );
      final liveEntry = index.byPluginId(
        'com.fanren.plugin.data.actress_index',
      )!;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final subscription = server.listen((request) async {
        request.response.statusCode = 200;
        request.response.contentLength = packageBytes.length;
        // 分 24 块慢发：整包 http.get 的 60 秒总超时口径下
        // 慢网会误报失败，流式路只认停滞超时、应稳稳下完。
        const chunks = 24;
        final step = (packageBytes.length / chunks).ceil();
        for (var i = 0; i < packageBytes.length; i += step) {
          final end = i + step > packageBytes.length
              ? packageBytes.length
              : i + step;
          request.response.add(packageBytes.sublist(i, end));
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        await request.response.close();
      });
      try {
        final entry = ApkRepoEntry(
          pluginId: liveEntry.pluginId,
          name: liveEntry.name,
          version: liveEntry.version,
          url: Uri.parse(
            'http://${server.address.host}:${server.port}/pkg.exe',
          ),
          sha256: liveEntry.sha256,
          size: liveEntry.size,
          stations: liveEntry.stations,
          updatedAt: liveEntry.updatedAt,
          format: liveEntry.format,
          category: liveEntry.category,
        );
        // 默认构造（不注入取数）＝生产流式路。flutter_test
        // 默认把 HttpClient 换成回 400 的假实现，这里临时
        // 还原真实现才能连上本地服务（测后恢复）。
        final previousOverrides = HttpOverrides.current;
        HttpOverrides.global = null;
        final ApkPluginInstall install;
        try {
          install = await ApkPluginRepo().installFromRepo(entry);
        } finally {
          HttpOverrides.global = previousOverrides;
        }
        expect(install.manifest.pluginId, entry.pluginId);
        expect(install.manifest.dataFiles.length, 4);
        final dataDir = await ActressIndexDataStore.dataDirectory();
        for (final name in ActressIndexDataStore.dataFileNames) {
          expect(
            await File('${dataDir.path}/$name').exists(),
            isTrue,
            reason: name,
          );
        }
      } finally {
        await subscription.cancel();
        await server.close(force: true);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('真数据库包仍可解析（data 载荷与清单在位）', () async {
      final parsed = parseFxpPackage(
        await evidence('actress_db.exe').readAsBytes(),
      );
      expect(parsed.manifest.pluginId, 'com.fanren.plugin.data.actress_db');
      expect(parsed.manifest.dataFiles.length, 1);
      expect(
        parsed.manifest.dataFiles.single.file,
        'actress_library_slim.db.gz',
      );
    });
  }, skip: hasEvidence ? false : '诊断证据包不在本机，跳过真包活体组');

  group('模块解析器回归（合成包）', () {
    List<int> syntheticModule({
      String pluginId = 'com.fanren.plugin.module.actress',
      String moduleId = 'actress',
      String jsonId = 'actress',
      bool withDeclaration = true,
    }) {
      return buildFxpPackageBytes(
        pluginId: pluginId,
        name: '测试模块',
        version: '1.0.0',
        module: withDeclaration ? {'id': moduleId} : null,
        payloads: [
          (
            type: 'module',
            name: 'module.json',
            bytes: utf8.encode(
              jsonEncode({
                'id': jsonId,
                'name': '测试模块',
                'sources': [
                  {'file': 'py/demo.py', 'name': '演示源'},
                ],
              }),
            ),
          ),
          (
            type: 'module',
            name: 'py/demo.py',
            bytes: utf8.encode('# demo spider\nclass Spider:\n    pass\n'),
          ),
        ],
      );
    }

    test('合成模块包装通：源登记＋账在位', () async {
      final result = await FxpModuleInstaller.installFromBytes(
        syntheticModule(),
      );
      expect(result.sources, 1);
      expect(result.files, 2);
      final row = registry.customById('seed_demo');
      expect(row, isNotNull);
      expect(row!.extra['moduleManaged'], isTrue);
      final ledger = await FxpModuleInstaller.ledger();
      expect(
        ledger['com.fanren.plugin.module.actress']?.sourceIds,
        ['seed_demo'],
      );
    });

    test('未知模块 id：解析期给中文原因', () {
      expect(
        () => parseFxpModulePackage(syntheticModule(moduleId: 'nope')),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('暂不支持的模块'),
          ),
        ),
      );
    });

    test('缺 module 声明：给中文原因', () {
      expect(
        () => parseFxpModulePackage(syntheticModule(withDeclaration: false)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('缺少 module.id 声明'),
          ),
        ),
      );
    });

    test('module.json 与头部对不上：拒装', () async {
      await expectLater(
        FxpModuleInstaller.installFromBytes(syntheticModule(jsonId: 'other')),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('对不上'),
          ),
        ),
      );
    });

    test('载荷被篡改：逐段哈希拦下', () {
      final bytes = syntheticModule();
      final tampered = [...bytes];
      tampered[tampered.length - 40] ^= 0xFF;
      expect(
        () => parseFxpModulePackage(tampered),
        throwsA(isA<FormatException>()),
      );
    });

    test('站点链对 module 载荷的拒装保留（误入给明确原因）', () {
      expect(
        () => parseFxpPackage(syntheticModule()),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('模块包，凡人影视不支持安装'),
          ),
        ),
      );
    });
  });
}
