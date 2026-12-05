// 插件化瘦身步骤 2 装载器验收（数据包＋直播包＋市场过滤）。
//
// 钉死五件事：
// 1. 数据包（data 载荷）能装、落盘带 sha 清单，女优库三加载器
//    随即走数据路出真数据；卸载后数据路干净消失、账目无残留。
// 2. 数据包白名单：名单外 pluginId 带 data 载荷拒装给中文原因。
// 3. 直播包（m3u 载荷/liveM3u 行）能装，组装成直播源进
//    LiveSources.builtin，频道表能从落盘文件解析；远程行
//    （无载荷、homeUrl 直链）同样能装能组装；卸载后源消失。
// 4. 模块包载荷误入站点链仍给明确中文原因（模块正路在
//    module_install 的消费链）；市场条目全列——module 命名
//    空间 2026-12-05 起判绿可装、hiker 命名空间仍红点给原因。
// 5. 重启恢复：清内存账后从 installed.json 恢复数据包/直播包
//    账目，直播源按磁盘账重组装。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/index_data_store.dart';
import 'package:fqapp/actress/jav_code_meta.dart';
import 'package:fqapp/actress/whos_json_index.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/services/unified_video_categories.dart';

Uint8List gzipped(String text) =>
    Uint8List.fromList(gzip.encode(utf8.encode(text)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  late Directory supportDir;
  late Directory workDir;
  final stations = ApkPluginStations.instance;
  final registry = SourceRegistry.instance;

  const catalogText = 'AAA-001||数据标题||http://pic/d.jpg||http://play/d.m3u8';
  const mapText = 'AAA-001||数据女优';
  const metaText = 'AAA-001||数据标题||数据别名||2021||数据导演||数据厂商||数据女优||';
  const categoriesText =
      '{"categories":{},"tags":{},"sites_without_categories":[],'
      '"site_count":42,"total_site_count":42}';

  List<int> buildDataPackage({String pluginId = ActressIndexDataStore.packageId}) {
    return buildFxpPackageBytes(
      pluginId: pluginId,
      name: '女优库数据包',
      version: '1.0.0',
      payloads: [
        (type: 'data', name: ActressIndexDataStore.catalogFileName, bytes: gzipped(catalogText)),
        (type: 'data', name: ActressIndexDataStore.mapFileName, bytes: gzipped(mapText)),
        (type: 'data', name: ActressIndexDataStore.codeMetaFileName, bytes: gzipped(metaText)),
        (type: 'data', name: ActressIndexDataStore.categoriesFileName, bytes: utf8.encode(categoriesText)),
      ],
    );
  }

  Future<File> writePackage(String name, List<int> bytes) async {
    final file = File('${workDir.path}/$name');
    await file.writeAsBytes(bytes, flush: true);
    return file;
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    docsDir = await Directory.systemTemp.createTemp('apk_data_docs');
    supportDir = await Directory.systemTemp.createTemp('apk_data_support');
    workDir = await Directory.systemTemp.createTemp('apk_data_work');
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
    LiveSources.pluginSources = [];
    WhosJsonIndex.invalidateCache();
    JavCodeMeta.invalidateCache();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    LiveSources.pluginSources = [];
    WhosJsonIndex.invalidateCache();
    JavCodeMeta.invalidateCache();
    for (final dir in [docsDir, supportDir, workDir]) {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  });

  group('数据包', () {
    test('装包落盘带清单，三加载器走数据路出真数据', () async {
      final file = await writePackage('actress_data.exe', buildDataPackage());
      final install = await stations.installFromFile(file);
      expect(install.manifest.dataFiles.length, 4);

      // 落盘形态：data/ 四件 + data_manifest.json。
      final dataDir = await ActressIndexDataStore.dataDirectory();
      for (final name in ActressIndexDataStore.dataFileNames) {
        expect(await File('${dataDir.path}/$name').exists(), isTrue, reason: name);
      }
      expect(
        await File('${dataDir.path}/${ActressIndexDataStore.manifestFileName}').exists(),
        isTrue,
      );

      // 数据路出真数据（条数/字段对得上包内样本）。
      final whosBytes = await ActressIndexDataStore.readWhosBytes();
      expect(whosBytes, isNotNull);
      final index = await WhosJsonIndex.instance;
      expect(index.codeCount, 1);
      expect(index.castForCode('AAA-001'), ['数据女优']);
      expect(index.videoForCode('AAA-001')?.title, '数据标题');
      final meta = await JavCodeMeta.instance;
      expect(meta.metaForCode('AAA-001')?.director, '数据导演');
      final categories = await loadUnifiedVideoCategories();
      expect(categories.siteCount, 42);

      // 账目：数据包在已装列表里，文件名清单齐。
      final accounts = await stations.listInstalled();
      final account = accounts.singleWhere(
        (a) => a.pluginId == ActressIndexDataStore.packageId,
      );
      expect(account.dataFiles, ActressIndexDataStore.dataFileNames);
    });

    test('卸载后数据路消失、账目无残留', () async {
      final file = await writePackage('actress_data.exe', buildDataPackage());
      await stations.installFromFile(file);
      expect(await ActressIndexDataStore.readWhosBytes(), isNotNull);

      await stations.uninstall(ActressIndexDataStore.packageId);
      expect(await ActressIndexDataStore.readWhosBytes(), isNull);
      final dataDir = await ActressIndexDataStore.dataDirectory();
      expect(await dataDir.exists(), isFalse);
      final accounts = await stations.listInstalled();
      expect(
        accounts.where((a) => a.pluginId == ActressIndexDataStore.packageId),
        isEmpty,
      );
    });

    test('白名单外的数据包拒装，给中文原因', () async {
      final file = await writePackage(
        'evil_data.exe',
        buildDataPackage(pluginId: 'com.fanren.plugin.data.evil'),
      );
      await expectLater(
        stations.installFromFile(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('不在已知数据包名单内'),
          ),
        ),
      );
    });

    test('载荷被篡改 → 整包校验失败拒装', () async {
      final bytes = buildDataPackage();
      // 篡改最后一个载荷区字节（尾 32B 是全文件哈希，篡改它
      // 前面的载荷字节会先撞载荷 sha，再撞全文件哈希）。
      bytes[bytes.length - 40] = bytes[bytes.length - 40] ^ 0xFF;
      final file = await writePackage('tampered.exe', bytes);
      await expectLater(
        stations.installFromFile(file),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('直播包', () {
    test('文件行直播包装后组装成直播源，频道表能解析', () async {
      const m3uText = '#EXTM3U\n#EXTINF:-1,频道一\nhttp://x/1.m3u8\n'
          '#EXTINF:-1,频道二\nhttp://x/2.m3u8\n';
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.live.testzb',
        name: '测试直播',
        version: '1.0.0',
        stations: [
          {
            'id': 'm3u_testzb',
            'name': '测试直播',
            'zone': 'live',
            'contentType': 'live',
            'adult': false,
            'sort': 1,
            'kind': 'liveM3u',
            'file': 'test.m3u',
            'homeUrl': '',
            'ext': '',
          },
        ],
        payloads: [
          (type: 'm3u', name: 'test.m3u', bytes: utf8.encode(m3uText)),
        ],
      );
      final file = await writePackage('testzb.exe', bytes);
      await stations.installFromFile(file);

      final source = LiveSources.pluginSources.single;
      expect(source.id, 'm3u_testzb');
      expect(source.endpoint, endsWith('/live/test.m3u'));
      expect(LiveSources.builtin.map((s) => s.id), contains('m3u_testzb'));
      final channels = await LiveSources.loadBuiltinListChannels(source);
      expect(channels.map((c) => c.title), ['频道一', '频道二']);

      await stations.uninstall('com.fanren.plugin.live.testzb');
      expect(LiveSources.pluginSources, isEmpty);
    });

    test('远程行直播包（无载荷）能装能组装', () async {
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.live.testremote',
        name: '远程直播',
        version: '1.0.0',
        stations: [
          {
            'id': 'remote_m3u',
            'name': '远程直播',
            'zone': 'live',
            'contentType': 'live',
            'adult': false,
            'sort': 2,
            'kind': 'liveM3u',
            'file': '',
            'homeUrl': 'https://example.com/live.m3u',
            'ext': '',
          },
        ],
        payloads: const [],
      );
      final file = await writePackage('testremote.exe', bytes);
      await stations.installFromFile(file);
      final source = LiveSources.pluginSources.single;
      expect(source.id, 'remote_m3u');
      expect(source.endpoint, 'https://example.com/live.m3u');
    });
  });

  group('鸿蒙专用包与市场过滤', () {
    test('module 载荷给明确中文原因', () async {
      final bytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.module.actress',
        name: '演员库',
        version: '1.0.0',
        payloads: [
          (type: 'module', name: 'module.json', bytes: utf8.encode('{}')),
        ],
      );
      final file = await writePackage('module.exe', bytes);
      await expectLater(
        stations.installFromFile(file),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('模块包，凡人影视不支持安装'),
          ),
        ),
      );
    });

    test('市场可见条目全列、可装判定与原因钉死（module 判绿、hiker 仍红点）', () {
      // 2026-12-03 20:47 定版：装不了的条目不再摘掉，改可见
      // ＋红点、点开给中文原因（fanrenBlockReasonOf）。
      // 2026-12-05 口径变更：模块消费链回贴后 .module. 条目
      // 判绿可装（认不认由模块安装器按模块 id 白名单在装时
      // 判）；.hiker. 仍无消费端、保持红点。
      ApkRepoEntry entry(String pluginId) => ApkRepoEntry(
        pluginId: pluginId,
        name: pluginId,
        version: '1.0.0',
        url: Uri.parse('https://example.com/x.exe'),
        sha256: 'ab',
      );
      final all = [
        entry('com.fanren.plugin.module.actress'),
        entry('com.fanren.plugin.module.hiker'),
        entry('com.fanren.plugin.hiker.huangguo'),
        entry('com.fanren.plugin.py.chaoliu'),
        entry(ActressIndexDataStore.packageId),
        entry('com.fanren.plugin.live.zhubo'),
      ];
      final visible = visibleApkRepoEntries(
        all,
        uninstalledVersions: const {},
      );
      expect(visible.map((e) => e.pluginId), all.map((e) => e.pluginId));
      expect(apkRepoEntrySupportedInFanren(all[0]), isTrue);
      expect(fanrenBlockReasonOf(all[0]), isEmpty);
      expect(apkRepoEntrySupportedInFanren(all[1]), isTrue);
      expect(fanrenBlockReasonOf(all[1]), isEmpty);
      expect(fanrenBlockReasonOf(all[2]), contains('海阔规则包，凡人影视不支持安装'));
      expect(apkRepoEntrySupportedInFanren(all[3]), isTrue);
      expect(fanrenBlockReasonOf(all[3]), isEmpty);
      expect(apkRepoEntrySupportedInFanren(all[4]), isTrue);
    });
  });

  group('重启恢复', () {
    test('清内存账后从 installed.json 恢复数据包与直播包账目', () async {
      final dataFile = await writePackage('actress_data.exe', buildDataPackage());
      await stations.installFromFile(dataFile);
      const m3uText = '#EXTM3U\n#EXTINF:-1,频道一\nhttp://x/1.m3u8\n';
      final liveBytes = buildFxpPackageBytes(
        pluginId: 'com.fanren.plugin.live.testzb',
        name: '测试直播',
        version: '1.0.0',
        stations: [
          {
            'id': 'm3u_testzb',
            'name': '测试直播',
            'zone': 'live',
            'contentType': 'live',
            'adult': false,
            'sort': 1,
            'kind': 'liveM3u',
            'file': 'test.m3u',
            'homeUrl': '',
            'ext': '',
          },
        ],
        payloads: [
          (type: 'm3u', name: 'test.m3u', bytes: utf8.encode(m3uText)),
        ],
      );
      final liveFile = await writePackage('testzb.exe', liveBytes);
      await stations.installFromFile(liveFile);

      // 模拟重启：清内存账与组装结果，只剩磁盘账。
      stations.debugResetForTest();
      LiveSources.pluginSources = [];

      final accounts = await stations.listInstalled();
      final dataAccount = accounts.singleWhere(
        (a) => a.pluginId == ActressIndexDataStore.packageId,
      );
      expect(dataAccount.dataFiles, ActressIndexDataStore.dataFileNames);
      final liveAccount = accounts.singleWhere(
        (a) => a.pluginId == 'com.fanren.plugin.live.testzb',
      );
      expect(liveAccount.liveSources.single.id, 'm3u_testzb');
      expect(liveAccount.liveSources.single.fileName, 'test.m3u');

      await stations.refreshPluginLiveSources();
      final source = LiveSources.pluginSources.single;
      expect(source.id, 'm3u_testzb');
      expect(source.endpoint, endsWith('/live/test.m3u'));
      // 数据路不依赖内存账：落盘文件＋清单还在就能读。
      expect(await ActressIndexDataStore.readWhosBytes(), isNotNull);
    });
  });
}
