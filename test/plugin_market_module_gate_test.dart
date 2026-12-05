// 市场装/卸模块 → 门控即时刷新接线验收（2026-12-05 修复批）。
//
// 背景：门控 load 带缓存、RootShell 只在启动时读一次。此前
// 市场装/卸模块后没人刷新门控，会话内装完底栏不出页签、
// 卸完也不收。本文件钉死接线：经 PluginMarketStore 装上
// 合成模块包后，**不手动调门控**，ActressModuleGate 自己
// 就显页签；卸载后自己收。
//
// 仓库用替身（downloadToTempFile 直接交本地文件），模块包
// 是合成 FXP 包，安装器/账/门控全走真路。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/builtin_stations.dart';
import 'package:fqapp/services/module_install.dart';
import 'package:fqapp/services/plugin_market_store.dart';
import 'package:fqapp/services/source_file_intake.dart';
import 'package:fqapp/services/source_registry.dart';

class _FakeRepo extends ApkPluginRepo {
  _FakeRepo(this.file);

  final File file;

  @override
  Future<File> downloadToTempFile(ApkRepoEntry entry) async => file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final registry = SourceRegistry.instance;
  final gate = ActressModuleGate.instance;

  late Directory docsDir;
  late Directory supportDir;
  late Directory moduleRoot;
  late Directory downloadDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docsDir = await Directory.systemTemp.createTemp('gate_docs');
    supportDir = await Directory.systemTemp.createTemp('gate_support');
    moduleRoot = await Directory.systemTemp.createTemp('gate_modules');
    downloadDir = await Directory.systemTemp.createTemp('gate_download');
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
    ApkPluginStations.instance.debugResetForTest();
    BuiltinStations.instance.debugResetForTest();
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
    for (final dir in [docsDir, supportDir, moduleRoot, downloadDir]) {
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {
        // 后台残余 IO 未落定：临时目录留给系统清，不算失败。
      }
    }
  });

  test('市场装模块后页签当场出现、卸后当场消失（不手动调门控）', () async {
    // 基线：账空，门控已按启动口径读过一次——页签不显。
    await gate.load(force: true);
    expect(gate.showsActressTab, isFalse);

    final bytes = buildFxpPackageBytes(
      pluginId: 'com.fanren.plugin.module.actress',
      name: '演员库',
      version: '1.0.0',
      module: {'id': 'actress'},
      payloads: [
        (
          type: 'module',
          name: 'module.json',
          bytes: utf8.encode(
            jsonEncode({
              'id': 'actress',
              'name': '演员库',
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
    // 下载替身交的文件须独占一个目录：store 装完会把文件
    // 所在目录整删（与真下载临时目录同口径）。
    final packageFile = File('${downloadDir.path}/actress.exe');
    await packageFile.writeAsBytes(bytes, flush: true);

    final repoEntry = ApkRepoEntry(
      pluginId: 'com.fanren.plugin.module.actress',
      name: '演员库',
      version: '1.0.0',
      url: Uri.parse('https://example.invalid/actress.exe'),
      sha256: '',
    );
    final entry = MarketEntry(
      key: 'repo:com.fanren.plugin.module.actress',
      name: '演员库',
      version: '1.0.0',
      categoryLabel: '模块',
      route: MarketEntryRoute.modulePackage,
      usable: true,
      repoEntry: repoEntry,
    );
    final store = PluginMarketStore(repo: _FakeRepo(packageFile));

    final installed = await store.install(entry);
    expect(installed.ok, isTrue, reason: installed.message);
    // 没人再调 gate.load：store 装完自己刷了门控。
    expect(gate.installed, isTrue);
    expect(gate.version, '1.0.0');
    expect(gate.showsActressTab, isTrue);

    final removed = await store.uninstall(entry);
    expect(removed.ok, isTrue, reason: removed.message);
    expect(gate.installed, isFalse);
    expect(gate.showsActressTab, isFalse);
    // 卸载走安装器全链（摘源＋销账），账面已清。
    expect(await FxpModuleInstaller.ledger(), isEmpty);
    // 卸载触发内置对账要物化全量内置资产，整机繁忙时
    // 默认 30 秒不够，放宽到 5 分钟（活体例同口径）。
  }, timeout: const Timeout(Duration(minutes: 5)));
}
