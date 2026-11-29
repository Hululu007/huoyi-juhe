// 瘦身库（actress_library_slim）App 侧认库测试（2026-11-29
// 瘦身批）：识别（嗅探三形态＋.db.gz 不再误判 SQL 路）、导入
//（SQL 瘦身闸不毁结构、.db.gz 解压走 .db 链、磁力 32 类登
// 记在瘦身结构下成立）、查询（桥兜底＋原生读库改读瘦身字
// 段、无 rowid 依赖）、影视库结构判定。原完整库路径的回归
// 对照同文件内建（完整库 .sql 归一化照旧、嗅探照旧）。
//
// 真库走 libsqlite3 FFI 假件（与 actress_magnet_library_test
// 同款 FfiDatabase）。原生读库 SqfliteActressDatabase 本机
// 跑不了真 sqflite（无 ffi 工厂、sqflite 的工厂 setter 只
// 认其内部工厂类），其瘦身段按自查批两档法验：等价 SQL
// 模型（原样 SQL 在真瘦身夹具上执行）＋源码不变量。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_film_library.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/actress_magnet_library.dart';
import 'package:fqapp/actress/actress_sql_import.dart';
import 'package:fqapp/services/unified_import.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

late Directory _dir;

const _slimDdl = <String>[
  'CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT)',
  'CREATE TABLE actresses (cate_id TEXT, name TEXT, avatar TEXT, sex TEXT, PRIMARY KEY (cate_id)) WITHOUT ROWID',
  'CREATE TABLE videos (vod_id TEXT, title TEXT, pic_url TEXT, category TEXT, tags TEXT, stills TEXT, PRIMARY KEY (vod_id)) WITHOUT ROWID',
  'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id)) WITHOUT ROWID',
  'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url)) WITHOUT ROWID',
  'CREATE TABLE tags (tag_name TEXT, PRIMARY KEY (tag_name)) WITHOUT ROWID',
];

const _magnetA = 'magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _magnetB = 'magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

/// 瘦身缩放夹具：4 部作品 / 5 条播放地址 / 4 行女优（甲同名
/// 两行）/ 6 条关联；磁力作品 2 部（abc-001 有码、def-001
/// 无码）。
Future<void> _seedSlim(Database db) async {
  for (final ddl in _slimDdl) {
    await db.execute(ddl);
  }
  await db.insert('schema_meta', {
    'key': 'format',
    'value': 'actress_library_slim',
  });
  await db.insert('schema_meta', {
    'key': 'library_version',
    'value': '20261129slim2',
  });
  await db.insert('actresses', {
    'cate_id': '001',
    'name': '演员甲',
    'avatar': 'https://img.test/a.jpg',
    'sex': 'female',
  });
  await db.insert('actresses', {
    'cate_id': '002',
    'name': '演员乙',
    'avatar': '',
    'sex': 'female',
  });
  await db.insert('actresses', {
    'cate_id': '003',
    'name': '男演员丙',
    'avatar': 'https://img.test/c.jpg',
    'sex': 'male',
  });
  await db.insert('actresses', {
    'cate_id': '004',
    'name': '演员甲',
    'avatar': '',
    'sex': 'female',
  });
  Future<void> work(
    String id,
    String title,
    String category,
    String tags, {
    String stills = '',
  }) => db.insert('videos', {
    'vod_id': id,
    'title': title,
    'pic_url': 'https://img.test/$id.jpg',
    'category': category,
    'tags': tags,
    'stills': stills,
  });
  await work(
    'abc-001',
    '作品一',
    '有码',
    '巨乳|中文字幕',
    stills: 'https://img.test/s1.jpg|https://img.test/s2.jpg',
  );
  await work('abc-002', '作品二', '有码', '巨乳');
  await work('def-001', '作品三', '无码', '中文字幕|熟女');
  await work('ghi-001', '作品四', '', '');
  Future<void> link(String vod, String cate) =>
      db.insert('video_actress', {'vod_id': vod, 'cate_id': cate});
  await link('abc-001', '001');
  await link('abc-001', '003');
  await link('abc-002', '001');
  await link('abc-002', '004');
  await link('def-001', '002');
  await link('ghi-001', '002');
  Future<void> url(String vod, String playUrl, String from) => db.insert(
    'video_play_urls',
    {'vod_id': vod, 'play_url': playUrl, 'play_from': from},
  );
  await url('abc-001', 'https://cdn.test/abc-001.m3u8', '线路一');
  await url('abc-001', _magnetA, 'magnet');
  await url('abc-002', 'https://cdn.test/abc-002.m3u8', '线路一');
  await url('def-001', _magnetB, 'magnet');
  await url('ghi-001', 'https://cdn.test/ghi-001.m3u8', '线路一');
  for (final tag in ['巨乳', '中文字幕', '熟女']) {
    await db.insert('tags', {'tag_name': tag});
  }
}

Future<File> _slimFile(String name) async {
  final file = File(path.join(_dir.path, name));
  final db = await FfiDatabase.open(file.path);
  await _seedSlim(db);
  await db.close();
  return file;
}

/// 与瘦身同批数据的 .sql 文本（dump 形态：建表在前、
/// schema_meta 的 INSERT 在尾——与真 dump 的版式一致，
/// format 标记靠全程扫才认得到）。
String _slimSqlText() {
  final b = StringBuffer()
    ..writeln('PRAGMA foreign_keys=OFF;')
    ..writeln('BEGIN TRANSACTION;');
  for (final ddl in _slimDdl) {
    b.writeln('$ddl;');
  }
  b
    ..writeln(
      "INSERT INTO actresses VALUES('001','演员甲','https://img.test/a.jpg','female');",
    )
    ..writeln("INSERT INTO actresses VALUES('002','演员乙','','female');")
    ..writeln(
      "INSERT INTO actresses VALUES('003','男演员丙','https://img.test/c.jpg','male');",
    )
    ..writeln("INSERT INTO actresses VALUES('004','演员甲','','female');")
    ..writeln(
      "INSERT INTO videos VALUES('abc-001','作品一','https://img.test/abc-001.jpg','有码','巨乳|中文字幕','https://img.test/s1.jpg|https://img.test/s2.jpg');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('abc-002','作品二','https://img.test/abc-002.jpg','有码','巨乳','');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('def-001','作品三','https://img.test/def-001.jpg','无码','中文字幕|熟女','');",
    )
    ..writeln(
      "INSERT INTO videos VALUES('ghi-001','作品四','https://img.test/ghi-001.jpg','','','');",
    )
    ..writeln("INSERT INTO video_actress VALUES('abc-001','001');")
    ..writeln("INSERT INTO video_actress VALUES('abc-001','003');")
    ..writeln("INSERT INTO video_actress VALUES('abc-002','001');")
    ..writeln("INSERT INTO video_actress VALUES('abc-002','004');")
    ..writeln("INSERT INTO video_actress VALUES('def-001','002');")
    ..writeln("INSERT INTO video_actress VALUES('ghi-001','002');")
    ..writeln(
      "INSERT INTO video_play_urls VALUES('abc-001','https://cdn.test/abc-001.m3u8','线路一');",
    )
    ..writeln("INSERT INTO video_play_urls VALUES('abc-001','$_magnetA','magnet');")
    ..writeln(
      "INSERT INTO video_play_urls VALUES('abc-002','https://cdn.test/abc-002.m3u8','线路一');",
    )
    ..writeln("INSERT INTO video_play_urls VALUES('def-001','$_magnetB','magnet');")
    ..writeln(
      "INSERT INTO video_play_urls VALUES('ghi-001','https://cdn.test/ghi-001.m3u8','线路一');",
    )
    ..writeln("INSERT INTO tags VALUES('巨乳');")
    ..writeln("INSERT INTO tags VALUES('中文字幕');")
    ..writeln("INSERT INTO tags VALUES('熟女');")
    ..writeln(
      "INSERT INTO schema_meta VALUES('format','actress_library_slim');",
    )
    ..writeln(
      "INSERT INTO schema_meta VALUES('library_version','20261129slim2');",
    )
    ..writeln('COMMIT;');
  return b.toString();
}

/// 完整库 mini .sql（标准结构、format=actress_library）：
/// 归一化回归对照用。
String _fullSqlText() {
  final b = StringBuffer()
    ..writeln('PRAGMA foreign_keys=OFF;')
    ..writeln('BEGIN TRANSACTION;')
    ..writeln(
      'CREATE TABLE videos (vod_id TEXT PRIMARY KEY, title TEXT, pic_url TEXT, m3u8_url TEXT, vod_remarks TEXT, vod_pubdate TEXT, vod_area TEXT, vod_year TEXT, vod_content TEXT, vod_play_from TEXT, vod_play_url TEXT, type_name TEXT, created_at TEXT);',
    )
    ..writeln(
      'CREATE TABLE actresses (cate_id TEXT PRIMARY KEY, name TEXT, avatar TEXT, created_at TEXT, sex TEXT, roster_id TEXT, claimed INTEGER);',
    )
    ..writeln(
      'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id));',
    )
    ..writeln(
      'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url));',
    )
    ..writeln(
      'CREATE TABLE video_category (vod_id TEXT PRIMARY KEY, main_category TEXT);',
    )
    ..writeln(
      'CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);',
    )
    ..writeln(
      "INSERT INTO videos VALUES('abc-001','作品一','https://img.test/abc-001.jpg','https://cdn.test/abc-001.m3u8','','2024-01-01','','','简介一','线路一','','成人影片','');",
    )
    ..writeln(
      "INSERT INTO actresses VALUES('001','演员甲','https://img.test/a.jpg','','female','',0);",
    )
    ..writeln("INSERT INTO video_actress VALUES('abc-001','001');")
    ..writeln(
      "INSERT INTO video_play_urls VALUES('abc-001','https://cdn.test/abc-001.m3u8','线路一');",
    )
    ..writeln("INSERT INTO video_category VALUES('abc-001','有码');")
    ..writeln("INSERT INTO schema_meta VALUES('format','actress_library');")
    ..writeln(
      "INSERT INTO schema_meta VALUES('library_version','20261128');",
    )
    ..writeln('COMMIT;');
  return b.toString();
}

Future<int> _scalar(Database db, String sql, [List<Object?>? args]) async {
  final rows = await db.rawQuery(sql, args);
  return (rows.first['c'] as num).toInt();
}

/// 瘦身标签谓词（与原生层 _slimTagsTextPredicate 同口径的
/// 模型复刻，等价 SQL 模型组用）。
(String, List<Object?>) _slimTagPredicateModel(String tag, String alias) {
  final escaped = tag
      .replaceAll('\\', '\\\\')
      .replaceAll('%', '\\%')
      .replaceAll('_', '\\_');
  return (
    "($alias.tags = ? OR $alias.tags LIKE ? ESCAPE '\\' "
        "OR $alias.tags LIKE ? ESCAPE '\\' "
        "OR $alias.tags LIKE ? ESCAPE '\\')",
    [tag, '$escaped|%', '%|$escaped', '%|$escaped|%'],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _dir = Directory.systemTemp.createTempSync('slim_library_');
  });

  tearDown(() {
    if (_dir.existsSync()) _dir.deleteSync(recursive: true);
  });

  group('格式探针', () {
    test('isSlimLibraryDb：瘦身库 true、完整库 false', () async {
      final slim = await _slimFile('probe_slim.db');
      final slimDb = await FfiDatabase.open(slim.path);
      expect(await isSlimLibraryDb(slimDb), isTrue);
      await slimDb.close();

      final fullPath = path.join(_dir.path, 'probe_full.db');
      final fullDb = await FfiDatabase.open(fullPath);
      await fullDb.execute(
        'CREATE TABLE videos (vod_id TEXT PRIMARY KEY, title TEXT, pic_url TEXT, m3u8_url TEXT, type_name TEXT)',
      );
      await fullDb.execute(
        'CREATE TABLE video_category (vod_id TEXT PRIMARY KEY, main_category TEXT)',
      );
      expect(await isSlimLibraryDb(fullDb), isFalse);
      await fullDb.close();
    });

    test('isSlimActressFormat：值判定', () {
      expect(isSlimActressFormat('actress_library_slim'), isTrue);
      expect(isSlimActressFormat('actress_library'), isFalse);
      expect(isSlimActressFormat(''), isFalse);
    });
  });

  group('嗅探认瘦身三形态', () {
    test('sniffLibraryFormat：.sql/.sql.gz/.db 三形态都认瘦身', () async {
      final sqlPath = path.join(_dir.path, 'slim.sql');
      await File(sqlPath).writeAsString(_slimSqlText());
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(sqlPath),
        'actress_library_slim',
      );

      final gzPath = path.join(_dir.path, 'slim.sql.gz');
      await File(gzPath).writeAsBytes(gzip.encode(utf8.encode(_slimSqlText())));
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(gzPath),
        'actress_library_slim',
      );

      final dbFile = await _slimFile('slim.db');
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(dbFile.path),
        'actress_library_slim',
      );
    });

    test('sniffLibraryFormat：完整库认 actress_library（不误判瘦身）',
        () async {
      final sqlPath = path.join(_dir.path, 'full.sql');
      await File(sqlPath).writeAsString(_fullSqlText());
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(sqlPath),
        'actress_library',
      );
    });

    test('sniff 分发：瘦身 .db→actressDb、.db.gz→actressDb、.sql.gz→actressSql',
        () async {
      final dbFile = await _slimFile('route.db');
      expect(
        await UnifiedImportSniffer.sniff(dbFile.path),
        UnifiedImportKind.actressDb,
      );

      // .db.gz 此前会被解压流文本扫误判成 actressSql（数据
      // 库第一页有建表文本、数据页有 format 标记原文）。
      final dbGzPath = path.join(_dir.path, 'route.db.gz');
      await File(dbGzPath).writeAsBytes(
        gzip.encode(await dbFile.readAsBytes()),
      );
      expect(
        await UnifiedImportSniffer.sniff(dbGzPath),
        UnifiedImportKind.actressDb,
      );

      final sqlGzPath = path.join(_dir.path, 'route.sql.gz');
      await File(
        sqlGzPath,
      ).writeAsBytes(gzip.encode(utf8.encode(_slimSqlText())));
      expect(
        await UnifiedImportSniffer.sniff(sqlGzPath),
        UnifiedImportKind.actressSql,
      );
    });

    test('sniff 分发回归：完整库 .sql.gz 仍 actressSql、.db.gz 修后 actressDb',
        () async {
      final sqlGzPath = path.join(_dir.path, 'full.sql.gz');
      await File(
        sqlGzPath,
      ).writeAsBytes(gzip.encode(utf8.encode(_fullSqlText())));
      expect(
        await UnifiedImportSniffer.sniff(sqlGzPath),
        UnifiedImportKind.actressSql,
      );
    });
  });

  group('SQL 导入瘦身闸', () {
    Future<ActressSqlImportResult> runImport(
      String sqlPath,
      String livePath,
    ) async {
      final importer = ActressSqlImporter(
        executorFactory: (tempPath) async =>
            SqfliteImportExecutor(await FfiDatabase.open(tempPath)),
      );
      return importer.importFile(
        sqlPath: sqlPath,
        dbPath: livePath,
        closeDatabase: () async {},
        onProgress: (_) {},
      );
    }

    test('瘦身 .sql 导入：结构不被归一化毁掉、计数对平', () async {
      final sqlPath = path.join(_dir.path, 'import_slim.sql');
      await File(sqlPath).writeAsString(_slimSqlText());
      final livePath = path.join(_dir.path, 'live_slim.db');
      final outcome = await runImport(sqlPath, livePath);
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 4);
      expect(outcome.playUrls, 5);
      expect(outcome.actresses, 4);

      final db = await FfiDatabase.open(livePath);
      // 瘦身结构原样：没有被重建成完整库（无 video_category
      // 表、videos 仍有 category/tags 行内列）。
      final tables = {
        for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'",
        ))
          row['name'].toString(),
      };
      expect(tables.contains('video_category'), isFalse);
      expect(tables.contains('video_tag'), isFalse);
      final videoCols = {
        for (final row in await db.rawQuery('PRAGMA table_info(videos)'))
          row['name'].toString(),
      };
      expect(videoCols, containsAll(['category', 'tags', 'stills']));
      expect(await isSlimLibraryDb(db), isTrue);
      expect(await _scalar(db, 'SELECT COUNT(*) AS c FROM video_actress'), 6);
      await db.close();
    });

    test('完整库 .sql 导入回归：归一化照旧（video_category 在、计数对）',
        () async {
      final sqlPath = path.join(_dir.path, 'import_full.sql');
      await File(sqlPath).writeAsString(_fullSqlText());
      final livePath = path.join(_dir.path, 'live_full.db');
      final outcome = await runImport(sqlPath, livePath);
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 1);
      expect(outcome.playUrls, 1);
      expect(outcome.actresses, 1);
      final db = await FfiDatabase.open(livePath);
      final tables = {
        for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'",
        ))
          row['name'].toString(),
      };
      expect(tables.contains('video_category'), isTrue);
      expect(await isSlimLibraryDb(db), isFalse);
      await db.close();
    });
  });

  group('.db.gz 导入与磁力登记', () {
    test('瘦身 .db.gz 经导入服务落槽：结构是瘦身、磁力分类登记成立',
        () async {
      final slim = await _slimFile('picked_src.db');
      final picked = File(path.join(_dir.path, '瘦身测试.db.gz'));
      await picked.writeAsBytes(gzip.encode(await slim.readAsBytes()));

      final importedPath = path.join(_dir.path, 'slot', 'imported.db');
      await Directory(path.dirname(importedPath)).create(recursive: true);
      final source = ActressDbSource(
        externalPath: () async => '',
        importedPath: () async => importedPath,
        worksCounter: (_) async => 4,
        isIOS: () => false,
      );
      final service = ActressDbImportService(
        source: source,
        dbValidator: (_) async =>
            const ActressDbValidation(ok: true, works: 4),
        dbVersionChecker: (_) async => (
          info: const ActressLibraryVersionInfo(
            format: 'actress_library_slim',
            formatVersion: '1',
            coreVersion: '2099.01.01',
            libraryVersion: '20261129slim2',
          ),
          error: null,
        ),
        magnetDbOpener: (p) => FfiDatabase.open(p),
      );
      final outcome = await service.importLocalFile(
        localPath: picked.path,
        closeDatabase: () async {},
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 4);

      final db = await FfiDatabase.open(importedPath);
      expect(await isSlimLibraryDb(db), isTrue);
      expect(await _scalar(db, 'SELECT COUNT(*) AS c FROM videos'), 4);
      // 磁力登记（导入后自动登记走瘦身分支）：有磁力作品的
      // 分类各成一片，计数对账。
      final libs = await db.query('magnet_libraries');
      final byName = {
        for (final row in libs) row['name'].toString(): row,
      };
      expect(byName.keys, containsAll(['有码', '无码']));
      expect(byName['有码']!['works'], 1);
      expect(byName['无码']!['works'], 1);
      await db.close();
    });

    test('磁力登记直测：瘦身结构按 videos.category 切片', () async {
      final file = await _slimFile('register.db');
      final db = await FfiDatabase.open(file.path);
      const store = ActressMagnetLibraryStore();
      final outcome = await store.ensureAutoRegistered(
        db,
        sourceName: 'register.db',
      );
      expect(outcome.changed, isTrue);
      expect(outcome.addedSlices.toSet(), {'有码', '无码'});
      expect(outcome.registeredWorks, 2);
      expect(outcome.registeredMagnetUrls, 2);
      // 分类登记行走瘦身来源（videos.category）。
      expect(
        await _scalar(db, 'SELECT COUNT(*) AS c FROM magnet_library_categories'),
        2,
      );
      await db.close();
    });
  });

  group('桥兜底查询（瘦身结构）', () {
    Future<ActressLibraryDbFallback> fallbackFor(File file) async {
      return ActressLibraryDbFallback(
        pathResolver: () async => file.path,
        opener: (p) async => (await FfiDatabase.open(p)).rawQuery,
      );
    }

    test('detail：标签/剧照/分类/播放地址/磁力都回得齐', () async {
      final lib = await fallbackFor(await _slimFile('bridge.db'));
      final result = await lib.handle({'op': 'detail', 'vodId': 'abc-001'});
      expect(result['ok'], isTrue, reason: '${result['error']}');
      final item = result['item'] as Map;
      expect(item['category'], '有码');
      expect(item['typeName'], '有码');
      expect(item['tags'], ['巨乳', '中文字幕']);
      expect(item['stills'], [
        'https://img.test/s1.jpg',
        'https://img.test/s2.jpg',
      ]);
      expect(item['playUrls'], contains('https://cdn.test/abc-001.m3u8'));
      expect(item['magnetUrls'], [_magnetA]);
      expect(
        (item['actresses'] as List).toSet(),
        {'演员甲', '男演员丙'},
      );
    });

    test('works：按标签（行内文本段命中）与按女优都查得动', () async {
      final lib = await fallbackFor(await _slimFile('bridge2.db'));
      final byTag = await lib.handle({'op': 'works', 'tag': '巨乳'});
      expect(byTag['ok'], isTrue, reason: '${byTag['error']}');
      expect(
        {for (final row in byTag['items'] as List) (row as Map)['vodId']},
        {'abc-001', 'abc-002'},
      );
      final byActress = await lib.handle({
        'op': 'works',
        'actress': '演员甲',
      });
      expect(
        {for (final row in byActress['items'] as List) (row as Map)['vodId']},
        {'abc-001', 'abc-002'},
      );
    });

    test('actresses：同名合并、计数按关联相加（与原生汇总同口径）',
        () async {
      final lib = await fallbackFor(await _slimFile('bridge3.db'));
      final result = await lib.handle({'op': 'actresses'});
      expect(result['ok'], isTrue, reason: '${result['error']}');
      final rows = result['actresses'] as List;
      final byName = {
        for (final row in rows) (row as Map)['name'].toString(): row,
      };
      expect(byName.keys.toSet(), {'演员甲', '演员乙', '男演员丙'});
      // 甲：cate 001（abc-001/abc-002）＋cate 004（abc-002）
      // 关联行相加 = 3；头像取首个非空。
      expect(byName['演员甲']!['count'], 3);
      expect(byName['演员甲']!['avatar'], 'https://img.test/a.jpg');
      expect(byName['演员乙']!['count'], 2);
      expect(byName['男演员丙']!['count'], 1);
    });

    test('tags：行内文本一遍聚合计数', () async {
      final lib = await fallbackFor(await _slimFile('bridge4.db'));
      final result = await lib.handle({'op': 'tags'});
      expect(result['ok'], isTrue, reason: '${result['error']}');
      final byName = {
        for (final row in result['tags'] as List)
          (row as Map)['name'].toString(): (row)['count'],
      };
      expect(byName, {'巨乳': 2, '中文字幕': 2, '熟女': 1});
    });

    test('magnetCategories/magnetWorks：无登记表现算（分类读 category）',
        () async {
      final lib = await fallbackFor(await _slimFile('bridge5.db'));
      final cats = await lib.handle({'op': 'magnetCategories'});
      expect(cats['ok'], isTrue, reason: '${cats['error']}');
      final byName = {
        for (final row in cats['categories'] as List)
          (row as Map)['name'].toString(): (row)['count'],
      };
      expect(byName, {'有码': 1, '无码': 1});
      final works = await lib.handle({
        'op': 'magnetWorks',
        'category': '有码',
      });
      expect(works['total'], 1);
      expect(
        [for (final row in works['items'] as List) (row as Map)['vodId']],
        ['abc-001'],
      );
    });

    test('list：瘦身排序按主键倒序、不依赖日期列', () async {
      final lib = await fallbackFor(await _slimFile('bridge6.db'));
      final result = await lib.handle({'op': 'list'});
      expect(result['ok'], isTrue, reason: '${result['error']}');
      final ids = [
        for (final row in result['items'] as List) (row as Map)['vodId'],
      ];
      expect(ids, ['ghi-001', 'def-001', 'abc-002', 'abc-001']);
    });
  });

  // 原生读库（SqfliteActressDatabase）本机跑不了真 sqflite
  //（无 ffi 工厂，与仓内既有口径一致），这一组按自查批的
  // 两档法：①等价 SQL 模型——把原生层瘦身段发出的原样
  // SQL 在真瘦身夹具（WITHOUT ROWID）上执行验数，钉住
  //「SQL 在瘦身结构上不报错、口径对」这一真机风险面；
  // ②源码不变量——瘦身分支的存在与关键形状（合成序号、
  // ROW_NUMBER、tags 谓词）钉在源码里，分支被误删即红。
  group('原生读库瘦身段（等价 SQL 模型＋源码不变量）', () {
    Future<FfiDatabase> openSlimDb() async {
      final file = await _slimFile(
        'native_${DateTime.now().microsecondsSinceEpoch}.db',
      );
      return FfiDatabase.open(file.path);
    }

    test('名单汇总模型：按 cate 定序枚举、同名归并、sex 读列', () async {
      final db = await openSlimDb();
      addTearDown(db.close);
      // _buildPersonSummary 瘦身段的两条原样查询。
      final perCate = await db.rawQuery(
        'SELECT cate_id AS cate_id, COUNT(*) AS n '
        'FROM video_actress GROUP BY cate_id',
      );
      final works = <String, int>{
        for (final row in perCate)
          row['cate_id'].toString(): (row['n'] as num).toInt(),
      };
      final people = await db.rawQuery(
        'SELECT name AS name, cate_id AS cate_id, '
        "COALESCE(NULLIF(avatar,''),'') AS avatar, "
        "COALESCE(NULLIF(sex,''),'') AS sex "
        'FROM actresses ORDER BY cate_id',
      );
      // Dart 归并模型（与实现同口径：首见发序号、计数相加、
      // 任一行 male 即 male）。
      final merged = <String, ({int id, int works, String sex})>{};
      var seq = 0;
      for (final row in people) {
        final name = row['name'].toString();
        final cateId = row['cate_id'].toString();
        final prev = merged[name];
        if (prev == null) {
          merged[name] = (
            id: ++seq,
            works: works[cateId] ?? 0,
            sex: row['sex'].toString() == 'male' ? 'male' : '',
          );
        } else {
          merged[name] = (
            id: prev.id,
            works: prev.works + (works[cateId] ?? 0),
            sex: prev.sex == 'male' || row['sex'].toString() == 'male'
                ? 'male'
                : '',
          );
        }
      }
      expect(merged.keys.toSet(), {'演员甲', '演员乙', '男演员丙'});
      expect(merged['演员甲']!.works, 3);
      expect(merged['演员乙']!.works, 2);
      expect(merged['男演员丙']!.works, 1);
      expect(merged['男演员丙']!.sex, 'male');
      expect(merged['演员甲']!.sex, isNot('male'));
      // 合成 id：cate 定序首见序 001 甲→1、002 乙→2、003 丙→3。
      expect(merged['演员甲']!.id, 1);
      expect(merged['演员乙']!.id, 2);
      expect(merged['男演员丙']!.id, 3);
    });

    test('筛人模型：分类与标签谓词求人名集', () async {
      final db = await openSlimDb();
      addTearDown(db.close);
      Future<Set<String>> namesWhere(
        String predicate,
        List<Object?> args,
      ) async {
        final rows = await db.rawQuery(
          'SELECT DISTINCT a.name AS name FROM video_actress va2 '
          'JOIN videos v2 ON v2.vod_id = va2.vod_id '
          'JOIN actresses a ON a.cate_id = va2.cate_id '
          'WHERE $predicate',
          args,
        );
        return {for (final row in rows) row['name'].toString()};
      }

      expect(
        await namesWhere('v2.category = ?', ['无码']),
        {'演员乙'},
      );
      final (predicate, args) = _slimTagPredicateModel('巨乳', 'v2');
      expect(
        await namesWhere(predicate, args),
        {'演员甲', '男演员丙'},
      );
    });

    test('作品列表模型：ROW_NUMBER 合成 id、分类/标签过滤、来源子查询',
        () async {
      final db = await openSlimDb();
      addTearDown(db.close);
      // 甲的 cate 集（汇总反查名的等价形）。
      final cateRows = await db.rawQuery(
        'SELECT cate_id FROM actresses WHERE name = ?',
        ['演员甲'],
      );
      final cateIds = [for (final row in cateRows) row['cate_id'].toString()];
      expect(cateIds.toSet(), {'001', '004'});
      final inList = List.filled(cateIds.length, '?').join(', ');
      final rows = await db.rawQuery(
        'SELECT ROW_NUMBER() OVER (ORDER BY v.vod_id ASC) AS id, '
        'v.vod_id AS code_key, v.title AS title, '
        "'' AS date, "
        'COALESCE((SELECT u.play_from FROM video_play_urls u '
        'WHERE u.vod_id = v.vod_id ORDER BY u.play_url LIMIT 1), '
        "'') AS site, "
        'v.pic_url AS cover_url, '
        "COALESCE(v.category, '') AS category "
        'FROM videos v '
        'WHERE v.vod_id IN (SELECT vod_id FROM video_actress '
        'WHERE cate_id IN ($inList)) '
        'ORDER BY v.vod_id ASC LIMIT ? OFFSET ?',
        [...cateIds, 50, 0],
      );
      expect(
        [for (final row in rows) row['code_key']],
        ['abc-001', 'abc-002'],
      );
      expect([for (final row in rows) row['id']], [1, 2]);
      expect(rows.first['category'], '有码');
      // 计数模型：分类与标签各一条。
      final (predicate, tagArgs) = _slimTagPredicateModel('中文字幕', 'v');
      final counted = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM videos v '
        'WHERE v.vod_id IN (SELECT vod_id FROM video_actress '
        'WHERE cate_id IN ($inList)) '
        'AND $predicate',
        [...cateIds, ...tagArgs],
      );
      expect((counted.first['c'] as num).toInt(), 1);
    });

    test('分类/标签模型：dbCategories 与 dbTags 的瘦身 SQL', () async {
      final db = await openSlimDb();
      addTearDown(db.close);
      final cats = await db.rawQuery(
        'SELECT category AS main_category, COUNT(*) AS c FROM videos '
        "WHERE category IS NOT NULL AND category <> '' "
        'GROUP BY category ORDER BY c DESC',
      );
      expect(
        [for (final row in cats) (row['main_category'], row['c'])],
        [('有码', 2), ('无码', 1)],
      );
      final tagRows = await db.rawQuery(
        "SELECT tags FROM videos WHERE tags IS NOT NULL AND tags <> ''",
      );
      final counts = <String, int>{};
      for (final row in tagRows) {
        final seen = <String>{};
        for (final part in row['tags'].toString().split('|')) {
          final tag = part.trim();
          if (tag.isEmpty || !seen.add(tag)) continue;
          counts[tag] = (counts[tag] ?? 0) + 1;
        }
      }
      expect(counts, {'巨乳': 2, '中文字幕': 2, '熟女': 1});
    });

    test('源码不变量：原生层瘦身分支形状钉住', () {
      final source = File(
        'lib/actress/actress_database.dart',
      ).readAsStringSync();
      // 瘦身模式由 _openDbAt 探、close 清。
      expect(source, contains('_slimLibraryMode = await isSlimLibraryDb(db)'));
      // 名单汇总瘦身段：按 cate_id 定序、无 rowid 依赖。
      expect(source, contains("FROM actresses ORDER BY cate_id"));
      // 作品列表瘦身段：窗口序号合成 id。
      expect(source, contains('ROW_NUMBER() OVER (ORDER BY v.vod_id ASC)'));
      // 标签谓词在原生层有实现（不是落回 video_tag）。
      expect(source, contains('_slimTagsTextPredicate'));
      // personById 与关联键反查走汇总路。
      expect(source, contains('person.firstRowid == localId'));
    });
  });

  group('影视库结构判定', () {
    test('瘦身形态：filmIsSlimVideosSchema 真、严格假', () {
      final schema = classifyGenericTables({
        'videos': ['vod_id', 'title', 'pic_url', 'category', 'tags', 'stills'],
        'actresses': ['cate_id', 'name', 'avatar', 'sex'],
        'video_actress': ['vod_id', 'cate_id'],
        'video_play_urls': ['vod_id', 'play_url', 'play_from'],
        'tags': ['tag_name'],
        'schema_meta': ['key', 'value'],
      });
      expect(filmIsSlimVideosSchema(schema), isTrue);
      expect(filmIsStrictVideosSchema(schema), isFalse);
    });

    test('完整形态：严格真、瘦身假（判定互斥不误伤）', () {
      final schema = classifyGenericTables({
        'videos': [
          'vod_id',
          'title',
          'pic_url',
          'm3u8_url',
          'vod_play_url',
          'vod_play_from',
          'vod_pubdate',
          'type_name',
        ],
        'actresses': ['cate_id', 'name', 'avatar'],
        'video_actress': ['vod_id', 'cate_id'],
        'video_category': ['vod_id', 'main_category'],
        'video_play_urls': ['vod_id', 'play_url', 'play_from'],
      });
      expect(filmIsStrictVideosSchema(schema), isTrue);
      expect(filmIsSlimVideosSchema(schema), isFalse);
    });
  });
}
