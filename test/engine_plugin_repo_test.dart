import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_repo.dart';

/// 引擎外置第 0 步：安装链逐闸验——身份/完整性/落盘解析/信任
/// 任一闸不过，文件绝不到系统安装器手里。
void main() {
  final own = 'ab' * 32;
  final bytes = [1, 2, 3, 4, 5];
  final bytesSha = sha256.convert(bytes).toString();
  final bytesMd5 = md5.convert(bytes).toString();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('engine_repo_test');
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  EnginePluginEntry entry({
    String? pkg = 'com.fanren.engine.python',
    String version = '1.0.0',
    String sha = '',
    String md5Value = '',
  }) => EnginePluginEntry(
    id: 'fanren-py',
    name: 'Python 引擎（凡人）',
    version: version,
    type: 'apk',
    category: 'env',
    url: Uri.parse('https://example.com/py.apk'),
    pkg: pkg,
    sha256: sha,
    md5: md5Value,
  );

  EnginePluginRepo repo({
    EnginePackageInfo? archive,
    String? cert,
    List<String>? installerCalls,
  }) => EnginePluginRepo(
    packageFetcher: (_) async => bytes,
    host: _FakeHost(archive, cert ?? own),
    installer: (path) async {
      installerCalls?.add(path);
      return null;
    },
    supportDir: () async => tempDir,
  );

  EnginePackageInfo archiveInfo({
    String versionName = '1.0.0',
    String? cert,
  }) => EnginePackageInfo(
    packageName: 'com.fanren.engine.python',
    versionName: versionName,
    certSha256: cert ?? own,
  );

  test('非官方条目在下载前就被身份闸拦下', () async {
    final calls = <String>[];
    final result = await repo(installerCalls: calls).install(
      entry(pkg: 'com.dsplayer.plugin.python', sha: bytesSha),
    );
    expect(result, contains('不是凡人官方引擎'));
    expect(calls, isEmpty);
  });

  test('sha256 对不上：完整性闸拦下，不调安装器', () async {
    final calls = <String>[];
    final result = await repo(
      archive: archiveInfo(),
      installerCalls: calls,
    ).install(entry(sha: 'ff' * 32));
    expect(result, contains('校验失败'));
    expect(calls, isEmpty);
  });

  test('没有登记任何校验值：拒绝安装', () async {
    final result = await repo(archive: archiveInfo()).install(entry());
    expect(result, contains('没有登记校验值'));
  });

  test('md5 口径条目验过＋信任过：调起安装器、回 null', () async {
    final calls = <String>[];
    final result = await repo(
      archive: archiveInfo(),
      installerCalls: calls,
    ).install(entry(md5Value: bytesMd5));
    expect(result, isNull);
    expect(calls.length, 1);
    expect(calls.single, contains('com.fanren.engine.python.apk'));
  });

  test('落盘解析版本与登记不一致：拦下并删文件', () async {
    final calls = <String>[];
    final r = repo(archive: archiveInfo(versionName: '2.0.0'),
        installerCalls: calls);
    final result = await r.install(entry(sha: bytesSha));
    expect(result, contains('对不上'));
    expect(calls, isEmpty);
    final file = await r.packageFile('com.fanren.engine.python');
    expect(await file.exists(), isFalse);
  });

  test('证书与宿主不一致：信任闸拦下，不调安装器', () async {
    final calls = <String>[];
    final result = await repo(
      archive: archiveInfo(cert: 'ef' * 32),
      installerCalls: calls,
    ).install(entry(sha: bytesSha));
    expect(result, contains('签名与本应用不一致'));
    expect(calls, isEmpty);
  });
}

class _FakeHost extends EnginePluginHost {
  _FakeHost(this.archive, this.cert);

  final EnginePackageInfo? archive;
  final String? cert;

  @override
  Future<String?> ownCertSha256() async => cert;

  @override
  Future<EnginePackageInfo?> archiveInfo(String path) async => archive;
}
