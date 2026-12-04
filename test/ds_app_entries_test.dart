import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/ds_app_installer.dart';
import 'package:fqapp/services/ds_resource_packs.dart';
import 'package:fqapp/widgets/plugin_zone_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// DS 应用插件适配（2026-12-03）：仓库索引里 DS 登记格式的
/// app 条目按载荷实质定兼容——apk 型绿点可点装（下载→md5
/// 校验→系统安装器），import/server/source 型红点可见、点开
/// 只出中文原因不出安装动作；env 类目收为红点、原因指路引擎
/// 区（2026-12-04 三端统一市场规格）；DS 侧下架条目照旧不摆。夹具
/// 字段形态照 2026-12-03 实拉的现行 index（id/md5/type/
/// category/pkg/delisted）逐项对齐。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const indexUrl = 'https://example.com/repo/index.json';

  // widget 点装测里 aigw 的假包字节与其登记 md5 必须对得上。
  final fakeApkBytes = utf8.encode('fake-apk-for-widget');
  final fakeApkMd5 = md5.convert(fakeApkBytes).toString();

  // 资源包 widget 测的微型真 zip（登记文件＋2 个游戏文件）。
  final nesZipBytes = ZipEncoder().encode(
    Archive()
      ..addFile(ArchiveFile('source.json', 2, utf8.encode('{}')))
      ..addFile(ArchiveFile('game/nes/a.nes', 3, utf8.encode('rom')))
      ..addFile(ArchiveFile('game/nes/b.nes', 3, utf8.encode('rom'))),
  );
  final nesZipMd5 = md5.convert(nesZipBytes).toString();

  String fixtureIndex() {
    Map<String, Object?> ds(
      String id,
      String type, {
      String name = '',
      String version = '1.0.0',
      String? url,
      String md5 = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      int size = 1024,
      String? pkg,
      bool delisted = false,
      String category = 'app',
    }) => {
      'id': id,
      'name': name.isEmpty ? id : name,
      'version': version,
      'type': type,
      'category': category,
      'url': url ?? 'packages/$id-$version.apk',
      'md5': md5,
      'size': size,
      'pkg': ?pkg,
      if (delisted) 'delisted': true,
    };
    return jsonEncode({
      'name': '凡人APK站点插件仓库',
      'plugins': [
        {
          'pluginId': 'com.fanren.plugin.py.chaoliu',
          'name': '潮流AV',
          'version': '1.0.0',
          'url': 'packages/chaoliu.exe',
          'format': 'fxp1',
          'sha256': 'b' * 64,
          'size': 2048,
          'stations': 1,
        },
        ds(
          'aigw',
          'apk',
          name: 'AI 聚合网关',
          version: '2.2.0',
          url: 'packages/aigw-2.2.0.apk',
          md5: fakeApkMd5,
          pkg: 'dev.aigw.app',
          size: 1608166,
        ),
        ds(
          'idmplus',
          'apk',
          name: 'IDM+ 下载器',
          version: '18.2',
          url: 'https://github.com/hjdhnx/dsplayer-plugin/releases/'
              'download/idmplus-18.2/idmplus-18.2-CN.apk',
          pkg: 'idm.internet.download.manager.plus',
        ),
        ds('bundle', 'apk', name: '插件整合包', delisted: true),
        ds('mtmanager', 'apk', name: 'MT管理器', delisted: true),
        ds('frp', 'import', name: 'frp 内网穿透'),
        ds('danmu', 'server', name: '弹幕 API'),
        ds('catlib', 'source', name: 'catLib 引擎库包'),
        ds('demo-sources', 'source', name: '演示源包'),
        ds('nes-games', 'source', name: 'NES 经典游戏合集', md5: nesZipMd5),
        ds('iptv-ccsh', 'live', name: 'IPTV 直播源', delisted: true),
        ds('py-engine', 'apk', name: '环境诱饵', category: 'env'),
      ],
    });
  }

  group('DS 条目解析与兼容判定', () {
    test('app 全类型解析、env 收为红点、fxp 条目不串', () {
      final index = parseApkRepoIndex(fixtureIndex(), indexUrl: indexUrl);
      expect(index.entries.map((e) => e.pluginId), [
        'com.fanren.plugin.py.chaoliu',
      ]);
      // 2026-12-04 三端统一市场规格：env 类目不再被解析器静默
      // 丢弃，照常进列表挂红点、原因指路引擎区。
      expect(index.dsEntries.map((e) => e.id), [
        'aigw',
        'idmplus',
        'bundle',
        'mtmanager',
        'frp',
        'danmu',
        'catlib',
        'demo-sources',
        'nes-games',
        'iptv-ccsh',
        'py-engine',
      ]);
      final envEntry = index.dsEntries.last;
      expect(envEntry.id, 'py-engine');
      expect(envEntry.usable, isFalse);
      expect(envEntry.blockReason, contains('引擎插件'));
    });

    test('绿点＝apk 型＋两条游戏资源包；红点原因逐类钉死', () {
      final index = parseApkRepoIndex(fixtureIndex(), indexUrl: indexUrl);
      final byId = {for (final e in index.dsEntries) e.id: e};
      expect(byId['aigw']!.usable, isTrue);
      expect(byId['idmplus']!.usable, isTrue);
      // 游戏资源包按 id 圈定判绿（同 type 的源码包仍红）。
      expect(byId['nes-games']!.usable, isTrue);
      expect(byId['nes-games']!.isGamePack, isTrue);
      expect(byId['aigw']!.isGamePack, isFalse);
      expect(byId['frp']!.blockReason, contains('服务宿主'));
      expect(byId['danmu']!.blockReason, contains('Node/PHP'));
      expect(byId['catlib']!.blockReason, contains('QJS'));
      expect(byId['demo-sources']!.blockReason, contains('Web 源桥'));
      for (final id in ['frp', 'danmu', 'catlib', 'demo-sources']) {
        expect(byId[id]!.usable, isFalse, reason: id);
      }
    });

    test('可见列表摘下架、留红绿、env 红点在列；URL 相对按索引目录解析、绝对原样', () {
      final index = parseApkRepoIndex(fixtureIndex(), indexUrl: indexUrl);
      final visible = visibleDsMarketEntries(index.dsEntries);
      expect(visible.map((e) => e.id), [
        'aigw',
        'idmplus',
        'frp',
        'danmu',
        'catlib',
        'demo-sources',
        'nes-games',
        'py-engine',
      ]);
      final byId = {for (final e in index.dsEntries) e.id: e};
      expect(
        byId['aigw']!.url.toString(),
        'https://example.com/repo/packages/aigw-2.2.0.apk',
      );
      expect(
        byId['idmplus']!.url.toString(),
        startsWith('https://github.com/hjdhnx/'),
      );
      expect(byId['aigw']!.pkg, 'dev.aigw.app');
    });
  });

  group('DsAppInstaller', () {
    late Directory supportDir;
    final apkBytes = utf8.encode('fake-apk-bytes');
    late String goodMd5;

    DsMarketEntry entry({String md5Override = ''}) => DsMarketEntry(
      id: 'aigw',
      name: 'AI 聚合网关',
      version: '2.2.0',
      url: Uri.parse('https://example.com/repo/packages/aigw-2.2.0.apk'),
      md5: md5Override.isEmpty ? goodMd5 : md5Override,
      compat: DsEntryCompat.usable,
    );

    setUp(() async {
      supportDir = await Directory.systemTemp.createTemp('ds_app_installer');
      goodMd5 = md5.convert(apkBytes).toString();
    });

    tearDown(() async {
      if (await supportDir.exists()) {
        await supportDir.delete(recursive: true);
      }
    });

    test('md5 对得上：落盘 ds_apps/<id>.apk 并调起安装器', () async {
      String? launchedPath;
      final installer = DsAppInstaller(
        bytesFetcher: (uri) async => apkBytes,
        installLauncher: (path) async {
          launchedPath = path;
          return null;
        },
        supportDirProvider: () async => supportDir,
      );
      final failure = await installer.downloadAndLaunchInstall(entry());
      expect(failure, isNull);
      expect(launchedPath, '${supportDir.path}/ds_apps/aigw.apk');
      expect(await File(launchedPath!).readAsBytes(), apkBytes);
    });

    test('md5 不符：中文拒装、不落文件、不调安装器', () async {
      var launches = 0;
      final installer = DsAppInstaller(
        bytesFetcher: (uri) async => apkBytes,
        installLauncher: (path) async {
          launches++;
          return null;
        },
        supportDirProvider: () async => supportDir,
      );
      await expectLater(
        installer.downloadAndLaunchInstall(
          entry(md5Override: 'cccccccccccccccccccccccccccccccc'),
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('校验失败'),
          ),
        ),
      );
      expect(launches, 0);
      expect(
        await File('${supportDir.path}/ds_apps/aigw.apk').exists(),
        isFalse,
      );
    });

    test('桥侧回错（授权未开）原样透传给调用方', () async {
      final installer = DsAppInstaller(
        bytesFetcher: (uri) async => apkBytes,
        installLauncher: (path) async => (
          code: 'install_permission',
          message: '请先允许本应用安装未知应用，然后回来重新点安装',
        ),
        supportDirProvider: () async => supportDir,
      );
      final failure = await installer.downloadAndLaunchInstall(entry());
      expect(failure?.code, 'install_permission');
      expect(failure?.message, contains('安装未知应用'));
    });
  });

  group('仓库区段红绿点', () {
    late Directory supportDir;
    final launched = <String>[];

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      supportDir = await Directory.systemTemp.createTemp('ds_app_section');
      ApkPluginStations.debugSupportDirectoryProvider = () async => supportDir;
      ApkPluginStations.instance.debugResetForTest();
      launched.clear();
    });

    tearDown(() async {
      ApkPluginStations.debugSupportDirectoryProvider = null;
      ApkPluginStations.instance.debugResetForTest();
      if (await supportDir.exists()) {
        await supportDir.delete(recursive: true);
      }
    });

    Future<void> pumpSection(
      WidgetTester tester, {
      DsResourcePackStore? resourceStore,
    }) async {
      tester.view.devicePixelRatio = 3.0;
      tester.view.physicalSize = const Size(1080, 2400);
      addTearDown(tester.view.reset);
      final repo = ApkPluginRepo(
        indexFetcher: (uri) async => fixtureIndex(),
        packageFetcher: (uri) async => const [],
      );
      final installer = DsAppInstaller(
        bytesFetcher: (uri) async => fakeApkBytes,
        installLauncher: (path) async {
          launched.add(path);
          return null;
        },
        supportDirProvider: () async => supportDir,
      );
      await tester.runAsync(() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: ApkPluginRepoSection(
                  repo: repo,
                  dsInstaller: installer,
                  resourceStore: resourceStore,
                  onChanged: () {},
                ),
              ),
            ),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('红点条目可见、点开只出原因不出安装动作；绿点点装调安装器', (
      tester,
    ) async {
      await pumpSection(tester);
      expect(tester.takeException(), isNull);

      // 红绿都在架上，下架的 bundle 不摆。2026-12-04 市场重写
      // 后红点条目走统一卡片：行 key 为 apk-repo-row-ds:<id>、
      // 点开键为 apk-repo-blocked-ds:<id>（绿点仍 ds-app-row-）。
      expect(find.byKey(const ValueKey('ds-app-row-aigw')), findsOneWidget);
      expect(
        find.byKey(const ValueKey('apk-repo-row-ds:frp')),
        findsOneWidget,
      );
      expect(find.text('插件整合包'), findsNothing);
      expect(find.text('不支持'), findsWidgets);

      // 红点点开：只出中文原因，安装器零调用。
      await tester.tap(find.byKey(const ValueKey('apk-repo-blocked-ds:frp')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('服务宿主'), findsWidgets);
      expect(launched, isEmpty);

      // 原因窗是模态 XP 窗（旧版是轻提示）：先点「知道了」关掉，
      // 否则会罩住后面的绿点点装。
      await tester.tap(find.text('知道了'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // 绿点点装：走下载校验后调起安装器，卡面回显已打开安装器。
      await tester.runAsync(() async {
        await tester.tap(find.byKey(const ValueKey('ds-app-install-aigw')));
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      expect(launched, hasLength(1));
      expect(find.text('已打开安装器'), findsOneWidget);
    });

    testWidgets('游戏资源包点装：解压落盘到 MYTV/game/nes、卡面显已装态', (
      tester,
    ) async {
      final store = DsResourcePackStore(
        bytesFetcher: (uri) async => nesZipBytes,
        rootDirProvider: () async => supportDir,
      );
      await pumpSection(tester, resourceStore: store);
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const ValueKey('ds-app-row-nes-games')),
        findsOneWidget,
      );
      await tester.runAsync(() async {
        await tester.tap(
          find.byKey(const ValueKey('ds-app-install-nes-games')),
        );
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      await tester.pump();
      // 卡面已装态文案随 2026-12-04 市场重写统一为「已安装」
      // （文件数不再上卡，落盘文件在下方真 IO 断言里验）。
      expect(find.text('已安装'), findsOneWidget);
      // 真文件 IO 断言必须在 runAsync 里等（假时钟区直接 await
      // 真 IO 会把测试收尾挂死）。
      await tester.runAsync(() async {
        expect(
          await File('${supportDir.path}/MYTV/game/nes/a.nes').exists(),
          isTrue,
        );
        expect(
          await File('${supportDir.path}/MYTV/game/nes/b.nes').exists(),
          isTrue,
        );
        final records = await store.listInstalled();
        expect(records.map((r) => r.id), ['nes-games']);
      });
    });
  });
}
