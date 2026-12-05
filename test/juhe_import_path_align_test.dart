// 对齐批补充测试（juhe-import-path-fix，基线 d7a9d2e4）：
// 钉住对方版只做了「魔数∪后缀双认」的两个识别点改纯魔数后
// 的边角行为——双认口径下这两例都会翻车：
// - 明文 SQL 改名 .sql.gz：双认会因后缀强开 gzip 解码、头部
//   解压即炸整单失败；纯魔数应当直通扫文本、认出瘦身库。
// - gzip 的 SQLite 本体改名 .sql：靠魔数先解压再认 SQLite
//   头，走二进制库 kind，不进文本扫描。
// 导入落点==读库落点与旧落点迁移见 import_sniff_fix_test.dart
// 的路径组；共用嗅探函数与站点链见 gzip_sniff_fix_test.dart。
// 本机无 flutter/dart SDK，未跑，待 CI 或有 SDK 环境复跑。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:fqapp/actress/actress_db_kind.dart';

String _slimSqlText() {
  final b = StringBuffer()
    ..writeln('PRAGMA foreign_keys=OFF;')
    ..writeln('BEGIN TRANSACTION;')
    ..writeln(
      'CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT);',
    )
    ..writeln(
      'CREATE TABLE actresses (cate_id TEXT, name TEXT, avatar TEXT, sex TEXT, PRIMARY KEY (cate_id)) WITHOUT ROWID;',
    )
    ..writeln(
      'CREATE TABLE videos (vod_id TEXT, title TEXT, pic_url TEXT, category TEXT, tags TEXT, stills TEXT, PRIMARY KEY (vod_id)) WITHOUT ROWID;',
    )
    ..writeln(
      "INSERT INTO actresses VALUES('001','演员甲','https://img.test/a.jpg','female');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('abc-001','作品一','https://img.test/abc-001.jpg','有码','巨乳','https://img.test/s1.jpg');",
    )
    ..writeln(
      "INSERT INTO schema_meta VALUES('format','actress_library_slim');",
    )
    ..writeln('COMMIT;');
  return b.toString();
}

void main() {
  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('juhe_path_align_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<String> writeBytes(String name, List<int> bytes) async {
    final file = File(path.join(dir.path, name));
    await file.writeAsBytes(bytes);
    return file.path;
  }

  group('db kind 识别纯魔数收口', () {
    test('明文瘦身 SQL 改名 .sql.gz：不强开解压、认出瘦身库', () async {
      final p = await writeBytes(
        'slim-renamed.sql.gz',
        utf8.encode(_slimSqlText()),
      );
      final detail = await detectActressDbFileKindDetail(p);
      expect(detail.kind, ActressDbFileKind.actress);
      expect(detail.slimLibrary, isTrue);
    });

    test('gzip 的 SQLite 本体改名 .sql：认作二进制库', () async {
      final sqliteBytes = <int>[
        ...actressDbSqliteMagicBytes,
        ...List.filled(200, 7),
      ];
      final p = await writeBytes(
        'body-renamed.sql',
        gzip.encode(sqliteBytes),
      );
      final detail = await detectActressDbFileKindDetail(p);
      expect(detail.kind, ActressDbFileKind.actressDb);
      expect(detail.slimLibrary, isFalse);
    });

    test('真 gzip 瘦身 SQL（.sql.gz 名实相符）：照常认出', () async {
      final p = await writeBytes(
        'slim.sql.gz',
        gzip.encode(utf8.encode(_slimSqlText())),
      );
      final detail = await detectActressDbFileKindDetail(p);
      expect(detail.kind, ActressDbFileKind.actress);
      expect(detail.slimLibrary, isTrue);
    });
  });
}
