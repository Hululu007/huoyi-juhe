import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_manager.dart';
import 'package:fqapp/services/core_market.dart';
import 'package:fqapp/services/core_market_shared.dart';

/// 段4 R8 核心收敛验收：第二通道（共享仓索引 cores 段）双芯可见、
/// 三道前置门、跳过账、min_app 双轨门、点装链前段闸。
///
/// 夹具用线上共享索引 cores 段的真实两条（2026-12-04 实拉登记值）：
/// 凡人芯（shell=fanren）与鸿蒙影视芯（shell=hongmeng-yingshi）
/// FRB 哈希恰好同为 107169241——归属只能靠 shell 字段分，这正是
/// 归属门必须排在哈希门前面的原因。
void main() {
  const indexUrl =
      'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';
  final liveCores = <Object?>[
    <String, Object?>{
      'abi': 'arm64-v8a',
      'coreVersion': '0.1.0',
      'fingerprint': 107169241,
      'frbHash': 107169241,
      'id': 'fqapi-core-android-arm64',
      'name': '凡人核心 · 安卓 arm64',
      'platform': 'android-arm64',
      'pluginId': 'fqapi-core-android-arm64',
      'sha256':
          '000445854987e02f91a379baab1f126b4c7556bc9c7c588a42f1b678122b8042',
      'shell': 'fanren',
      'shellCompat': '>=2026.12.2',
      'size': 8647488,
      'updatedAt': '2026-12-03',
      'url': 'cores/libfqapi_core-20261202_5-android-arm64.so',
      'version': '20261202+5',
    },
    <String, Object?>{
      'abi': 'arm64-v8a',
      'coreVersion': '0.1.0',
      'fingerprint': 107169241,
      'frbHash': 107169241,
      'id': 'com.hongmeng.yingshi.core.fqapi',
      'name': '鸿蒙影视',
      'platform': 'android-arm64',
      'pluginId': 'com.hongmeng.yingshi.core.fqapi',
      'sha256':
          '736ae84e04b6af047b9d03a6c31d87fd4587438ad7db6faa40144f3ed81f6012',
      'shell': 'hongmeng-yingshi',
      'shellCompat': '>=2026.12.19',
      'size': 8670752,
      'updatedAt': '2026-12-03',
      'url': 'cores/fqapi_core-2026.12.19-android-arm64-v8a.so',
      'version': '2026.12.19',
    },
  ];

  group('第二通道解析：双芯同列、归属明示', () {
    test('线上两条全收、无跳过', () {
      final parsed = parseCoreRepoEntriesDetailed(
        liveCores,
        indexUrl: indexUrl,
      );
      expect(parsed.entries, hasLength(2));
      expect(parsed.skips, isEmpty);
      expect(parsed.entries[0].shell, 'fanren');
      expect(parsed.entries[1].shell, 'hongmeng-yingshi');
      expect(parsed.entries[0].frbHash, 107169241);
      // 相对地址按索引基址解析成绝对地址。
      expect(
        parsed.entries[0].url.toString(),
        contains('hoyittvggfh45/fanren-apk-plugins/main/cores/'),
      );
    });

    test('双芯在本机平台都可见（可见性不由归属决定）', () {
      final entries = parseCoreRepoEntries(liveCores, indexUrl: indexUrl);
      final visible = visibleCoreRepoEntries(
        entries,
        platform: 'android-arm64',
      );
      expect(visible, hasLength(2));
      expect(
        visibleCoreRepoEntries(entries, platform: 'windows-x64'),
        isEmpty,
      );
    });
  });

  group('三道前置门', () {
    final entries = parseCoreRepoEntries(liveCores, indexUrl: indexUrl);
    final fanren = entries[0];
    final hongmeng = entries[1];

    test('凡人芯全过（壳版本 2026.12.4、哈希同值）', () {
      expect(
        sharedCoreGateFailure(
          fanren,
          shellFrbHash: 107169241,
          shellVersion: '2026.12.4',
        ),
        isNull,
      );
    });

    test('鸿蒙影视芯被归属门拒（哈希同值也救不了），原因点名归属', () {
      final failure = sharedCoreGateFailure(
        hongmeng,
        shellFrbHash: 107169241,
        shellVersion: '2026.12.4',
      );
      expect(failure, isNotNull);
      expect(failure, contains('鸿蒙影视'));
      expect(failure, contains('凡人影视'));
    });

    test('哈希门：登记哈希与壳哈希不一致下载前拒', () {
      final failure = sharedCoreGateFailure(
        fanren,
        shellFrbHash: 424242,
        shellVersion: '2026.12.4',
      );
      expect(failure, contains('接口不兼容'));
      expect(failure, contains('107169241'));
    });

    test('shellCompat 门：壳版本不够拒、版本未知跳过此门', () {
      final strict = CoreRepoEntry(
        id: 'x',
        name: '未来芯',
        version: '1',
        url: Uri.parse('https://example.com/x.so'),
        sha256: 'a' * 64,
        platform: 'android-arm64',
        frbHash: 107169241,
        shell: 'fanren',
        shellCompat: '>=2027.1.1',
      );
      expect(
        sharedCoreGateFailure(
          strict,
          shellFrbHash: 107169241,
          shellVersion: '2026.12.4',
        ),
        contains('版本不兼容'),
      );
      expect(
        sharedCoreGateFailure(
          strict,
          shellFrbHash: 107169241,
          shellVersion: '0.0.0',
        ),
        isNull,
      );
    });

    test('shellCompat 判定口径：多段全满足才放行、坏格式拦下', () {
      expect(coreShellCompatAllows('', '2026.12.4'), isTrue);
      expect(coreShellCompatAllows('>=2026.12.2', '2026.12.4'), isTrue);
      expect(coreShellCompatAllows('>=2026.12.19', '2026.12.4'), isFalse);
      expect(
        coreShellCompatAllows('>=2026.12.2, <2027.1.1', '2026.12.4'),
        isTrue,
      );
      expect(coreShellCompatAllows('>=不是版本', '2026.12.4'), isFalse);
    });
  });

  group('跳过账：解析层不静默丢条目', () {
    test('FFI 形态、登记不全、缺名各记各的原因', () {
      final parsed = parseCoreRepoEntriesDetailed(
        <Object?>[
          <String, Object?>{
            'id': 'ffi-core',
            'name': '火蚁形态芯',
            'protocol': 'ffi',
            'version': '1',
            'url': 'cores/x.so',
            'sha256': 'b' * 64,
            'platform': 'android-arm64',
          },
          <String, Object?>{
            'id': 'broken',
            'name': '残条',
            'version': '1',
            'url': 'cores/y.so',
            'platform': 'android-arm64',
          },
          <String, Object?>{
            'id': 'noname',
            'version': '1',
            'url': 'cores/z.so',
            'sha256': 'c' * 64,
            'platform': 'android-arm64',
          },
        ],
        indexUrl: indexUrl,
      );
      expect(parsed.entries, isEmpty);
      expect(parsed.skips, hasLength(3));
      expect(parsed.skips[0].reason, contains('FFI'));
      expect(parsed.skips[1].reason, contains('登记不全'));
      expect(parsed.skips[2].reason, contains('没登记名称'));
      expect(parsed.skips[2].id, 'noname');
    });
  });

  group('min_app 双轨门（manifest 通道）', () {
    test('底芯 min_app 2026.12.20 在凡人版号口径下不被误拒', () {
      // 凡人对外版号是 2026.12.04，数字小于 2026.12.20——错轨直比
      // 必拒；按底壳轨道基线（2026.12.21）判定放行。
      expect(coreMinAppAllows('2026.12.20'), isTrue);
      expect(coreMinAppAllows('2026.12.21'), isTrue);
    });

    test('要求更新底壳的芯如实拦下；未登记放行', () {
      expect(coreMinAppAllows('2026.12.22'), isFalse);
      expect(coreMinAppAllows(null), isTrue);
      expect(coreMinAppAllows(''), isTrue);
    });
  });

  group('点装链前段闸', () {
    test('归属门拒时不下载（fetcher 零调用）', () async {
      var fetchCalls = 0;
      final installer = SharedCoreInstaller(
        packageFetcher: (uri) async {
          fetchCalls++;
          return const <int>[];
        },
        shellFrbHash: () => 107169241,
        shellVersion: () async => '2026.12.4',
      );
      final entries = parseCoreRepoEntries(liveCores, indexUrl: indexUrl);
      await expectLater(
        installer.install(entries[1]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('鸿蒙影视'),
          ),
        ),
      );
      expect(fetchCalls, 0);
    });

    test('sha256 对不上时在进导入链前拒', () async {
      final installer = SharedCoreInstaller(
        packageFetcher: (uri) async => 'junk-bytes'.codeUnits,
        shellFrbHash: () => 107169241,
        shellVersion: () async => '2026.12.4',
      );
      final entries = parseCoreRepoEntries(liveCores, indexUrl: indexUrl);
      await expectLater(
        installer.install(entries[0]),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('sha256 不符'),
          ),
        ),
      );
    });

    test('三门与 sha 全过后交导入链，坏芯被导入链拒装（不落半成品）', () async {
      // 夹具芯：内容自洽（sha 按内容现算）、三门全过，但不是合法
      // 核心文件——必须死在 CoreLibraryManager 的格式/契约关。
      final bytes = 'not-a-core'.codeUnits;
      final digest = sha256.convert(bytes).toString();
      final entry = CoreRepoEntry(
        id: 'fake',
        name: '假芯',
        version: '1',
        url: Uri.parse('https://example.com/fake.so'),
        sha256: digest,
        platform: 'android-arm64',
        frbHash: 107169241,
        shell: 'fanren',
        shellCompat: '>=2026.12.2',
      );
      final support = await Directory.systemTemp.createTemp('seg4_core');
      addTearDown(() => support.delete(recursive: true));
      final installer = SharedCoreInstaller(
        manager: CoreLibraryManager(supportDirectory: () async => support),
        packageFetcher: (uri) async => bytes,
        shellFrbHash: () => 107169241,
        shellVersion: () async => '2026.12.4',
      );
      await expectLater(
        installer.install(entry),
        throwsA(isA<CoreLibraryImportException>()),
      );
    });
  });
}
