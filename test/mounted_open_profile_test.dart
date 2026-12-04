// 本地数据库持久化（2026-12-03 批）验收：
// 1. 打开档案存储：落盘可重读（新实例读回）、戳判定。
// 2. 首次打开真文件：探结构 → 分类/总数现算 → 档案落盘。
// 3. 「重启」后打开（全新存储/读者实例、同目录）：按档案
//    直接接上——探结构查询 0 次、全表数分类 0 次，数据照出。
// 4. 文件戳变了（改大小）：重探一次并刷新档案。
// 5. 文件移走：中文「找不到了」+ 档案已清（回未打开态）。
// 6. 探不出作品表：中文原因 + 档案已清。
// 7. 本地数据库页：已打开过/文件找不到了两态文案；点失效
//    条目出中文提示。
// 8. 演员库入口行：排行榜旁边有「本地数据库」，点开落本地
//    数据库页。
//
// sqflite 层照本仓既有挂载测试口径用假后端应答（无 ffi 条
// 件）；文件本身是真文件（存在性/大小/mtime 戳走真文件系
// 统），档案 JSON 落真临时目录、跨实例重读。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;
import 'package:path/path.dart' as path;

import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_film_library.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';
import 'package:fqapp/actress/actress_nvku_page.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_open_profile.dart';

/// 假 sqflite 后端：一张 MacCMS 形表 mac_vod，并数探结构
/// 查询（PRAGMA + 表清单）与全表数分类（GROUP BY）的次数，
/// 用来钉「第二次打开不重探、不重数」。
class _CountingBackend {
  _CountingBackend({this.withWorksTable = true});

  final bool withWorksTable;

  var pragmaCount = 0;
  var tableListCount = 0;
  var groupByCount = 0;
  var _nextId = 0;

  static const _columns = <({String name, int pk})>[
    (name: 'vod_id', pk: 1),
    (name: 'vod_name', pk: 0),
    (name: 'vod_pic', pk: 0),
    (name: 'vod_play_url', pk: 0),
    (name: 'type_name', pk: 0),
  ];

  static const _rows = <Map<String, Object?>>[
    {
      '__mk': 1,
      '__title': '作品一',
      '__cover': 'https://img.example/1.jpg',
      '__cat': '电影',
      '__code': 'ABC-001',
      '__play': 'https://cdn.example/1.m3u8',
    },
    {
      '__mk': 2,
      '__title': '作品二',
      '__cover': 'https://img.example/2.jpg',
      '__cat': '电影',
      '__code': 'ABC-002',
      '__play': 'https://cdn.example/2.m3u8',
    },
    {
      '__mk': 3,
      '__title': '作品三',
      '__cover': 'https://img.example/3.jpg',
      '__cat': '剧集',
      '__code': 'XYZ-003',
      '__play': 'https://cdn.example/3.m3u8',
    },
  ];

  List<Map<String, Object?>> _respond(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': 1},
        ];
      }
      tableListCount++;
      return [
        {'name': 'mac_vod'},
      ];
    }
    if (upper.startsWith('PRAGMA')) {
      pragmaCount++;
      if (!withWorksTable) {
        return [
          {'name': 'whatever', 'pk': 0, 'type': 'TEXT'},
        ];
      }
      return [
        for (final col in _columns)
          {'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
      ];
    }
    if (upper.contains('GROUP BY')) {
      groupByCount++;
      return [
        {'name': '电影', 'c': 2},
        {'name': '剧集', 'c': 1},
      ];
    }
    if (upper.contains('COUNT(*) AS C')) {
      final category = args.whereType<String>().firstOrNull;
      final rows = category == null
          ? _rows
          : [
              for (final row in _rows)
                if (row['__cat'] == category) row,
            ];
      return [
        {'c': rows.length},
      ];
    }
    if (upper.contains('__TITLE')) {
      final limit = args.length >= 2
          ? (args[args.length - 2] as num).toInt()
          : _rows.length;
      final offset = args.isNotEmpty ? (args.last as num).toInt() : 0;
      return _rows.skip(offset).take(limit).toList();
    }
    if (upper.contains('ROWID')) return const [];
    return const [];
  }

  Future<dynamic> invoke(String method, [Object? arguments]) async {
    final args = (arguments as Map?)?.cast<String, Object?>() ?? const {};
    switch (method) {
      case 'openDatabase':
        return ++_nextId;
      case 'closeDatabase':
        return null;
      case 'query':
        final sql = (args['sql'] as String?) ?? '';
        final sqlArgs = (args['arguments'] as List?)?.cast<Object?>() ?? [];
        return _respond(sql, sqlArgs);
      case 'execute':
      case 'insert':
        return null;
      case 'update':
      case 'delete':
        return 0;
      case 'getDatabasesPath':
        return Directory.systemTemp.path;
      case 'databaseExists':
        return true;
      case 'batch':
        return const [];
      default:
        return null;
    }
  }
}

void _installBackend(_CountingBackend backend) {
  databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
}

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async => CatalogPage(const [], page: page);

  @override
  Future<CatalogPage> searchAcross(List<String> sources, String query) async =>
      CatalogPage(const []);

  @override
  Future<void> searchAcrossProgressive(
    List<String> sources,
    String query, {
    required void Function(String source, List<Drama> items) onSite,
    bool Function()? shouldStop,
  }) async {}

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => drama.cover;

  @override
  Future<DramaDetail> detail(Drama drama) async =>
      DramaDetail(drama, const []);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: '');
}

class _FakeFilmService extends FilmLibraryService {
  _FakeFilmService({required super.database});

  @override
  Future<FilmLibraryOpenResult> open() async {
    return const FilmLibraryOpenResult(
      dbPath: '/fake/女优库.db',
      displayPath: '女优库.db',
      strict: true,
      total: 0,
      schema: GenericDbSchema(tables: [], fingerprint: 'test'),
      domain: '',
    );
  }

  @override
  Future<({String key, List<(String, int)> values})> tags() async =>
      (key: '', values: const <(String, int)>[]);

  @override
  Future<List<(String, int)>> typeFolders({
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) async => const [];

  @override
  Future<Map<String, String>> typeFolderCovers({
    required List<String> typeNames,
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) async => const {};

  @override
  Future<List<FilmLibraryEntry>> listFilms({
    String category = '',
    String site = '',
    String actress = '',
    String query = '',
    String typeName = '',
    String videoTag = '',
    String genericTagKey = '',
    int offset = 0,
    int limit = 60,
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late File dbFile;
  late _CountingBackend backend;

  MountedOpenProfileStore profileStore() => MountedOpenProfileStore(
    directoryResolver: () async => tempDir,
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('mounted_profile_test');
    dbFile = File(path.join(tempDir.path, 'sample.db'));
    await dbFile.writeAsBytes(List<int>.filled(2048, 7));
    backend = _CountingBackend();
    _installBackend(backend);
  });

  tearDown(() async {
    databaseFactory = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('打开档案存储', () {
    test('落盘后新实例读回、戳判定对', () async {
      final store = profileStore();
      const mapping = GenericDbTableMapping(
        table: 'mac_vod',
        columns: {
          GenericDbRole.title: 'vod_name',
          GenericDbRole.playUrl: 'vod_play_url',
        },
        allColumns: ['vod_id', 'vod_name', 'vod_play_url'],
        idColumn: 'vod_id',
      );
      await store.save(
        MountedOpenProfile(
          path: dbFile.path,
          sizeBytes: 2048,
          mtimeMs: 123456,
          mapping: mapping,
          relations: const [],
          useRowId: false,
          categories: const [(name: '电影', count: 2)],
          totalCount: 3,
          savedAtMs: 999,
        ),
      );
      // 新实例（模拟进程重启）：内存缓存是空的，走落盘读回。
      final reread = await profileStore().read(dbFile.path);
      expect(reread, isNotNull);
      expect(reread!.mapping.table, 'mac_vod');
      expect(
        reread.mapping.columnFor(GenericDbRole.title),
        'vod_name',
      );
      expect(reread.categories, hasLength(1));
      expect(reread.totalCount, 3);
      expect(
        reread.stampMatches(sizeBytes: 2048, mtimeMs: 123456),
        isTrue,
      );
      expect(
        reread.stampMatches(sizeBytes: 2049, mtimeMs: 123456),
        isFalse,
      );
      expect(
        reread.stampMatches(sizeBytes: 2048, mtimeMs: 123457),
        isFalse,
      );
    });
  });

  group('读者打开（真文件 + 假后端）', () {
    test('首次打开探结构并落档案；重启后按档案接上不重探不重数', () async {
      final store = profileStore();
      final first = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: store,
      );
      expect(first.isOk, isTrue);
      final reader = first.reader!;
      expect(reader.profileBacked, isFalse);
      expect(backend.pragmaCount, greaterThan(0));
      final categories = await reader.categories();
      expect(categories, hasLength(2));
      expect(categories.first, (name: '电影', count: 2));
      expect(await reader.count(), 3);
      await reader.close();
      // 档案已落盘：映射/分类/总数都在。
      final profile = await profileStore().read(dbFile.path);
      expect(profile, isNotNull);
      expect(profile!.categories, hasLength(2));
      expect(profile.totalCount, 3);

      // 「重启」：全新后端计数、全新档案存储实例、同文件同目录。
      backend = _CountingBackend();
      _installBackend(backend);
      final second = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: profileStore(),
      );
      expect(second.isOk, isTrue);
      final reader2 = second.reader!;
      expect(reader2.profileBacked, isTrue);
      // 没重探结构、没全表数分类。
      expect(backend.pragmaCount, 0);
      expect(backend.tableListCount, 0);
      expect(backend.groupByCount, 0);
      final categories2 = await reader2.categories();
      expect(categories2, hasLength(2));
      expect(await reader2.count(), 3);
      expect(backend.groupByCount, 0);
      // 数据照常出。
      final items = await reader2.items(limit: 10);
      expect(items, hasLength(3));
      expect(items.first.title, '作品一');
      await reader2.close();
    });

    test('文件戳变了：重探一次并刷新档案', () async {
      final store = profileStore();
      final first = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: store,
      );
      expect(first.isOk, isTrue);
      await first.reader!.categories();
      await first.reader!.close();
      final before = await profileStore().read(dbFile.path);
      expect(before, isNotNull);

      // 改文件大小（戳变）后重开：必须重探。
      await dbFile.writeAsBytes(List<int>.filled(4096, 9));
      backend = _CountingBackend();
      _installBackend(backend);
      final second = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: profileStore(),
      );
      expect(second.isOk, isTrue);
      expect(second.reader!.profileBacked, isFalse);
      expect(backend.pragmaCount, greaterThan(0));
      await second.reader!.close();
      final after = await profileStore().read(dbFile.path);
      expect(after, isNotNull);
      expect(after!.sizeBytes, 4096);
    });

    test('文件移走：中文「找不到了」+ 档案已清', () async {
      final store = profileStore();
      final first = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: store,
      );
      expect(first.isOk, isTrue);
      await first.reader!.close();
      expect(await profileStore().read(dbFile.path), isNotNull);

      await dbFile.delete();
      final gone = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: profileStore(),
      );
      expect(gone.isOk, isFalse);
      expect(gone.error, contains('挂载的数据库文件找不到了'));
      // 回未打开态：档案清掉。
      expect(await profileStore().read(dbFile.path), isNull);
    });

    test('探不出作品表：中文原因 + 档案已清', () async {
      // 先给同一路径塞一份戳对不上的旧档案。
      final store = profileStore();
      await store.save(
        MountedOpenProfile(
          path: dbFile.path,
          sizeBytes: 1,
          mtimeMs: 1,
          mapping: const GenericDbTableMapping(
            table: 'mac_vod',
            columns: {},
            allColumns: [],
          ),
          relations: const [],
          useRowId: false,
          categories: null,
          totalCount: null,
          savedAtMs: 1,
        ),
      );
      backend = _CountingBackend(withWorksTable: false);
      _installBackend(backend);
      final result = await MountedLibraryReader.open(
        dbFile.path,
        profileStore: profileStore(),
      );
      expect(result.isOk, isFalse);
      expect(result.error, contains('没找到能认的视频列表'));
      expect(await profileStore().read(dbFile.path), isNull);
    });
  });
}
