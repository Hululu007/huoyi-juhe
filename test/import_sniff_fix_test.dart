// 用户文件导入嗅探修复验收（2026-12-01 第二批）：
// 用户真机报「数据库也导入不了」（瘦身版女优库 .sql 为主）。
// 两条病根：①导入链多处按文件扩展名决定是否 gzip 解压，
// 扩展名与内容不一致（明文叫 .gz、gzip 叫 .sql）就整单死；
// ②女优库导入落点（documents/actress/女优库.db）与读库路
// 径（documents/女优库.db）分裂，导入报成功、库不生效。
// 本组验证：
// - 统一导入嗅探对同一份「瘦身标准结构」合成转储的四种形
//   态（UTF-8 明文、GBK 明文、gzip 改名 .sql、明文改名
//   .sql.gz）kind 判定一致（actressSql）、format 标记一致
//   （actress_library_slim）；SQLite 头改名文件认 actressDb。
// - 女优库 SQL 导入（假执行器）对四种形态都导通，GBK 形
//   态下中文标题以原文进执行器（整份 GBK 解码生效）。
// - 读库路径 actressWorkingDbPath 与导入落点 iosDbPath
//   逐字一致；旧落点存量库一次性迁移到统一路径。
// - 磁力 staging 分路按内容不按后缀：gzip 的 SQLite 本体
//   改名 .sql 走 .db 路（先解压落 staging 再验），明文
//   SQL 改名 .db 走 SQL 路。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_magnet_library.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/actress_sql_import.dart';
import 'package:fqapp/actress/actress_working_db.dart';
import 'package:fqapp/services/gbk_table.dart';
import 'package:fqapp/services/unified_import.dart';

/// 瘦身标准结构合成转储（与 actress_slim_library_test 的
/// _slimDdl 同口径：videos 内联 category/tags/stills 列、
/// schema_meta format='actress_library_slim' 在尾部——真
/// .dump 的 schema_meta 本就在文件尾，嗅探必须全程扫）。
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
      'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id)) WITHOUT ROWID;',
    )
    ..writeln(
      'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url)) WITHOUT ROWID;',
    )
    ..writeln(
      'CREATE TABLE tags (tag_name TEXT, PRIMARY KEY (tag_name)) WITHOUT ROWID;',
    )
    ..writeln(
      "INSERT INTO actresses VALUES('001','演员甲','https://img.test/a.jpg','female');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('abc-001','作品一','https://img.test/abc-001.jpg','有码','巨乳|中文字幕','https://img.test/s1.jpg');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('abc-002','作品二','https://img.test/abc-002.jpg','有码','巨乳','');",
    )
    ..writeln("INSERT INTO video_actress VALUES('abc-001','001');")
    ..writeln("INSERT INTO video_actress VALUES('abc-002','001');")
    ..writeln(
      "INSERT INTO video_play_urls VALUES('abc-001','https://cdn.test/abc-001.m3u8','线路一');",
    )
    ..writeln(
      "INSERT INTO video_play_urls VALUES('abc-002','https://cdn.test/abc-002.m3u8','线路一');",
    )
    ..writeln("INSERT INTO tags VALUES('巨乳');")
    ..writeln(
      "INSERT INTO schema_meta VALUES('format','actress_library_slim');",
    )
    ..writeln(
      "INSERT INTO schema_meta VALUES('library_version','test-slim1');",
    )
    ..writeln('COMMIT;');
  return b.toString();
}

/// GBK 编码（借 gbk_table 反查，与 gbkDecode 互为逆运算；
/// 表里没有的字回 '?'，夹具用字都是常用字）。
List<int> _gbkEncode(String text) {
  final out = <int>[];
  for (final rune in text.runes) {
    if (rune < 0x80) {
      out.add(rune);
      continue;
    }
    final index = gbkTwoByteTable.indexOf(String.fromCharCode(rune));
    if (index < 0) {
      out.add(0x3F);
      continue;
    }
    final lead = 0x81 + index ~/ 190;
    final rem = index % 190;
    out.addAll([lead, rem < 0x3F ? rem + 0x40 : rem + 0x41]);
  }
  return out;
}

/// 假执行器：记建表/列/INSERT 计数/schema_meta 内容，能答
/// 导入器的全部校验查询（sqlite_master、PRAGMA table_info、
/// schema_meta、COUNT），不碰真 sqlite。
class _SlimFakeExecutor implements SqlImportExecutor {
  final tables = <String>{};
  final columns = <String, List<String>>{};
  final counts = <String, int>{};
  final meta = <String, String>{};
  final inserted = <String>[];
  var closed = false;

  void _recordCreate(String sql) {
    final head = RegExp(
      r'CREATE TABLE\s+"?(\w+)"?',
      caseSensitive: false,
    ).firstMatch(sql);
    if (head == null) return;
    final table = head.group(1)!.toLowerCase();
    tables.add(table);
    final open = sql.indexOf('(');
    final close = sql.lastIndexOf(')');
    if (open < 0 || close <= open) return;
    final cols = <String>[];
    for (final seg in sql.substring(open + 1, close).split(',')) {
      final first = seg.trim().split(RegExp(r'\s+')).first.replaceAll('"', '');
      if (first.isEmpty) continue;
      if (const {
        'PRIMARY',
        'FOREIGN',
        'UNIQUE',
        'CHECK',
        'CONSTRAINT',
      }.contains(first.toUpperCase())) {
        continue;
      }
      cols.add(first);
    }
    columns[table] = cols;
  }

  void _recordInsert(String sql) {
    inserted.add(sql);
    final table = RegExp(
      r'INSERT INTO\s+"?(\w+)"?',
      caseSensitive: false,
    ).firstMatch(sql)?.group(1)?.toLowerCase();
    if (table == null) return;
    counts[table] = (counts[table] ?? 0) + 1;
    if (table == 'schema_meta') {
      final pair = RegExp(
        r"VALUES\s*\(\s*'([^']*)'\s*,\s*'([^']*)'\s*\)",
      ).firstMatch(sql);
      if (pair != null) meta[pair.group(1)!] = pair.group(2)!;
    }
  }

  @override
  Future<void> execute(String sql) async {
    if (sql.trim().toUpperCase().startsWith('CREATE TABLE')) {
      _recordCreate(sql);
    }
  }

  @override
  Future<void> executeBatch(List<String> statements) async {
    for (final statement in statements) {
      _recordInsert(statement);
    }
  }

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    if (sql.contains('table_info')) {
      final table = RegExp(
        r'table_info\(?"?(\w+)"?\)',
        caseSensitive: false,
      ).firstMatch(sql)?.group(1)?.toLowerCase() ?? '';
      return [
        for (final c in columns[table] ?? const <String>[]) {'name': c},
      ];
    }
    if (sql.contains('sqlite_master')) {
      if (sql.contains("name='schema_meta'")) {
        return tables.contains('schema_meta')
            ? [
                {'name': 'schema_meta'},
              ]
            : const [];
      }
      return [
        for (final t in tables) {'name': t},
      ];
    }
    if (sql.contains('FROM schema_meta')) {
      return [
        for (final e in meta.entries) {'key': e.key, 'value': e.value},
      ];
    }
    if (sql.contains('COUNT(*)')) {
      final table = RegExp(
        r'FROM\s+"?(\w+)"?',
        caseSensitive: false,
      ).firstMatch(sql)?.group(1)?.toLowerCase() ?? '';
      return [
        {'COUNT(*)': counts[table] ?? 0},
      ];
    }
    return const [];
  }

  @override
  Future<void> close() async {
    closed = true;
  }
}

/// 假 SQL 导入器（磁力 staging 分路计数用）。
class _FakeSqlImporter extends ActressSqlImporter {
  var calls = 0;

  @override
  Future<ActressSqlImportResult> importFile({
    required String sqlPath,
    required String dbPath,
    required Future<void> Function() closeDatabase,
    required void Function(ActressSqlImportProgress) onProgress,
    bool Function()? isCancelled,
  }) async {
    calls++;
    return const ActressSqlImportResult(ok: true, videos: 1, playUrls: 1);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('import_sniff_fix_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  Future<String> writeBytes(String name, List<int> bytes) async {
    final file = File(path.join(dir.path, name));
    await file.writeAsBytes(bytes);
    return file.path;
  }

  group('统一导入嗅探：瘦身转储四形态判定一致', () {
    test('UTF-8 明文 .sql → actressSql＋slim 标记', () async {
      final p = await writeBytes('slim.sql', utf8.encode(_slimSqlText()));
      expect(await UnifiedImportSniffer.sniff(p), UnifiedImportKind.actressSql);
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(p),
        'actress_library_slim',
      );
    });

    test('GBK 明文 .sql → actressSql＋slim 标记', () async {
      final p = await writeBytes('slim.sql', _gbkEncode(_slimSqlText()));
      expect(await UnifiedImportSniffer.sniff(p), UnifiedImportKind.actressSql);
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(p),
        'actress_library_slim',
      );
    });

    test('gzip 改名 .sql → actressSql＋slim 标记', () async {
      final p = await writeBytes(
        'slim.sql',
        gzip.encode(utf8.encode(_slimSqlText())),
      );
      expect(await UnifiedImportSniffer.sniff(p), UnifiedImportKind.actressSql);
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(p),
        'actress_library_slim',
      );
    });

    test('明文改名 .sql.gz → actressSql＋slim 标记', () async {
      final p = await writeBytes('slim.sql.gz', utf8.encode(_slimSqlText()));
      expect(await UnifiedImportSniffer.sniff(p), UnifiedImportKind.actressSql);
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(p),
        'actress_library_slim',
      );
    });

    test('正名 .sql.gz → actressSql（回归对照）', () async {
      final p = await writeBytes(
        'slim.sql.gz',
        gzip.encode(utf8.encode(_slimSqlText())),
      );
      expect(await UnifiedImportSniffer.sniff(p), UnifiedImportKind.actressSql);
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(p),
        'actress_library_slim',
      );
    });

    test('SQLite 头改名：gzip 本体叫 .sql、明文本体叫 .db.gz 都认 actressDb',
        () async {
      final sqliteBytes = <int>[
        ...'SQLite format 3'.codeUnits,
        0,
        ...List.filled(100, 0),
      ];
      final gzNamedSql = await writeBytes('lib.sql', gzip.encode(sqliteBytes));
      expect(
        await UnifiedImportSniffer.sniff(gzNamedSql),
        UnifiedImportKind.actressDb,
      );
      final plainNamedGz = await writeBytes('lib.db.gz', sqliteBytes);
      expect(
        await UnifiedImportSniffer.sniff(plainNamedGz),
        UnifiedImportKind.actressDb,
      );
    });
  });

  group('女优库 SQL 导入：瘦身转储四形态都导通', () {
    Future<ActressSqlImportResult> runImport(
      String name,
      List<int> bytes,
      _SlimFakeExecutor executor,
    ) async {
      final sqlPath = await writeBytes(name, bytes);
      final livePath = path.join(dir.path, 'target.db');
      await File(livePath).writeAsString('OLDDB');
      final importer = ActressSqlImporter(
        executorFactory: (tempPath) async {
          await File(tempPath).writeAsString('NEWDB');
          return executor;
        },
      );
      return importer.importFile(
        sqlPath: sqlPath,
        dbPath: livePath,
        closeDatabase: () async {},
        onProgress: (_) {},
      );
    }

    test('UTF-8 明文 .sql', () async {
      final executor = _SlimFakeExecutor();
      final result = await runImport(
        'slim.sql',
        utf8.encode(_slimSqlText()),
        executor,
      );
      expect(result.ok, isTrue, reason: result.error);
      expect(result.videos, 2);
      expect(result.playUrls, 2);
    });

    test('明文改名 .sql.gz', () async {
      final executor = _SlimFakeExecutor();
      final result = await runImport(
        'slim.sql.gz',
        utf8.encode(_slimSqlText()),
        executor,
      );
      expect(result.ok, isTrue, reason: result.error);
      expect(result.videos, 2);
    });

    test('gzip 改名 .sql', () async {
      final executor = _SlimFakeExecutor();
      final result = await runImport(
        'slim.sql',
        gzip.encode(utf8.encode(_slimSqlText())),
        executor,
      );
      expect(result.ok, isTrue, reason: result.error);
      expect(result.videos, 2);
    });

    test('GBK 明文 .sql：导通且中文标题原文进执行器', () async {
      final executor = _SlimFakeExecutor();
      final result = await runImport(
        'slim.sql',
        _gbkEncode(_slimSqlText()),
        executor,
      );
      expect(result.ok, isTrue, reason: result.error);
      expect(result.videos, 2);
      expect(
        executor.inserted.any((s) => s.contains('作品一')),
        isTrue,
        reason: 'GBK 整份解码后标题应以原文进入执行器',
      );
      expect(
        executor.inserted.any((s) => s.contains('演员甲')),
        isTrue,
      );
    });
  });

  group('路径统一：读库路径与导入落点逐字一致', () {
    late Directory docs;

    setUp(() async {
      docs = Directory.systemTemp.createTempSync('path_unify_');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method == 'getApplicationDocumentsDirectory') {
              return docs.path;
            }
            return null;
          });
    });

    tearDown(() async {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      if (docs.existsSync()) docs.deleteSync(recursive: true);
    });

    test('actressWorkingDbPath == iosDbPath == documents/actress/女优库.db',
        () async {
      final working = await actressWorkingDbPath();
      final ios = await ActressMytvBind.instance.iosDbPath();
      expect(working, ios);
      expect(working, path.join(docs.path, 'actress', '女优库.db'));
    });

    test('存量迁移：旧落点（documents 根）非空库一次性搬到统一路径',
        () async {
      final legacy = File(path.join(docs.path, '女优库.db'));
      await legacy.writeAsString('LEGACYDB');
      final working = await actressWorkingDbPath();
      expect(working, path.join(docs.path, 'actress', '女优库.db'));
      expect(await File(working).readAsString(), 'LEGACYDB');
      expect(legacy.existsSync(), isFalse);
    });
  });

  group('磁力 staging 分路按内容不按后缀', () {
    test('gzip 的 SQLite 本体改名 .sql：走 .db 路，staging 是解压后的本体',
        () async {
      final sqliteBytes = <int>[
        ...'SQLite format 3'.codeUnits,
        0,
        ...List.filled(100, 7),
      ];
      final source = await writeBytes('magnet.sql', gzip.encode(sqliteBytes));
      final staging = path.join(dir.path, 'staging.db');
      String? validatedPath;
      final outcome = await buildMagnetStagingDb(
        source,
        stagingPath: staging,
        dbValidator: (p) async {
          validatedPath = p;
          return const ActressDbValidation(ok: true);
        },
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(validatedPath, staging);
      final staged = await File(staging).readAsBytes();
      expect(staged.sublist(0, 15), 'SQLite format 3'.codeUnits);
    });

    test('明文 SQL 改名 .db：走 SQL 路', () async {
      final source = await writeBytes('magnet.db', utf8.encode(_slimSqlText()));
      final fake = _FakeSqlImporter();
      final outcome = await buildMagnetStagingDb(
        source,
        stagingPath: path.join(dir.path, 'staging2.db'),
        importer: fake,
        dbValidator: (p) async =>
            const ActressDbValidation(ok: false, error: '不应走 .db 路'),
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(fake.calls, 1);
    });
  });
}
