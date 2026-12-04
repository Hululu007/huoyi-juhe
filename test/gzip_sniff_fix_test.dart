// gzip 内容嗅探修复验收（2026-12-01）：
// CI 打包把 .gz 资产解压摊平进 APK（条目改名、字节变明文，
// 清单键不变），代码按扩展名/写死套 gzip.decoder 时真机装载
// 永败。本组验证同一份站点库数据以「真 gzip 字节」与「明文
// 字节」两种形态喂同一解析/装载入口，都能装出站点：
// - 解析层 parseSiteLibrarySqlDump 双形态行级一致；
// - 服务层在 sqflite 装库链全坏的设备态下，直读链对两种形态
//   都装成（imported＋站表＋代码文件落盘）；
// - 嗅探函数本身：魔数判定、字节版、流版（含首块只有 1 字节
//   的分块边界）。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/gzip_sniff.dart';
import 'package:fqapp/services/live_sources.dart';
import 'package:fqapp/services/site_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

String _sha(String text) => sha256.convert(utf8.encode(text)).toString();

const _demoCode = "print('hi') # demo";
const _m3uCode = '#EXTM3U';

/// 一份能过全量校验（站数/代码哈希/payload/验签）的两站站点库
/// SQL 文本。payload 与签名用生产函数算（本组只验字节形态等
/// 价，payload 口径本身由 site_library_test 的规格手算组把关）。
String _dumpSql() {
  final payload = computeSiteLibraryPayloadSha256(
    stations: [
      (siteId: 'demo', kind: 'pyImport', name: '演示站'),
      (siteId: 'livem3u1', kind: 'liveM3u', name: '直播清单一'),
    ],
    codes: [
      (siteId: 'demo', codeSha256: _sha(_demoCode)),
      (siteId: 'livem3u1', codeSha256: _sha(_m3uCode)),
    ],
    assets: const [],
    manifest: (
      formatVersion: '1',
      coreVersion: 'core-test',
      libraryVersion: 'test-v1',
    ),
  );
  final signature = computeSiteLibrarySignature(payload);
  return '''
INSERT INTO "schema_meta" VALUES('format','site_library');
INSERT INTO "schema_meta" VALUES('station_count','2');
INSERT INTO manifest VALUES(1, 'test-v1', 2, '$payload', '$signature', '1', 'core-test');
INSERT INTO "stations" VALUES('demo','demo','演示站','pyImport','video','video',0,1,NULL,NULL,1);
INSERT INTO "stations" VALUES('livem3u1','livem3u1','直播清单一','liveM3u','live',NULL,0,2,NULL,NULL,1);
INSERT INTO "station_code" VALUES('demo','demo.py','print(''hi'') # demo','${_sha(_demoCode)}',NULL,NULL,NULL,${utf8.encode(_demoCode).length});
INSERT INTO "station_code" VALUES('livem3u1','livem3u1.m3u','#EXTM3U','${_sha(_m3uCode)}',NULL,NULL,NULL,${utf8.encode(_m3uCode).length});
''';
}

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

  group('解析入口双形态等价', () {
    test('gzip 字节与明文字节解出同一批站点行', () async {
      final sql = _dumpSql();
      final fromGzip = await parseSiteLibrarySqlDump(
        Stream.value(gzip.encode(utf8.encode(sql))),
      );
      // 合并口径（对方 d7a9d2e4 机制）：解析入口的 gzipped 由
      // 调用方按魔数判定传入（生产链在 _loadBundledAssetBytes
      // 里判），明文字节在此显式传 false。
      final fromPlain = await parseSiteLibrarySqlDump(
        Stream.value(utf8.encode(sql)),
        gzipped: false,
      );
      for (final dump in [fromGzip, fromPlain]) {
        expect(dump.meta['format'], 'site_library');
        expect(dump.stationRows.map((r) => r['site_id']), [
          'demo',
          'livem3u1',
        ]);
        expect(dump.codeRows, hasLength(2));
        expect(dump.codeRows.first['code_text'], _demoCode);
        // 解析完还要能过全量校验（直读链的下一关）。
        expect(validateSiteLibraryDumpRows(dump).count, 2);
      }
    });

    test('明文字节任意分块（含 1 字节首块）也解得开', () async {
      final bytes = utf8.encode(_dumpSql());
      final dump = await parseSiteLibrarySqlDump(
        Stream.fromIterable([
          bytes.sublist(0, 1),
          bytes.sublist(1, 100),
          bytes.sublist(100),
        ]),
        gzipped: false,
      );
      expect(dump.stationRows, hasLength(2));
    });
  });

  group('服务层直读装站（装库链全坏的设备态）', () {
    late Directory root;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      root = Directory.systemTemp.createTempSync('gzip_sniff_');
      LiveSources.sqlSources = [];
    });

    tearDown(() {
      LiveSources.sqlSources = [];
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    Future<SiteLibrarySqlExecutor> brokenFactory(String path) async {
      throw StateError('模拟设备 SQL 引擎不可用');
    }

    SiteLibraryService makeService(List<int> assetBytes) {
      return SiteLibraryService(
        supportDirectoryProvider: () async => root,
        readExecutorFactory: brokenFactory,
        importer: SiteLibraryImporter(executorFactory: brokenFactory),
        assetLoader: (path) async => File(path).readAsString(),
        assetBytesLoader: (path) async =>
            ByteData.view(Uint8List.fromList(assetBytes).buffer),
      );
    }

    for (final form in ['gzip', '明文']) {
      test('$form 形态的包内资产都能直读装出站点', () async {
        final sqlBytes = utf8.encode(_dumpSql());
        final assetBytes = form == 'gzip'
            ? gzip.encode(sqlBytes)
            : sqlBytes;
        final service = makeService(assetBytes);
        await service.ensureLoadedForRead();
        expect(service.imported, isTrue, reason: '$form 形态必须装成');
        expect(service.stations.map((s) => s.siteId), [
          'demo',
          'livem3u1',
        ]);
        // py 站的代码文件真落盘、内容对得上。
        final demo = service.stations.first;
        expect(demo.codeFilePath, isNotNull);
        expect(await File(demo.codeFilePath!).readAsString(), _demoCode);
      });
    }
  });
}
