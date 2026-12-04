import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/engine_site_content.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/idj_runtime.dart';
import 'package:fqapp/services/site_health_tracking_client.dart';
import 'package:fqapp/services/source_registry.dart';

/// APK 站点插件产品化验收（批量一期·宿主侧）：.exe 自有格式为主
/// （嗅探/篡改/组包）、zip/APK 存量兼容分支、逐站包多包并存、
/// 同包升级对账、jar 内容寻址共引去重、idj 区段转交与连带卸载、
/// 分区显隐（登记表全集口径）、远程仓库三规矩（静默装新版/
/// 卸载隐藏）、投放夹扫描（MYTV/plugins 注入临时目录）、安装
/// 进度/取消/批量队列。网络与 probe 全用假实现，不真联网；
/// path_provider 通道挂假处理器指到临时目录。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  late Directory supportDir;
  late Directory workDir;
  final stations = ApkPluginStations.instance;
  final registry = SourceRegistry.instance;

  /// probe 假实现：缺省放行；probeFailIds 里的插件抛中文失败。
  final probeFailIds = <String>{};

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docsDir = await Directory.systemTemp.createTemp('apk_plugin_docs');
    supportDir = await Directory.systemTemp.createTemp('apk_plugin_support');
    workDir = await Directory.systemTemp.createTemp('apk_plugin_work');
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
    probeFailIds.clear();
    IdjPluginStore.probeHandler =
        ({
          required String pluginId,
          required String script,
          required Map<String, dynamic> manifest,
        }) async {
          if (probeFailIds.contains(pluginId)) {
            throw IdjPluginFailure('试加载失败：插件缺少 manifest 声明的能力函数：play');
          }
        };
    IdjPluginStore.siteKeyTaken = null;
    IdjPluginStore.onInstalledChanged = null;
    registry.debugResetForTest();
    stations.debugResetForTest();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    ApkPluginStations.debugDropDirectoryProvider = null;
    IdjPluginStore.probeHandler = null;
    for (final dir in [docsDir, supportDir, workDir]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  });

  // ---------- 夹具 ----------

  Map<String, dynamic> pyRow(
    String id,
    String file, {
    String name = '测试PY站',
    String contentType = 'video',
    String zone = 'video',
  }) => {
    'id': id,
    'name': name,
    'zone': zone,
    'contentType': contentType,
    'adult': false,
    'sort': 1,
    'kind': 'pyImport',
    'file': file,
  };

  Map<String, dynamic> jarRow(
    String id,
    String className, {
    String name = '测试JAR站',
    String jarFile = 'shared.jar',
  }) => {
    'id': id,
    'name': name,
    'zone': 'video',
    'contentType': 'video',
    'adult': false,
    'sort': 2,
    'kind': 'jarImport',
    'jarFile': jarFile,
    'className': className,
    'jarMd5': '',
  };

  Future<File> writeFxp(
    String fileName, {
    required String pluginId,
    required String name,
    required String version,
    List<Map<String, dynamic>> stationsRows = const [],
    List<({String type, String name, List<int> bytes})> payloads = const [],
  }) async {
    final bytes = buildFxpPackageBytes(
      pluginId: pluginId,
      name: name,
      version: version,
      stations: stationsRows,
      payloads: payloads,
    );
    final file = File('${workDir.path}/$fileName');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  List<int> zipBytes(Map<String, List<int>> files) {
    final archive = Archive();
    for (final entry in files.entries) {
      archive.addFile(
        ArchiveFile(entry.key, entry.value.length, entry.value),
      );
    }
    return ZipEncoder().encode(archive);
  }

  Future<File> writeZipPackage(
    String fileName, {
    required Map<String, dynamic> manifest,
    required Map<String, List<int>> files,
  }) async {
    final all = <String, List<int>>{
      'assets/stations/manifest.json': utf8.encode(jsonEncode(manifest)),
      ...files,
    };
    final file = File('${workDir.path}/$fileName');
    await file.writeAsBytes(zipBytes(all), flush: true);
    return file;
  }

  const pyBytes = '# fake spider\nclass Spider: pass\n';

  // ---------- 外壳嗅探与校验 ----------

  group('外壳嗅探与 .exe 校验', () {
    test('FXPK 通：单站 py 包安装注册出列', () async {
      final file = await writeFxp(
        'a.exe',
        pluginId: 'com.fanren.plugin.py.testpy',
        name: '测试PY包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_testpy', 'testpy.py')],
        payloads: [(type: 'py', name: 'testpy.py', bytes: utf8.encode(pyBytes))],
      );
      final install = await stations.installFromFile(file);
      expect(install.entries, hasLength(1));
      await registry.load();
      final entry = registry.customById('apk_testpy');
      expect(entry, isNotNull);
      expect(entry!.kind, SourceKind.pyImport);
      expect(entry.extra['apkPluginManaged'], isTrue);
      expect(entry.extra['pluginId'], 'com.fanren.plugin.py.testpy');
      final landed = File(entry.extra['path'] as String);
      expect(await landed.exists(), isTrue);
      expect(await landed.readAsString(), pyBytes);
      final client = await registry.clientFor('apk_testpy');
      expect((client! as SiteHealthTrackingClient).inner,
          isA<PySiteContentClient>());
    });

    test('PK 兼容通：zip 布局存量包（manifest.json）照常装', () async {
      final py = utf8.encode(pyBytes);
      final file = await writeZipPackage(
        'legacy.apk',
        manifest: {
          'pluginId': 'com.fanren.plugin.py.legacy',
          'name': '存量包',
          'version': '1.0.0',
          'filesSha256': {
            'assets/stations/py/legacy.py': sha256.convert(py).toString(),
          },
          'stations': [pyRow('apk_legacy', 'legacy.py')],
        },
        files: {'assets/stations/py/legacy.py': py},
      );
      final install = await stations.installFromFile(file);
      expect(install.entries.single.id, 'apk_legacy');
      expect(registry.customById('apk_legacy'), isNotNull);
    });

    test('乱魔数拒：中文提示、不留行不落盘', () async {
      final file = File('${workDir.path}/junk.exe');
      await file.writeAsBytes(utf8.encode('XXXX-not-a-package-at-all......'));
      await expectLater(
        stations.installFromFile(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('不是凡人站点包'),
          ),
        ),
      );
      expect(registry.customById('apk_testpy'), isNull);
    });

    test('篡改一字节拒装：全文件哈希拦下、不留半成品', () async {
      final file = await writeFxp(
        'tamper.exe',
        pluginId: 'com.fanren.plugin.py.tamper',
        name: '篡改包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_tamper', 'tamper.py')],
        payloads: [(type: 'py', name: 'tamper.py', bytes: utf8.encode(pyBytes))],
      );
      final bytes = await file.readAsBytes();
      bytes[bytes.length - 40] ^= 0xFF; // 载荷区内翻一字节
      await file.writeAsBytes(bytes, flush: true);
      await expectLater(
        stations.installFromFile(file),
        throwsA(isA<FormatException>()),
      );
      expect(registry.customById('apk_tamper'), isNull);
      final dir = await stations.pluginDir('com.fanren.plugin.py.tamper');
      expect(await dir.exists(), isFalse);
    });

    test('未登记哈希拒装：清单漏写 filesSha256 的 zip 包被拒', () async {
      final py = utf8.encode(pyBytes);
      final file = await writeZipPackage(
        'nosha.apk',
        manifest: {
          'pluginId': 'com.fanren.plugin.py.nosha',
          'name': '漏哈希包',
          'version': '1.0.0',
          'stations': [pyRow('apk_nosha', 'nosha.py')],
        },
        files: {'assets/stations/py/nosha.py': py},
      );
      await expectLater(
        stations.installFromFile(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('未登记文件哈希'),
          ),
        ),
      );
    });
  });

  // ---------- PoC 全链移植（真 APK 夹具） ----------

  test('PoC 全链移植：huoyi_poc1.apk 安装→注册→客户端→停用保行→卸载无残留',
      () async {
    final apk = File('../scheme_apk_poc/huoyi_poc1.apk');
    if (!await apk.exists()) {
      markTestSkipped('PoC 夹具不在工地（../scheme_apk_poc/huoyi_poc1.apk）');
      return;
    }
    final install = await stations.installFromFile(apk);
    expect(install.manifest.pluginId, 'com.fanren.plugin.huoyi.poc1');
    expect(install.entries, hasLength(2));

    await registry.load();
    final pyEntry = registry.customById('apk_chaoliu');
    expect(pyEntry, isNotNull);
    expect(pyEntry!.kind, SourceKind.pyImport);
    expect(pyEntry.extra['contentType'], 'video');
    expect(pyEntry.extra['isAdult'], isTrue);
    // jar 走内容寻址共享落盘：jarUrl 指向 _jars/<sha256>.jar。
    const jarId = 'jar:apk:poc1:ZakaMjv011Amns2';
    final jarEntry = registry.customById(jarId);
    expect(jarEntry, isNotNull);
    expect(jarEntry!.extra['className'], 'ZakaMjv011Amns2');
    expect(jarEntry.extra['configId'],
        'apkplugin_com.fanren.plugin.huoyi.poc1');
    expect(jarEntry.extra['md5'], '029005c7ce017dc0a412f2d079a29dab');
    final jarUrl = jarEntry.extra['jarUrl'] as String;
    expect(jarUrl, contains('_jars'));
    expect(
      sha256.convert(await File(jarUrl).readAsBytes()).toString(),
      '6858e0314581ff9f0ff5835cfa43a2443a7bc048f8094ff0b1b10f5f5a44942b',
    );

    expect(apkPluginZoneVisible(registry.custom, 'video'), isTrue);
    expect(apkPluginZoneVisible(registry.custom, 'audio'), isFalse);

    final pyClient = await registry.clientFor('apk_chaoliu');
    expect((pyClient! as SiteHealthTrackingClient).inner,
        isA<PySiteContentClient>());
    final jarClient = await registry.clientFor(jarId);
    expect((jarClient! as SiteHealthTrackingClient).inner,
        isA<JarSiteContentClient>());

    await registry.setCustomEnabled('apk_chaoliu', false);
    await stations.syncIntoRegistry();
    expect(registry.customById('apk_chaoliu')!.enabled, isFalse);
    await registry.setCustomEnabled('apk_chaoliu', true);

    await stations.uninstall('com.fanren.plugin.huoyi.poc1');
    expect(registry.customById('apk_chaoliu'), isNull);
    expect(registry.customById(jarId), isNull);
    expect(await install.installDir.exists(), isFalse);
    expect(await File(jarUrl).exists(), isFalse);
    expect(apkPluginZoneVisible(registry.custom, 'video'), isFalse);
  }, timeout: const Timeout(Duration(minutes: 5)));

  // ---------- 逐包并存 / 升级 / jar 共引 ----------

  group('逐站包：并存、升级对账、jar 共引', () {
    test('多包并存：装 A、B 两包行数之和，卸 A 不伤 B', () async {
      final a = await writeFxp(
        'pa.exe',
        pluginId: 'com.fanren.plugin.py.pa',
        name: 'A包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_pa', 'pa.py')],
        payloads: [(type: 'py', name: 'pa.py', bytes: utf8.encode(pyBytes))],
      );
      final bJar = utf8.encode('shared-jar-bytes');
      final b = await writeFxp(
        'pb.exe',
        pluginId: 'com.fanren.plugin.jar.pb',
        name: 'B包',
        version: '1.0.0',
        stationsRows: [jarRow('jar:apk:pb:SpiderB', 'SpiderB')],
        payloads: [(type: 'jar', name: 'shared.jar', bytes: bJar)],
      );
      await stations.installFromFile(a);
      await stations.installFromFile(b);
      await registry.load();
      final apkRows = registry.custom
          .where((e) => e.extra['apkPluginManaged'] == true)
          .toList();
      expect(apkRows, hasLength(2));
      final bJarPath =
          registry.customById('jar:apk:pb:SpiderB')!.extra['jarUrl'] as String;
      expect(await File(bJarPath).exists(), isTrue);

      await stations.uninstall('com.fanren.plugin.py.pa');
      expect(registry.customById('apk_pa'), isNull);
      expect(registry.customById('jar:apk:pb:SpiderB'), isNotNull);
      expect(await File(bJarPath).exists(), isTrue);
      final client = await registry.clientFor('jar:apk:pb:SpiderB');
      expect((client! as SiteHealthTrackingClient).inner,
          isA<JarSiteContentClient>());
    });

    test('升级对账：同 pluginId v1{X,Y}→v2{Y改名,Z增,X删}，Y 的 enabled 保留',
        () async {
      final v1 = await writeFxp(
        'up1.exe',
        pluginId: 'com.fanren.plugin.py.up',
        name: '升级包',
        version: '1.0.0',
        stationsRows: [
          pyRow('apk_upx', 'upx.py', name: '站X'),
          pyRow('apk_upy', 'upy.py', name: '站Y'),
        ],
        payloads: [
          (type: 'py', name: 'upx.py', bytes: utf8.encode(pyBytes)),
          (type: 'py', name: 'upy.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      await stations.installFromFile(v1);
      await registry.setCustomEnabled('apk_upy', false);

      final v2 = await writeFxp(
        'up2.exe',
        pluginId: 'com.fanren.plugin.py.up',
        name: '升级包',
        version: '2.0.0',
        stationsRows: [
          pyRow('apk_upy', 'upy.py', name: '站Y改名'),
          pyRow('apk_upz', 'upz.py', name: '站Z'),
        ],
        payloads: [
          (type: 'py', name: 'upy.py', bytes: utf8.encode(pyBytes)),
          (type: 'py', name: 'upz.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      final install2 = await stations.installFromFile(v2);
      expect(install2.manifest.version, '2.0.0');
      await registry.load();
      final ids = registry.custom
          .where((e) => e.extra['pluginId'] == 'com.fanren.plugin.py.up')
          .map((e) => e.id)
          .toSet();
      expect(ids, {'apk_upy', 'apk_upz'});
      final y = registry.customById('apk_upy')!;
      expect(y.name, '站Y改名');
      expect(y.enabled, isFalse, reason: '保留站的开关状态不被升级重置');
      expect(y.extra['pluginVersion'], '2.0.0');
    });

    test('jar 共引去重：两包共 jar 只落一份，卸一保留、卸二删净', () async {
      final jar = utf8.encode('one-shared-jar-for-two-packages');
      final hash = sha256.convert(jar).toString();
      Future<File> jarPkg(String pluginId, String stationId, String cls) =>
          writeFxp(
            '$cls.exe',
            pluginId: pluginId,
            name: '$cls 包',
            version: '1.0.0',
            stationsRows: [jarRow(stationId, cls)],
            payloads: [(type: 'jar', name: 'shared.jar', bytes: jar)],
          );
      await stations.installFromFile(
        await jarPkg('com.fanren.plugin.jar.one', 'jar:apk:one:ClsOne', 'ClsOne'),
      );
      await stations.installFromFile(
        await jarPkg('com.fanren.plugin.jar.two', 'jar:apk:two:ClsTwo', 'ClsTwo'),
      );
      await registry.load();
      final shared = await stations.sharedJarFile(hash);
      expect(await shared.exists(), isTrue);
      final jarsDir = shared.parent;
      final jarFiles = await jarsDir
          .list()
          .where((e) => e is File && e.path.endsWith('.jar'))
          .length;
      expect(jarFiles, 1, reason: '同哈希 jar 磁盘只存一份');
      expect(
        registry.customById('jar:apk:one:ClsOne')!.extra['jarUrl'],
        shared.path,
      );
      expect(
        registry.customById('jar:apk:two:ClsTwo')!.extra['jarUrl'],
        shared.path,
      );
      // configId 按包独立（JarBridge 缓存隔离）。
      expect(
        registry.customById('jar:apk:one:ClsOne')!.extra['configId'],
        isNot(registry.customById('jar:apk:two:ClsTwo')!.extra['configId']),
      );

      await stations.uninstall('com.fanren.plugin.jar.one');
      expect(await shared.exists(), isTrue, reason: '还有包引用，jar 保留');
      expect(registry.customById('jar:apk:two:ClsTwo'), isNotNull);
      final client = await registry.clientFor('jar:apk:two:ClsTwo');
      expect((client! as SiteHealthTrackingClient).inner,
          isA<JarSiteContentClient>());

      await stations.uninstall('com.fanren.plugin.jar.two');
      expect(await shared.exists(), isFalse, reason: '无人引用才删净');
    });

    test('单站小包：1 站 jar 包安装注册出列正常', () async {
      final file = await writeFxp(
        'single.exe',
        pluginId: 'com.fanren.plugin.jar.single',
        name: '单站包',
        version: '1.0.0',
        stationsRows: [jarRow('jar:apk:single:OnlySpider', 'OnlySpider')],
        payloads: [
          (type: 'jar', name: 'shared.jar', bytes: utf8.encode('jar-x')),
        ],
      );
      final install = await stations.installFromFile(file);
      expect(install.entries, hasLength(1));
      final accounts = await stations.listInstalled();
      expect(accounts.single.stationCount, 1);
      final client = await registry.clientFor('jar:apk:single:OnlySpider');
      expect(client, isNotNull);
    });
  });

  // ---------- 分区显隐（登记表全集口径） ----------

  group('分区显隐', () {
    test('无插件时影视假、装包后真、卸包后假（判定函数级）', () async {
      await registry.load();
      expect(homeZoneTabVisible(registry.custom, '影视'), isFalse);
      expect(homeZoneTabVisible(registry.custom, '漫画'), isFalse);
      // 恒显分区不依赖站表。
      expect(homeZoneTabVisible(registry.custom, '推荐'), isTrue);
      expect(homeZoneTabVisible(registry.custom, '小说'), isTrue);
      expect(homeZoneTabVisible(registry.custom, '网盘'), isTrue);

      final file = await writeFxp(
        'zone.exe',
        pluginId: 'com.fanren.plugin.py.zone',
        name: '显隐包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_zone', 'zone.py')],
        payloads: [(type: 'py', name: 'zone.py', bytes: utf8.encode(pyBytes))],
      );
      await stations.installFromFile(file);
      expect(homeZoneTabVisible(registry.custom, '影视'), isTrue);
      await stations.uninstall('com.fanren.plugin.py.zone');
      expect(homeZoneTabVisible(registry.custom, '影视'), isFalse);
    });

    test('短剧站只点亮短剧、不点亮影视；停用后两边都灭', () async {
      final file = await writeFxp(
        'drama.exe',
        pluginId: 'com.fanren.plugin.py.drama',
        name: '短剧包',
        version: '1.0.0',
        stationsRows: [
          pyRow(
            'apk_dramaonly',
            'drama.py',
            name: '某短剧站',
            contentType: 'drama',
            zone: 'drama',
          ),
        ],
        payloads: [(type: 'py', name: 'drama.py', bytes: utf8.encode(pyBytes))],
      );
      await stations.installFromFile(file);
      await registry.load();
      expect(homeZoneTabVisible(registry.custom, '短剧'), isTrue);
      expect(homeZoneTabVisible(registry.custom, '影视'), isFalse);
      await registry.setCustomEnabled('apk_dramaonly', false);
      await stations.syncIntoRegistry();
      expect(homeZoneTabVisible(registry.custom, '短剧'), isFalse);
    });
  });

  // ---------- idj 区段 ----------

  group('idj 区段转交', () {
    String missavText() =>
        File('test/fixtures/apk_missav.idjplugin').readAsStringSync();

    Future<File> missavPackage(String fileName) => writeFxp(
      fileName,
      pluginId: 'com.fanren.plugin.idj.missav',
      name: 'MissAV 站点包',
      version: '1.0.0',
      payloads: [
        (
          type: 'idj',
          name: 'missav.idjplugin',
          bytes: utf8.encode(missavText()),
        ),
      ],
    );

    test('只带 idj 的包：转交装入、登记成站、取到 Idj 客户端、影视点亮、卸载连带消失',
        () async {
      final install = await stations.installFromFile(await missavPackage('m.exe'));
      expect(install.entries, isEmpty);
      expect(install.idjResults.single.ok, isTrue);
      expect(install.idjResults.single.pluginId, 'com.idj.ext.missav');
      expect(install.idjBroughtIn, ['com.idj.ext.missav']);

      final store = registry.idjStore;
      final index = await store.readIndex();
      expect(index.containsKey('com.idj.ext.missav'), isTrue);

      await registry.syncIdjPluginSites();
      final row = registry.customById('idj_missav');
      expect(row, isNotNull);
      expect(row!.kind, SourceKind.idjPlugin);
      // 三桥同口径：登记表里只有 idj 行，影视页签也应出现。
      expect(homeZoneTabVisible(registry.custom, '影视'), isTrue);
      final client = await registry.clientFor('idj_missav');
      expect((client! as SiteHealthTrackingClient).inner,
          isA<IdjSiteContentClient>());

      await stations.uninstall('com.fanren.plugin.idj.missav');
      final indexAfter = await store.readIndex();
      expect(indexAfter.containsKey('com.idj.ext.missav'), isFalse);
      expect(registry.customById('idj_missav'), isNull);
      expect(homeZoneTabVisible(registry.custom, '影视'), isFalse);
    });

    test('先前已装同 id 同版本：记先前已装，卸包保留', () async {
      final store = registry.idjStore;
      await store.installBundleText(missavText());
      final install = await stations.installFromFile(await missavPackage('m2.exe'));
      expect(install.idjResults.single.preExisting, isTrue);
      expect(install.idjBroughtIn, isEmpty);
      await stations.uninstall('com.fanren.plugin.idj.missav');
      final index = await store.readIndex();
      expect(index.containsKey('com.idj.ext.missav'), isTrue,
          reason: '用户先前单独装的同 id 插件不许被卸包误删');
      await store.uninstall('com.idj.ext.missav');
    });

    test('先前已装旧版本：转交走覆盖、记本包带入，卸包连带卸载', () async {
      final store = registry.idjStore;
      final decoded = jsonDecode(missavText()) as Map<String, dynamic>;
      (decoded['manifest'] as Map<String, dynamic>)['version'] = '0.9.0';
      await store.installBundleText(jsonEncode(decoded));
      final install = await stations.installFromFile(await missavPackage('m3.exe'));
      expect(install.idjResults.single.ok, isTrue);
      expect(install.idjResults.single.preExisting, isFalse);
      final index = await store.readIndex();
      expect(index['com.idj.ext.missav']!.version, '1.0.0');
      await stations.uninstall('com.fanren.plugin.idj.missav');
      final indexAfter = await store.readIndex();
      expect(indexAfter.containsKey('com.idj.ext.missav'), isFalse);
    });

    test('idj 转交失败与 py 段分开记账：py 照装、失败有中文原因', () async {
      probeFailIds.add('com.idj.ext.missav');
      final file = await writeFxp(
        'mixed.exe',
        pluginId: 'com.fanren.plugin.py.mixed',
        name: '混合包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_mixed', 'mixed.py')],
        payloads: [
          (type: 'py', name: 'mixed.py', bytes: utf8.encode(pyBytes)),
          (
            type: 'idj',
            name: 'missav.idjplugin',
            bytes: utf8.encode(missavText()),
          ),
        ],
      );
      final install = await stations.installFromFile(file);
      expect(registry.customById('apk_mixed'), isNotNull,
          reason: 'idj 段失败不回滚 py 段');
      expect(install.idjResults.single.ok, isFalse);
      expect(install.idjResults.single.error, contains('试加载失败'));
      final index = await registry.idjStore.readIndex();
      expect(index.containsKey('com.idj.ext.missav'), isFalse);
      await stations.uninstall('com.fanren.plugin.py.mixed');
      expect(registry.customById('apk_mixed'), isNull);
    });

    test('包内图标段：落盘并写进登记行 extra[iconPath]', () async {
      final row = pyRow('apk_icon', 'icon.py')..['icon'] = 'icon.png';
      final file = await writeFxp(
        'icon.exe',
        pluginId: 'com.fanren.plugin.py.icon',
        name: '图标包',
        version: '1.0.0',
        stationsRows: [row],
        payloads: [
          (type: 'py', name: 'icon.py', bytes: utf8.encode(pyBytes)),
          (type: 'icon', name: 'icon.png', bytes: const [1, 2, 3, 4]),
        ],
      );
      await stations.installFromFile(file);
      await registry.load();
      final entry = registry.customById('apk_icon')!;
      final iconPath = entry.extra['iconPath'] as String;
      expect(iconPath, endsWith('icons/icon.png'));
      expect(await File(iconPath).exists(), isTrue);
    });
  });

  // ---------- 远程仓库 ----------

  group('远程仓库', () {
    ApkRepoEntry entryFor({
      required String pluginId,
      required String version,
      required List<int> packageBytes,
      String url = 'packages/pkg.exe',
    }) =>
        ApkRepoEntry(
          pluginId: pluginId,
          name: '仓库包',
          version: version,
          url: Uri.parse('https://example.com/repo/$url'),
          sha256: sha256.convert(packageBytes).toString(),
          stations: 1,
        );

    test('索引解析：合法条目相对地址解析、缺字段与非 fxp 不丢条目挂红点、坏 JSON 抛错',
        () {
      final index = parseApkRepoIndex(
        jsonEncode({
          'name': '凡人APK站点插件仓库',
          'plugins': [
            {
              'pluginId': 'com.fanren.plugin.py.chaoliu',
              'name': '潮流AV',
              'version': '1.0.0',
              'url': 'packages/chaoliu.exe',
              'sha256': 'ab12',
              'size': 100,
              'stations': 1,
              'updatedAt': '2026-11-30',
            },
            {
              'pluginId': 'com.fanren.plugin.py.broken',
              'name': '缺哈希',
              'version': '1.0.0',
              'url': 'packages/broken.exe',
            },
            {
              'pluginId': 'com.fanren.plugin.py.foreign',
              'name': '异格式',
              'version': '1.0.0',
              'url': 'packages/foreign.bin',
              'sha256': 'cd34',
              'format': 'zip9',
            },
          ],
        }),
        indexUrl: 'https://example.com/repo/index.json',
      );
      // 2026-12-04 三端统一市场规格（用户 08:42 定版）：条目一律
      // 可见、解析器不许静默丢条目——缺 sha256 登记与声明非 fxp1
      // 格式的条目照常进列表，装不装由红点＋中文原因把关。
      expect(index.entries, hasLength(3));
      final entry = index.entries.first;
      expect(entry.pluginId, 'com.fanren.plugin.py.chaoliu');
      expect(entry.url.toString(), 'https://example.com/repo/packages/chaoliu.exe');
      expect(entry.format, 'fxp1');
      expect(apkRepoEntrySupportedInFanren(entry), isTrue);
      final broken = index.entries[1];
      expect(broken.pluginId, 'com.fanren.plugin.py.broken');
      expect(apkRepoEntrySupportedInFanren(broken), isFalse);
      expect(fanrenBlockReasonOf(broken), contains('缺文件校验信息'));
      final foreign = index.entries[2];
      expect(foreign.pluginId, 'com.fanren.plugin.py.foreign');
      expect(foreign.format, 'zip9');
      expect(apkRepoEntrySupportedInFanren(foreign), isFalse);
      expect(fanrenBlockReasonOf(foreign), contains('fxp1'));
      expect(
        () => parseApkRepoIndex('not json', indexUrl: 'https://x/index.json'),
        throwsA(isA<FormatException>()),
      );
    });

    test('仓库安装：哈希一致装上、哈希不符拒装不留行', () async {
      final pkgBytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.py.repo',
        name: '仓库包',
        version: '1.0.0',
        stations: [pyRow('apk_repo', 'repo.py')],
        payloads: [(type: 'py', name: 'repo.py', bytes: utf8.encode(pyBytes))],
      );
      final repo = ApkPluginRepo(
        packageFetcher: (_) async => pkgBytes,
        stations: stations,
      );
      await repo.installFromRepo(
        entryFor(
          pluginId: 'com.fanren.plugin.py.repo',
          version: '1.0.0',
          packageBytes: pkgBytes,
        ),
      );
      expect(registry.customById('apk_repo'), isNotNull);

      final badRepo = ApkPluginRepo(
        packageFetcher: (_) async => [...pkgBytes, 0],
        stations: stations,
      );
      await expectLater(
        badRepo.installFromRepo(
          entryFor(
            pluginId: 'com.fanren.plugin.py.repo2',
            version: '1.0.0',
            packageBytes: pkgBytes,
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('校验失败'),
          ),
        ),
      );
      expect(registry.customById('apk_repo2'), isNull);
    });

    test('自动装新版判定：高版触发、同版/低版不触发（纯函数）', () {
      expect(
        apkRepoUpdateAvailable(installedVersion: '1.0.0', indexVersion: '1.1.0'),
        isTrue,
      );
      expect(
        apkRepoUpdateAvailable(installedVersion: '1.0.0', indexVersion: '1.0.0'),
        isFalse,
      );
      expect(
        apkRepoUpdateAvailable(installedVersion: '1.2.0', indexVersion: '1.1.0'),
        isFalse,
      );
    });

    test('自动装新版集成：已装 1.0.0 + 索引 1.1.0 → 静默覆盖且 enabled 保留；同版不再触发',
        () async {
      List<int> pkg(String version) => buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.py.auto',
        name: '自动包',
        version: version,
        stations: [pyRow('apk_auto', 'auto.py')],
        payloads: [(type: 'py', name: 'auto.py', bytes: utf8.encode(pyBytes))],
      );
      final v1 = pkg('1.0.0');
      final v11 = pkg('1.1.0');
      var current = v1;
      final repo = ApkPluginRepo(
        packageFetcher: (_) async => current,
        stations: stations,
      );
      await repo.installFromRepo(
        entryFor(
          pluginId: 'com.fanren.plugin.py.auto',
          version: '1.0.0',
          packageBytes: v1,
        ),
      );
      await registry.setCustomEnabled('apk_auto', false);

      current = v11;
      final index = ApkRepoIndex(
        name: '仓库',
        entries: [
          entryFor(
            pluginId: 'com.fanren.plugin.py.auto',
            version: '1.1.0',
            packageBytes: v11,
          ),
        ],
      );
      final updated = await repo.autoUpdateInstalled(index);
      expect(updated, ['com.fanren.plugin.py.auto']);
      final accounts = await stations.listInstalled();
      expect(accounts.single.version, '1.1.0');
      await registry.load();
      expect(registry.customById('apk_auto')!.enabled, isFalse,
          reason: '静默装新版不重置用户开关');
      // 同版再对账不触发。
      expect(await repo.autoUpdateInstalled(index), isEmpty);
    });

    test('启动静默检查：索引拉取失败不抛、返回空清单', () async {
      final repo = ApkPluginRepo(
        indexFetcher: (_) async => throw Exception('网络不通'),
        stations: stations,
      );
      expect(await repo.checkForUpdatesSilently(), isEmpty);
    });

    test('启动静默检查集成：索引高版静默装上；单包下载失败不拦另一包', () async {
      List<int> pkg(String pluginId, String stationId, String version) =>
          buildFxpPackageBytes(
            pluginId: pluginId,
            name: '静默包$stationId',
            version: version,
            stations: [pyRow(stationId, '$stationId.py')],
            payloads: [
              (type: 'py', name: '$stationId.py', bytes: utf8.encode(pyBytes)),
            ],
          );
      final goodV1 = pkg('com.fanren.plugin.py.sil1', 'apk_sil1', '1.0.0');
      final goodV2 = pkg('com.fanren.plugin.py.sil1', 'apk_sil1', '1.1.0');
      final badV1 = pkg('com.fanren.plugin.py.sil2', 'apk_sil2', '1.0.0');
      final badV2 = pkg('com.fanren.plugin.py.sil2', 'apk_sil2', '1.1.0');
      final byUrl = <String, List<int>>{
        'https://example.com/repo/packages/sil1.exe': goodV1,
        'https://example.com/repo/packages/sil2.exe': badV1,
      };
      final repo = ApkPluginRepo(
        indexUrl: 'https://example.com/repo/index.json',
        indexFetcher: (_) async => jsonEncode({
          'name': '仓库',
          'plugins': [
            {
              'pluginId': 'com.fanren.plugin.py.sil1',
              'name': '静默包apk_sil1',
              'version': '1.1.0',
              'url': 'packages/sil1.exe',
              'sha256': sha256.convert(goodV2).toString(),
            },
            {
              'pluginId': 'com.fanren.plugin.py.sil2',
              'name': '静默包apk_sil2',
              'version': '1.1.0',
              'url': 'packages/sil2.exe',
              'sha256': sha256.convert(badV2).toString(),
            },
          ],
        }),
        packageFetcher: (uri) async {
          final bytes = byUrl[uri.toString()];
          if (bytes == null) throw Exception('下载失败');
          return bytes;
        },
        stations: stations,
      );
      await repo.installFromRepo(
        entryFor(
          pluginId: 'com.fanren.plugin.py.sil1',
          version: '1.0.0',
          packageBytes: goodV1,
          url: 'packages/sil1.exe',
        ),
      );
      await repo.installFromRepo(
        entryFor(
          pluginId: 'com.fanren.plugin.py.sil2',
          version: '1.0.0',
          packageBytes: badV1,
          url: 'packages/sil2.exe',
        ),
      );
      // 对账时：sil1 换新版字节，sil2 的下载直接失败。
      byUrl['https://example.com/repo/packages/sil1.exe'] = goodV2;
      byUrl.remove('https://example.com/repo/packages/sil2.exe');

      final updated = await repo.checkForUpdatesSilently();
      expect(updated, ['com.fanren.plugin.py.sil1']);
      final accounts = await stations.listInstalled();
      final versions = {
        for (final account in accounts) account.pluginId: account.version,
      };
      expect(versions['com.fanren.plugin.py.sil1'], '1.1.0');
      expect(versions['com.fanren.plugin.py.sil2'], '1.0.0');
    });

    test('卸载隐藏：卸 v1 后索引 v1 不显示、v2 显示；重装清记录', () async {
      final file = await writeFxp(
        'hide.exe',
        pluginId: 'com.fanren.plugin.py.hide',
        name: '隐藏包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_hide', 'hide.py')],
        payloads: [(type: 'py', name: 'hide.py', bytes: utf8.encode(pyBytes))],
      );
      await stations.installFromFile(file);
      await stations.uninstall('com.fanren.plugin.py.hide');
      final records = await stations.readUninstalledVersions();
      expect(records['com.fanren.plugin.py.hide'], '1.0.0');

      ApkRepoEntry at(String version) => ApkRepoEntry(
        pluginId: 'com.fanren.plugin.py.hide',
        name: '隐藏包',
        version: version,
        url: Uri.parse('https://example.com/hide.exe'),
        sha256: '00',
      );
      expect(
        visibleApkRepoEntries([at('1.0.0')], uninstalledVersions: records),
        isEmpty,
      );
      expect(
        visibleApkRepoEntries([at('2.0.0')], uninstalledVersions: records),
        hasLength(1),
      );
      expect(
        apkRepoEntryHiddenAfterUninstall(
          indexVersion: '1.0.0',
          uninstalledVersion: null,
        ),
        isFalse,
      );

      await stations.installFromFile(file);
      final recordsAfter = await stations.readUninstalledVersions();
      expect(recordsAfter.containsKey('com.fanren.plugin.py.hide'), isFalse);
    });
  });

  // ---------- 投放夹扫描 ----------

  group('投放夹扫描（MYTV/plugins）', () {
    late Directory dropDir;

    Future<File> dropFxp(String fileName, List<int> bytes) async {
      final file = File('${dropDir.path}/$fileName');
      await file.writeAsBytes(bytes, flush: true);
      return file;
    }

    List<int> dropPkg({
      String pluginId = 'com.fanren.plugin.py.drop',
      String name = '投放包',
      String version = '1.0.0',
      String stationId = 'apk_drop',
    }) => buildFxpPackageBytes(
      pluginId: pluginId,
      name: name,
      version: version,
      stations: [pyRow(stationId, 'drop.py')],
      payloads: [(type: 'py', name: 'drop.py', bytes: utf8.encode(pyBytes))],
    );

    setUp(() async {
      dropDir = await Directory.systemTemp.createTemp('apk_plugin_drop');
      ApkPluginStations.debugDropDirectoryProvider = () async => dropDir;
    });

    tearDown(() async {
      ApkPluginStations.debugDropDirectoryProvider = null;
      if (await dropDir.exists()) await dropDir.delete(recursive: true);
    });

    test('新包列待装：只读头出身份、扫描不删文件、点装成功源文件收走且不再列', () async {
      final dropped = await dropFxp('drop.exe', dropPkg());
      final scan = await stations.scanDropFolder();
      expect(scan, hasLength(1));
      final entry = scan.single;
      expect(entry.status, ApkDropStatus.pending);
      expect(entry.peek?.pluginId, 'com.fanren.plugin.py.drop');
      expect(entry.peek?.name, '投放包');
      expect(entry.peek?.version, '1.0.0');
      expect(entry.peek?.stationCount, 1);
      // 只读头不安装、不删原文件。
      expect(registry.customById('apk_drop'), isNull);
      expect(await dropped.exists(), isTrue);
      // 点装走向导同路（批量 + removeSourceOnSuccess）：装成功
      // 源文件被收走、站出列；复扫投放夹已空、不再列它。
      final results = await stations.installPackagesBatch(
        [entry.file],
        removeSourceOnSuccess: true,
      );
      expect(results.single.ok, isTrue);
      expect(results.single.sourceRemoved, isTrue);
      expect(registry.customById('apk_drop'), isNotNull);
      expect(await dropped.exists(), isFalse, reason: '装完源文件消失');
      final rescan = await stations.scanDropFolder();
      expect(rescan, isEmpty);
    });

    test('已装低版 + 投放高版 → 静默自动装新版、enabled 保留', () async {
      final v1 = await writeFxp(
        'drop_v1.exe',
        pluginId: 'com.fanren.plugin.py.drop',
        name: '投放包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_drop', 'drop.py')],
        payloads: [(type: 'py', name: 'drop.py', bytes: utf8.encode(pyBytes))],
      );
      await stations.installFromFile(v1);
      await registry.setCustomEnabled('apk_drop', false);
      final droppedV11 = await dropFxp('drop.exe', dropPkg(version: '1.1.0'));
      final scan = await stations.scanDropFolder();
      expect(scan.single.status, ApkDropStatus.autoUpdated);
      // 自动装新版成功后，投放源文件随即被收走。
      expect(await droppedV11.exists(), isFalse, reason: '装完源文件消失');
      final accounts = await stations.listInstalled();
      expect(accounts.single.version, '1.1.0');
      await registry.load();
      expect(
        registry.customById('apk_drop')?.enabled,
        isFalse,
        reason: '自动装新版保 enabled',
      );
    });

    test('自动装新版失败：源文件保留、标待装带原因、旧版不动', () async {
      final v1 = await writeFxp(
        'drop_v1.exe',
        pluginId: 'com.fanren.plugin.py.drop',
        name: '投放包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_drop', 'drop.py')],
        payloads: [(type: 'py', name: 'drop.py', bytes: utf8.encode(pyBytes))],
      );
      await stations.installFromFile(v1);
      // 高版但载荷被篡改一字节：只读头能过、整包校验在安装时拦下。
      final tampered = dropPkg(version: '1.1.0');
      tampered[tampered.length - 40] ^= 0xFF;
      final dropped = await dropFxp('drop.exe', tampered);
      final scan = await stations.scanDropFolder();
      expect(scan.single.status, ApkDropStatus.pending);
      expect(scan.single.error, isNotNull);
      expect(await dropped.exists(), isTrue, reason: '装失败不删源文件');
      final accounts = await stations.listInstalled();
      expect(accounts.single.version, '1.0.0');
    });

    test('批量装失败不删源文件（收走只对成功生效）', () async {
      final junk = await dropFxp(
        'junk.exe',
        utf8.encode('MZ-not-a-fanren-package......'),
      );
      final results = await stations.installPackagesBatch(
        [junk],
        removeSourceOnSuccess: true,
      );
      expect(results.single.ok, isFalse);
      expect(results.single.sourceRemoved, isFalse);
      expect(await junk.exists(), isTrue);
    });

    test('坏包标无法识别带中文原因、不挡邻包', () async {
      await dropFxp('bad.exe', utf8.encode('NOPE-not-a-package'));
      await dropFxp('good.exe', dropPkg());
      final scan = await stations.scanDropFolder();
      expect(scan, hasLength(2));
      final bad = scan.firstWhere((e) => e.fileName == 'bad.exe');
      expect(bad.status, ApkDropStatus.unrecognized);
      expect(bad.error, isNotNull);
      expect(bad.peek, isNull);
      final good = scan.firstWhere((e) => e.fileName == 'good.exe');
      expect(good.status, ApkDropStatus.pending);
    });

    test('卸载后重扫：投放原文件重新列待装', () async {
      await dropFxp('drop.exe', dropPkg());
      var scan = await stations.scanDropFolder();
      await stations.installFromFile(scan.single.file);
      await stations.uninstall('com.fanren.plugin.py.drop');
      scan = await stations.scanDropFolder();
      expect(scan.single.status, ApkDropStatus.pending);
    });
  });

  // ---------- 进度 / 取消 / 批量 ----------

  group('安装进度、取消与批量队列', () {
    test('进度事件序列：读取→校验→解包→注册→完成，阶段名齐全', () async {
      final file = await writeFxp(
        'prog.exe',
        pluginId: 'com.fanren.plugin.py.prog',
        name: '进度包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_prog', 'prog.py')],
        payloads: [(type: 'py', name: 'prog.py', bytes: utf8.encode(pyBytes))],
      );
      final phases = <ApkInstallPhase>[];
      final labels = <String>[];
      await stations.installFromFile(
        file,
        onProgress: (p) {
          phases.add(p.phase);
          labels.add(p.label);
        },
      );
      expect(phases, [
        ApkInstallPhase.reading,
        ApkInstallPhase.verifying,
        ApkInstallPhase.unpacking,
        ApkInstallPhase.registering,
        ApkInstallPhase.done,
      ]);
      expect(labels, ['读取插件包', '校验包完整性', '解包落盘', '注册站点', '安装完成']);
    });

    test('失败时停在失败阶段并带中文原因', () async {
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.py.prog',
        name: '进度包',
        version: '1.0.0',
        stations: [pyRow('apk_prog', 'prog.py')],
        payloads: [(type: 'py', name: 'prog.py', bytes: utf8.encode(pyBytes))],
      );
      bytes[bytes.length - 40] ^= 0xFF; // 篡改载荷区一字节
      final file = File('${workDir.path}/tampered.exe');
      await file.writeAsBytes(bytes, flush: true);
      final events = <ApkInstallProgress>[];
      await expectLater(
        stations.installFromFile(file, onProgress: events.add),
        throwsA(isA<FormatException>()),
      );
      expect(events.last.phase, ApkInstallPhase.failed);
      expect(events.last.detail, isNotNull);
      expect(
        events.map((e) => e.phase),
        isNot(contains(ApkInstallPhase.unpacking)),
        reason: '校验不过不进解包',
      );
    });

    test('取消在解包后触发：staging 清净、旧版行与文件零变化', () async {
      final v1 = await writeFxp(
        'cancel_v1.exe',
        pluginId: 'com.fanren.plugin.py.cancel',
        name: '取消包',
        version: '1.0.0',
        stationsRows: [pyRow('apk_cancel', 'cancel.py', name: '旧版站')],
        payloads: [
          (type: 'py', name: 'cancel.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      await stations.installFromFile(v1);
      final v2 = await writeFxp(
        'cancel_v2.exe',
        pluginId: 'com.fanren.plugin.py.cancel',
        name: '取消包',
        version: '2.0.0',
        stationsRows: [pyRow('apk_cancel', 'cancel.py', name: '新版站')],
        payloads: [
          (type: 'py', name: 'cancel.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      final token = ApkInstallCancelToken();
      final phases = <ApkInstallPhase>[];
      await expectLater(
        stations.installFromFile(
          v2,
          cancelToken: token,
          onProgress: (p) {
            phases.add(p.phase);
            if (p.phase == ApkInstallPhase.unpacking) token.cancel();
          },
        ),
        throwsA(isA<ApkInstallCancelled>()),
      );
      expect(phases.last, ApkInstallPhase.cancelled);
      // 登记行还是旧版、账目还是 1.0.0、旧版落盘文件还在。
      await registry.load();
      final row = registry.customById('apk_cancel');
      expect(row?.name, '旧版站');
      expect(row?.extra['pluginVersion'], '1.0.0');
      final accounts = await stations.listInstalled();
      expect(accounts.single.version, '1.0.0');
      final root = Directory('${supportDir.path}/apk_plugins');
      final leftovers = await root
          .list(recursive: true)
          .where((e) => e.path.contains('staging'))
          .toList();
      expect(leftovers, isEmpty, reason: '取消后 staging 清净');
    });

    test('批量队列：3 包中第 2 包坏 → 第 3 包照常、计数对', () async {
      Future<File> good(String id, String station) => writeFxp(
        '$id.exe',
        pluginId: 'com.fanren.plugin.py.$id',
        name: '批量$id',
        version: '1.0.0',
        stationsRows: [pyRow(station, '$station.py')],
        payloads: [
          (type: 'py', name: '$station.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      final bad = File('${workDir.path}/batch_bad.exe');
      await bad.writeAsBytes(utf8.encode('XXXXbad'), flush: true);
      final results = await stations.installPackagesBatch([
        await good('b1', 'apk_b1'),
        bad,
        await good('b3', 'apk_b3'),
      ]);
      expect(results, hasLength(3));
      expect(results[0].ok, isTrue);
      expect(results[1].ok, isFalse);
      expect(results[1].error, isNotNull);
      expect(results[2].ok, isTrue, reason: '单包失败不挡后续包');
      expect(registry.customById('apk_b1'), isNotNull);
      expect(registry.customById('apk_b3'), isNotNull);
    });

    test('批量总取消：当前包停、后续包 skipped 不装', () async {
      Future<File> good(String id, String station) => writeFxp(
        '$id.exe',
        pluginId: 'com.fanren.plugin.py.$id',
        name: '批量$id',
        version: '1.0.0',
        stationsRows: [pyRow(station, '$station.py')],
        payloads: [
          (type: 'py', name: '$station.py', bytes: utf8.encode(pyBytes)),
        ],
      );
      final token = ApkInstallCancelToken();
      final results = await stations.installPackagesBatch(
        [await good('c1', 'apk_c1'), await good('c2', 'apk_c2')],
        cancelToken: token,
        onProgress: (index, total, progress) {
          if (progress.phase == ApkInstallPhase.unpacking) token.cancel();
        },
      );
      expect(results, hasLength(2));
      expect(results[0].cancelled, isTrue);
      expect(results[1].skipped, isTrue);
      expect(registry.customById('apk_c1'), isNull);
      expect(registry.customById('apk_c2'), isNull);
    });
  });
}
