// gzip 内容嗅探修复验收（2026-12-01）：
// CI 打包把 .gz 资产解压摊平进 APK（条目改名、字节变明文，
// 清单键不变），代码按扩展名/写死套 gzip.decoder 时真机装载
// 永败。本组只验嗅探函数本身：魔数判定、字节版、流版（含首块
// 只有 1 字节的分块边界）。
//
// R15/R16 收口（2026-12-04）：原「解析入口双形态等价」组（依赖
// 已删的 parseSiteLibrarySqlDump / validateSiteLibraryDumpRows）
// 与「服务层直读装站」组（依赖已删的 SiteLibraryService /
// SiteLibraryImporter / LiveSources.sqlSources）已删除；
// gzip_sniff.dart 纯工具用例保留。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/gzip_sniff.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('嗅探函数', () {
    test('魔数判定：gzip 头认、明文/空/单字节不认', () {
      expect(hasGzipMagic([0x1f, 0x8b, 0x08]), isTrue);
      expect(hasGzipMagic(utf8.encode('INSERT INTO')), isFalse);
      expect(hasGzipMagic(const []), isFalse);
      expect(hasGzipMagic(const [0x1f]), isFalse);
    });

    test('字节版：gzip 解开、明文原样', () {
      final plain = utf8.encode('站点库明文');
      expect(maybeGunzipBytes(gzip.encode(plain)), plain);
      expect(maybeGunzipBytes(plain), plain);
    });

    test('流版：首块只有 1 字节时两种形态都不切坏', () async {
      final plain = utf8.encode('INSERT INTO stations VALUES(1);');
      Stream<List<int>> chunked(List<int> bytes) => Stream.fromIterable([
        bytes.sublist(0, 1),
        bytes.sublist(1, 3),
        bytes.sublist(3),
      ]);
      final fromGzip = await maybeGunzipStream(
        chunked(gzip.encode(plain)),
      ).fold(<int>[], (all, chunk) => all..addAll(chunk));
      expect(fromGzip, plain);
      final fromPlain = await maybeGunzipStream(
        chunked(plain),
      ).fold(<int>[], (all, chunk) => all..addAll(chunk));
      expect(fromPlain, plain);
    });
  });

}
