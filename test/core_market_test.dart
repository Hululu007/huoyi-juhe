import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/core_library_manager.dart';
import 'package:fqapp/services/core_market.dart';

class _SpyManager extends CoreLibraryManager {
  _SpyManager({super.supportDirectory});

  int importCalls = 0;
  List<int>? importedBytes;

  @override
  Future<CoreLibraryImportResult> importCoreFile(XFile candidate) async {
    importCalls++;
    importedBytes = await File(candidate.path).readAsBytes();
    return const CoreLibraryImportResult('core-import-1.so');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const indexUrl =
      'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

  Map<String, Object?> indexJson({Object? cores}) => {
    'name': '凡人APK站点插件仓库',
    'plugins': const [],
    'cores': cores,
  };

  test('parseApkRepoIndex reads the cores section and keeps plugins', () {
    final payload = utf8.encode('fake-core-bytes');
    final index = parseApkRepoIndex(
      jsonEncode(
        indexJson(
          cores: [
            {
              'id': 'fqapi-core-android-arm64',
              'name': '凡人核心（安卓 arm64）',
              'version': '20261202+5',
              'url': 'cores/libfqapi_core-20261202.5-android-arm64.so',
              'sha256': sha256.convert(payload).toString(),
              'size': payload.length,
              'platform': 'android-arm64',
              'frbHash': 107169241,
              'updatedAt': '2026-12-03',
            },
            {
              'id': 'broken-entry',
              'name': '缺字段条目',
              'version': '1',
              'url': 'cores/x.so',
              // 缺 sha256 与 platform：应被跳过。
            },
          ],
        ),
      ),
      indexUrl: indexUrl,
    );

    expect(index.cores, hasLength(1));
    final entry = index.cores.single;
    expect(entry.id, 'fqapi-core-android-arm64');
    expect(entry.version, '20261202+5');
    expect(entry.platform, 'android-arm64');
    expect(entry.frbHash, 107169241);
    expect(entry.size, payload.length);
    expect(
      entry.url.toString(),
      'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/cores/libfqapi_core-20261202.5-android-arm64.so',
    );
  });

  test('an index without a cores section parses to no core entries', () {
    final index = parseApkRepoIndex(
      jsonEncode(indexJson()),
      indexUrl: indexUrl,
    );
    expect(index.cores, isEmpty);
  });

  test('visibleCoreRepoEntries filters by host platform', () {
    CoreRepoEntry entry(String platform) => CoreRepoEntry(
      id: 'core-$platform',
      name: '核心',
      version: '1',
      url: Uri.parse('https://example.com/core.so'),
      sha256: 'ab',
      platform: platform,
    );
    final entries = [
      entry('android-arm64'),
      entry('windows-x64'),
      entry('macos-arm64'),
    ];
    expect(
      visibleCoreRepoEntries(entries, platform: 'android-arm64').single.id,
      'core-android-arm64',
    );
    expect(visibleCoreRepoEntries(entries, platform: 'linux-x64'), isEmpty);
  });

  group('CoreMarketInstaller', () {
    late Directory support;
    late _SpyManager manager;
    final payload = utf8.encode('fake-core-bytes');
    late String payloadSha;

    setUp(() async {
      support = await Directory.systemTemp.createTemp('core-market-');
      manager = _SpyManager(supportDirectory: () async => support);
      payloadSha = sha256.convert(payload).toString();
    });

    tearDown(() async {
      if (await support.exists()) await support.delete(recursive: true);
    });

    CoreRepoEntry entry({int? frbHash, String? sha}) => CoreRepoEntry(
      id: 'fqapi-core-android-arm64',
      name: '凡人核心（安卓 arm64）',
      version: '20261202+5',
      url: Uri.parse('https://example.com/libfqapi_core.so'),
      sha256: sha ?? payloadSha,
      platform: 'android-arm64',
      frbHash: frbHash,
    );

    test('an FRB hash mismatch is rejected before any download', () async {
      var downloads = 0;
      final installer = CoreMarketInstaller(
        manager: manager,
        shellFrbHash: () => 107169241,
        packageFetcher: (uri) async {
          downloads++;
          return payload;
        },
      );

      await expectLater(
        installer.install(entry(frbHash: -284957787)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('接口不兼容'),
          ),
        ),
      );
      expect(downloads, 0);
      expect(manager.importCalls, 0);
    });

    test('a sha256 mismatch is rejected before the import chain', () async {
      final installer = CoreMarketInstaller(
        manager: manager,
        shellFrbHash: () => 107169241,
        packageFetcher: (uri) async => payload,
      );

      await expectLater(
        installer.install(entry(frbHash: 107169241, sha: '0' * 64)),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('sha256 不符'),
          ),
        ),
      );
      expect(manager.importCalls, 0);
    });

    test('a matching entry reaches the import chain with the exact bytes',
        () async {
      final installer = CoreMarketInstaller(
        manager: manager,
        shellFrbHash: () => 107169241,
        packageFetcher: (uri) async => payload,
      );

      final result = await installer.install(entry(frbHash: 107169241));

      expect(result.fileName, 'core-import-1.so');
      expect(manager.importCalls, 1);
      expect(manager.importedBytes, payload);
    });
  });

  group('unified cores format (2026-12-04)', () {
    // 线上迁移后的两条真实条目（字段逐字，仅 sha256 在流程用例里
    // 换成假载荷的登记值，真值见迁移件 cores_unified.json）。
    Map<String, Object?> fanrenEntry(String sha) => {
      'id': 'fqapi-core-android-arm64',
      'pluginId': 'fqapi-core-android-arm64',
      'name': '凡人核心 · 安卓 arm64',
      'version': '20261202+5',
      'coreVersion': '0.1.0',
      'platform': 'android-arm64',
      'abi': 'arm64-v8a',
      'frbHash': 107169241,
      'fingerprint': 107169241,
      'shell': 'fanren',
      'shellCompat': '>=2026.12.2',
      'url': 'cores/libfqapi_core-20261202_5-android-arm64.so',
      'sha256': sha,
      'size': 8647488,
      'updatedAt': '2026-12-03',
    };

    Map<String, Object?> hongmengEntry(String sha) => {
      'id': 'com.hongmeng.yingshi.core.fqapi',
      'pluginId': 'com.hongmeng.yingshi.core.fqapi',
      'name': '鸿蒙影视',
      'version': '2026.12.19',
      'coreVersion': '0.1.0',
      'platform': 'android-arm64',
      'abi': 'arm64-v8a',
      'frbHash': 107169241,
      'fingerprint': 107169241,
      'shell': 'hongmeng-yingshi',
      'shellCompat': '>=2026.12.19',
      'url': 'cores/fqapi_core-2026.12.19-android-arm64-v8a.so',
      'sha256': sha,
      'size': 8670752,
      'updatedAt': '2026-12-03',
    };

    test('both unified entries parse and are visible on android-arm64', () {
      final payload = utf8.encode('fake-core-bytes');
      final sha = sha256.convert(payload).toString();
      final index = parseApkRepoIndex(
        jsonEncode(indexJson(cores: [fanrenEntry(sha), hongmengEntry(sha)])),
        indexUrl: indexUrl,
      );
      expect(index.cores, hasLength(2));
      final visible = visibleCoreRepoEntries(
        index.cores,
        platform: 'android-arm64',
      );
      expect(visible, hasLength(2));
      final fanren = visible.firstWhere((e) => e.shell == 'fanren');
      expect(fanren.frbHash, 107169241);
      expect(fanren.shellCompat, '>=2026.12.2');
      final hongmeng =
          visible.firstWhere((e) => e.shell == 'hongmeng-yingshi');
      expect(hongmeng.name, '鸿蒙影视');
      expect(hongmeng.frbHash, 107169241);
      expect(hongmeng.platform, 'android-arm64');
    });

    test('the other dialect alone (pluginId/abi/fingerprint) also parses',
        () {
      final entries = parseCoreRepoEntries([
        {
          'pluginId': 'com.hongmeng.yingshi.core.fqapi',
          'name': '鸿蒙影视',
          'coreVersion': '0.1.0',
          'abi': 'arm64-v8a',
          'fingerprint': 107169241,
          'url': 'cores/x.so',
          'sha256': 'ab',
        },
      ], indexUrl: indexUrl);
      expect(entries, hasLength(1));
      expect(entries.single.id, 'com.hongmeng.yingshi.core.fqapi');
      expect(entries.single.version, '0.1.0');
      expect(entries.single.platform, 'android-arm64');
      expect(entries.single.frbHash, 107169241);
    });

    test('a non-FRB protocol entry is not an FRB core and is skipped', () {
      final entries = parseCoreRepoEntries([
        {
          'id': 'huoyi-moyi-core',
          'name': '火蚁核心',
          'version': '1',
          'url': 'cores/libmoyi_core.so',
          'sha256': 'ab',
          'platform': 'android-arm64',
          'protocol': 'ffi',
        },
      ], indexUrl: indexUrl);
      expect(entries, isEmpty);
    });

    group('installer gates', () {
      late Directory support;
      late _SpyManager manager;
      final payload = utf8.encode('fake-core-bytes');
      late String payloadSha;

      setUp(() async {
        support = await Directory.systemTemp.createTemp('core-market-');
        manager = _SpyManager(supportDirectory: () async => support);
        payloadSha = sha256.convert(payload).toString();
      });

      tearDown(() async {
        if (await support.exists()) await support.delete(recursive: true);
      });

      test('own unified entry installs end to end', () async {
        final parsed = parseCoreRepoEntries([
          fanrenEntry(payloadSha),
        ], indexUrl: indexUrl).single;
        final gate = CoreMarketInstaller(
          manager: manager,
          shellFrbHash: () => 107169241,
          shellVersion: () async => '2026.12.2',
          packageFetcher: (uri) async => payload,
        );
        final result = await gate.install(parsed);
        expect(result.fileName, 'core-import-1.so');
        expect(manager.importCalls, 1);
        expect(manager.importedBytes, payload);
      });

      test('the other shell entry is refused as incompatible, pre-download',
          () async {
        var downloads = 0;
        final parsed = parseCoreRepoEntries([
          hongmengEntry(payloadSha),
        ], indexUrl: indexUrl).single;
        final gate = CoreMarketInstaller(
          manager: manager,
          shellFrbHash: () => 107169241,
          shellVersion: () async => '2026.12.2',
          packageFetcher: (uri) async {
            downloads++;
            return payload;
          },
        );
        await expectLater(
          gate.install(parsed),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('不兼容'),
            ),
          ),
        );
        expect(downloads, 0);
        expect(manager.importCalls, 0);
      });

      test('a shellCompat floor above this shell is refused pre-download',
          () async {
        var downloads = 0;
        // 无 shell 字段的旧形态条目：归属门跳过，版本门必须拦住。
        final parsed = parseCoreRepoEntries([
          {
            'pluginId': 'com.hongmeng.yingshi.core.fqapi',
            'name': '鸿蒙影视',
            'coreVersion': '0.1.0',
            'abi': 'arm64-v8a',
            'fingerprint': 107169241,
            'shellCompat': '>=2026.12.19',
            'url': 'cores/x.so',
            'sha256': payloadSha,
          },
        ], indexUrl: indexUrl).single;
        final gate = CoreMarketInstaller(
          manager: manager,
          shellFrbHash: () => 107169241,
          shellVersion: () async => '2026.12.2',
          packageFetcher: (uri) async {
            downloads++;
            return payload;
          },
        );
        await expectLater(
          gate.install(parsed),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              contains('版本不兼容'),
            ),
          ),
        );
        expect(downloads, 0);
        expect(manager.importCalls, 0);
      });
    });

    test('coreShellCompatAllows mirrors the other shell semantics', () {
      expect(coreShellCompatAllows('', '2026.12.2'), isTrue);
      expect(coreShellCompatAllows('>=2026.12.19', '2026.12.2'), isFalse);
      expect(coreShellCompatAllows('>=2026.12.19', '2026.12.19'), isTrue);
      expect(coreShellCompatAllows('>=2026.12.2', '2026.12.2'), isTrue);
      // 无运算符 = 精确等值。
      expect(coreShellCompatAllows('2026.12.19', '2026.12.19'), isTrue);
      expect(coreShellCompatAllows('2026.12.19', '2026.12.20'), isFalse);
      // 写了读不懂按不放行。
      expect(coreShellCompatAllows('>=abc', '2026.12.2'), isFalse);
      // 凡人旧写法 20261202+5 也能归一比较。
      expect(coreShellCompatAllows('>=2026.12.2', '20261202+5'), isTrue);
      expect(coreShellCompatAllows('>=2026.12.19', '20261202+5'), isFalse);
    });
  });
}
