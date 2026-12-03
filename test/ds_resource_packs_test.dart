import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/ds_resource_packs.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// DS 游戏资源包（2026-12-03 适配第二件）：按 id 圈定的两条
/// 纯数据包走解压落盘通道——下载→md5 校验→剥 game/<kind>/
/// 前缀落 <根>/MYTV/game/<kind>、跳 source.json、防路径
/// 穿越；账目进 SharedPreferences，卸载删目录销账。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  List<int> buildPackZip() {
    final archive = Archive()
      ..addFile(ArchiveFile('source.json', 2, utf8.encode('{}')))
      ..addFile(ArchiveFile('game/j2me/a.jar', 3, utf8.encode('aaa')))
      ..addFile(ArchiveFile('game/j2me/b.jar', 4, utf8.encode('bbbb')))
      ..addFile(
        ArchiveFile('game/j2me/sub/c.jar', 5, utf8.encode('ccccc')),
      )
      ..addFile(ArchiveFile('../evil.jar', 4, utf8.encode('evil')));
    return ZipEncoder().encode(archive);
  }

  late Directory rootDir;
  late List<int> zipBytes;
  late String zipMd5;

  DsMarketEntry entry({String md5Override = '', String id = 'j2me-games'}) =>
      DsMarketEntry(
        id: id,
        name: 'J2ME 游戏合集',
        version: '1.0.0',
        url: Uri.parse('https://example.com/repo/packages/$id-1.0.0.zip'),
        md5: md5Override.isEmpty ? zipMd5 : md5Override,
        type: 'source',
        compat: DsEntryCompat.usable,
      );

  DsResourcePackStore store() => DsResourcePackStore(
    bytesFetcher: (uri) async => zipBytes,
    rootDirProvider: () async => rootDir,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    rootDir = await Directory.systemTemp.createTemp('ds_resource_packs');
    zipBytes = buildPackZip();
    zipMd5 = md5.convert(zipBytes).toString();
  });

  tearDown(() async {
    if (await rootDir.exists()) await rootDir.delete(recursive: true);
  });

  test('全链：校验→解压落盘（剥前缀/跳登记文件/防穿越）→记账→卸载删净', () async {
    final s = store();
    final record = await s.install(entry());
    expect(record.fileCount, 3);
    expect(record.totalBytes, 12);
    final dir = Directory('${rootDir.path}/MYTV/game/j2me');
    expect(await File('${dir.path}/a.jar').readAsString(), 'aaa');
    expect(await File('${dir.path}/b.jar').readAsString(), 'bbbb');
    expect(await File('${dir.path}/sub/c.jar').readAsString(), 'ccccc');
    expect(await File('${dir.path}/source.json').exists(), isFalse);
    // 穿越条目没写出到 game 目录外任何地方。
    expect(await File('${rootDir.path}/MYTV/game/evil.jar').exists(), isFalse);
    expect(await File('${rootDir.path}/MYTV/evil.jar').exists(), isFalse);

    final listed = await s.listInstalled();
    expect(listed.map((r) => r.id), ['j2me-games']);
    expect(listed.single.fileCount, 3);

    await s.uninstall('j2me-games');
    expect(await dir.exists(), isFalse);
    expect(await s.listInstalled(), isEmpty);
  });

  test('md5 不符：中文拒装、不落目录不记账', () async {
    final s = store();
    await expectLater(
      s.install(entry(md5Override: 'dddddddddddddddddddddddddddddddd')),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('校验失败'),
        ),
      ),
    );
    expect(
      await Directory('${rootDir.path}/MYTV/game/j2me').exists(),
      isFalse,
    );
    expect(await s.listInstalled(), isEmpty);
  });

  test('非资源包条目走这条通道直接拒', () async {
    final s = store();
    await expectLater(
      s.install(entry(id: 'demo-sources')),
      throwsA(isA<FormatException>()),
    );
  });

  test('kindOf：id 去 -games 后缀', () {
    expect(DsResourcePackStore.kindOf('nes-games'), 'nes');
    expect(DsResourcePackStore.kindOf('j2me-games'), 'j2me');
  });
}
