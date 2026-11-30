import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_site_bridge.dart';
import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/builtin_stations.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 新内置站注册骨架验收（2026-11-30 阶段 1）：
/// manifest 解析、登记行 extra 形态、演员库桥接 id 全量对齐、
/// internal 行不进影视区组表、直播 manifest 源组装 26 源。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final manifestText = File('assets/stations/manifest.json').readAsStringSync();
  final rows = parseBuiltinManifest(manifestText);

  group('manifest 解析', () {
    test('行数构成：py 82 + jar 29 + liveM3u 23 + livePlatform 3 = 137', () {
      expect(rows.length, 137);
      expect(rows.where((r) => r.kind == 'pyImport').length, 82);
      expect(rows.where((r) => r.kind == 'jarImport').length, 29);
      expect(rows.where((r) => r.kind == 'liveM3u').length, 23);
      expect(rows.where((r) => r.kind == 'livePlatform').length, 3);
    });

    test('py/jar 行全标 internal，直播行不标', () {
      for (final row in rows) {
        if (row.kind == 'pyImport' || row.kind == 'jarImport') {
          expect(row.internal, isTrue, reason: row.id);
        } else {
          expect(row.internal, isFalse, reason: row.id);
        }
      }
    });

    test('坏行跳过、非数组回空', () {
      expect(parseBuiltinManifest('{"x":1}'), isEmpty);
      final parsed = parseBuiltinManifest(
        '[{"id":"seed_a","name":"A","kind":"pyImport","adult":1},'
        '{"name":"无 id"},42]',
      );
      expect(parsed.length, 1);
      expect(parsed.single.adult, isTrue);
    });
  });

  group('演员库依赖全量对齐', () {
    test('seed_missav / seed_chaoliu 在 manifest 且 py 文件在包内', () {
      for (final id in ['seed_missav', 'seed_chaoliu']) {
        final row = rows.singleWhere((r) => r.id == id);
        expect(row.kind, 'pyImport');
        expect(File('assets/stations/${row.file}').existsSync(), isTrue);
      }
    });

    test('桥接表 110 个 id 逐个对齐（已知缺口 2 个点名）', () {
      // 已知缺口（删库前提取时已对账点名）：
      // - seed_zwwm：旧库只有 jar 形态 jar:zakatv:ZakaZwwm，已以
      //   jar 行登记替代；
      // - seed_zy360：旧库与名单均无此站，桥接条目此前已是死条。
      const knownMissing = {'seed_zwwm', 'seed_zy360'};
      final manifestIds = {for (final r in rows) r.id};
      var aligned = 0;
      for (final site in kActressBridgedSites) {
        if (knownMissing.contains(site.stationId)) continue;
        expect(
          manifestIds.contains(site.stationId),
          isTrue,
          reason: '桥接站缺 manifest 行：${site.stationId}',
        );
        aligned++;
      }
      expect(aligned, kActressBridgedSites.length - knownMissing.length);
      expect(manifestIds.contains('jar:zakatv:ZakaZwwm'), isTrue);
    });

    test('每个 py 行的文件都在 assets/stations 落盘', () {
      for (final row in rows.where((r) => r.kind == 'pyImport')) {
        expect(
          File('assets/stations/${row.file}').existsSync(),
          isTrue,
          reason: row.id,
        );
        expect(
          File('assets/stations/${row.file}').readAsStringSync(),
          contains('class Spider'),
          reason: row.id,
        );
      }
    });
  });

  group('登记行 extra 形态（buildBuiltinSiteEntries）', () {
    final entries = buildBuiltinSiteEntries(
      rows,
      codePaths: {
        for (final r in rows.where((r) => r.file != null && r.kind == 'pyImport'))
          r.id: '/tmp/code/${r.file}',
      },
    );

    test('py 行：builtinManaged/builtin/internal 齐全，无 sqlManaged/bundled', () {
      final missav = entries.singleWhere((e) => e.id == 'seed_missav');
      expect(missav.kind, SourceKind.pyImport);
      expect(missav.extra['builtinManaged'], isTrue);
      expect(missav.extra['builtin'], isTrue);
      expect(missav.extra['internal'], isTrue);
      expect(missav.extra.containsKey('sqlManaged'), isFalse);
      expect(missav.extra.containsKey('bundled'), isFalse);
      expect(missav.extra['path'], '/tmp/code/missav.py');
      expect(missav.extra['sqlCanon'], 'missav');
      expect(missav.extra['isAdult'], isTrue);
      expect(missav.address, 'missav.py');
    });

    test('jar 行：configId/className/jarUrl/md5 与旧形态一致', () {
      final javdb = entries.singleWhere(
        (e) => e.id == 'jar:zakatv:zakajavdb',
      );
      expect(javdb.kind, SourceKind.jarImport);
      expect(javdb.extra['configId'], 'zakatv');
      expect(javdb.extra['className'], 'com.github.catvod.spider.ZakaJavdbAmns');
      expect(javdb.extra['jarUrl'], 'asset:assets/jars/zakatv.jar');
      expect(javdb.extra['md5'], 'fd800a963fde845dd0a5fe797d7d7516');
      expect(javdb.extra['builtinManaged'], isTrue);
      expect(javdb.extra['internal'], isTrue);
    });

    test('直播行不建登记行：登记行总数 = py + jar = 111', () {
      expect(entries.length, 111);
    });
  });

  group('internal 行不进影视区组表', () {
    test('videoZoneSiteEntries 与 builtinVideoZoneIds 都不见 internal 行', () {
      final entries = buildBuiltinSiteEntries(rows);
      final grid = videoZoneSiteEntries(
        entries,
        isBuiltinEnabled: (_) => true,
      );
      final gridIds = {for (final e in grid) e.id};
      final builtinIds = builtinVideoZoneIds(entries);
      for (final row in rows.where((r) => r.internal)) {
        expect(gridIds.contains(row.id), isFalse, reason: row.id);
        expect(builtinIds.contains(row.id), isFalse, reason: row.id);
      }
    });
  });

  group('装载与对账（注入接缝）', () {
    late Directory supportDir;

    setUp(() async {
      supportDir = await Directory.systemTemp.createTemp('builtin_stations_');
      SharedPreferences.setMockInitialValues({});
      SourceRegistry.instance.debugResetForTest();
      BuiltinStations.instance.debugResetForTest();
      BuiltinStations.debugAssetLoader = (asset) async {
        expect(asset, BuiltinStations.manifestAsset);
        return manifestText;
      };
      BuiltinStations.debugAssetBytesLoader = (asset) async {
        final bytes = await File(asset).readAsBytes();
        return ByteData.sublistView(bytes);
      };
      BuiltinStations.debugSupportDirectoryProvider = () async => supportDir;
    });

    tearDown(() async {
      BuiltinStations.debugAssetLoader = null;
      BuiltinStations.debugAssetBytesLoader = null;
      BuiltinStations.debugSupportDirectoryProvider = null;
      BuiltinStations.instance.debugResetForTest();
      LiveSources.manifestSources = [];
      if (await supportDir.exists()) {
        await supportDir.delete(recursive: true);
      }
    });

    test('ensureLoaded：py/m3u 落盘、直播组装 26 源、登记行 111', () async {
      await BuiltinStations.instance.ensureLoaded();
      expect(BuiltinStations.instance.loadFailed, isFalse);
      expect(BuiltinStations.instance.entries.length, 111);
      final missav = BuiltinStations.instance.entries.singleWhere(
        (e) => e.id == 'seed_missav',
      );
      final codeFile = File(missav.extra['path'] as String);
      expect(await codeFile.exists(), isTrue);
      expect(await codeFile.readAsString(), contains('class Spider'));
      expect(
        await File('${codeFile.path}.sha256').exists(),
        isTrue,
      );
      expect(LiveSources.manifestSources.length, 26);
      expect(LiveSources.builtin.length, 28);
      final userM3u = LiveSources.manifestSources.singleWhere(
        (s) => s.id == 'user_m3u',
      );
      expect(userM3u.protocol, LiveProtocol.list);
      expect(File(userM3u.endpoint).existsSync(), isTrue);
      final xiuguo = LiveSources.manifestSources.singleWhere(
        (s) => s.id == 'xiuguo',
      );
      expect(xiuguo.protocol, LiveProtocol.pingtai);
      expect(xiuguo.endpoints, isNotEmpty);
    });

    test('syncBuiltinStations：登记行进表、enabled 保留、用户行不动', () async {
      await BuiltinStations.instance.syncBuiltinStations();
      var custom = SourceRegistry.instance.custom;
      expect(
        custom.where((e) => e.extra['builtinManaged'] == true).length,
        111,
      );
      // 关掉一个内置行后重新对账，enabled=false 必须保留。
      await SourceRegistry.instance.setCustomEnabled('seed_missav', false);
      BuiltinStations.instance.debugResetForTest();
      // debugReset 清了装载态但接缝还在：重新装载后对账。
      await BuiltinStations.instance.syncBuiltinStations();
      custom = SourceRegistry.instance.custom;
      final missav = custom.singleWhere((e) => e.id == 'seed_missav');
      expect(missav.enabled, isFalse);
      expect(
        custom.where((e) => e.extra['builtinManaged'] == true).length,
        111,
      );
    });

    test('manifest 读失败时护栏：存量 builtinManaged 行不撤', () async {
      await BuiltinStations.instance.syncBuiltinStations();
      expect(
        SourceRegistry.instance.custom
            .where((e) => e.extra['builtinManaged'] == true)
            .length,
        111,
      );
      BuiltinStations.instance.debugResetForTest();
      BuiltinStations.debugAssetLoader = (_) async => 'not json';
      await BuiltinStations.instance.syncBuiltinStations();
      expect(BuiltinStations.instance.loadFailed, isTrue);
      expect(
        SourceRegistry.instance.custom
            .where((e) => e.extra['builtinManaged'] == true)
            .length,
        111,
      );
    });
  });

  group('liveSourceFromExtJson（迁入逻辑）', () {
    test('平台源 ext 还原；无端点回 null', () {
      final restored = liveSourceFromExtJson(
        siteId: 'xiuguo',
        fallbackName: '秀果',
        fallbackAdult: true,
        extJson: jsonEncode({
          'protocol': 'pingtai',
          'endpoints': ['http://example.com/api'],
          'name': '秀果',
        }),
      );
      expect(restored, isNotNull);
      expect(restored!.protocol, LiveProtocol.pingtai);
      expect(
        liveSourceFromExtJson(
          siteId: 'x',
          fallbackName: 'x',
          fallbackAdult: false,
          extJson: '{"endpoints":[]}',
        ),
        isNull,
      );
    });
  });
}
