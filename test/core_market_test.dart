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
}
