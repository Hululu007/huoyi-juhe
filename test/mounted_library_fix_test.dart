// 挂载两 bug 验收（2026-11-30 用户实报自查）：
// ① 瘦身形库（播放地址在 video_play_urls 副表、作品表
//    本身没有播放列）挂载后：分类计数与点开的作品列表
//    必须对得上——计数＝列表条数。此前读取器只认同表播
//    放列，计数照常出、列表恒空。
// ② 挂载浏览页首屏查询有界：开库一直不返回时超时落中
//    文原因＋重试钮，不许无限转圈。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_library_page.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

/// 假 sqflite 后端（与 mounted_library_test 同路）：按夹具
/// schema 应答结构探针，按别名行应答分类/分页查询。
class _FakeBackend {
  _FakeBackend({required this.schema, required this.rowsByTable});

  final Map<String, List<({String name, int pk})>> schema;
  final Map<String, List<Map<String, Object?>>> rowsByTable;
  var _nextId = 0;

  // 主表取最后一个 FROM：SELECT 列表里可能有副表子查询
  // （瘦身库播放地址子查询），第一个 FROM 是副表的。
  String _tableOf(String sql) =>
      RegExp(r'FROM "([^"]+)"').allMatches(sql).lastOrNull?.group(1) ?? '';

  List<Map<String, Object?>> _respond(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': schema.length},
        ];
      }
      return [for (final table in schema.keys) {'name': table}];
    }
    if (upper.startsWith('PRAGMA')) {
      final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final col in schema[table] ?? const [])
          {'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
      ];
    }
    if (upper.contains('GROUP BY')) {
      // 分类计数：按 __cat 语义对夹具行现算（夹具行以原始
      // 列名存，分类列名 category）。
      final table = _tableOf(sql);
      final counts = <String, int>{};
      for (final row in rowsByTable[table] ?? const []) {
        final name = (row['category']?.toString() ?? '').trim();
        if (name.isEmpty) continue;
        counts[name] = (counts[name] ?? 0) + 1;
      }
      final entries = counts.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return [
        for (final e in entries) {'name': e.key, 'c': e.value},
      ];
    }
    final table = _tableOf(sql);
    var rows = [...(rowsByTable[table] ?? const <Map<String, Object?>>[])];
    if (upper.contains('__TITLE')) {
      final category = args.whereType<String>().firstOrNull;
      if (category != null) {
        rows = [
          for (final row in rows)
            if (row['__cat'] == category) row,
        ];
      }
      final limit = args.length >= 2
          ? (args[args.length - 2] as num).toInt()
          : rows.length;
      final offset = args.isNotEmpty ? (args.last as num).toInt() : 0;
      return rows.skip(offset).take(limit).toList();
    }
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

/// 瘦身形夹具：videos 无播放列（地址在 video_play_urls）。
_FakeBackend _slimBackend() {
  return _FakeBackend(
    schema: {
      'videos': [
        (name: 'vod_id', pk: 1),
        (name: 'title', pk: 0),
        (name: 'pic_url', pk: 0),
        (name: 'category', pk: 0),
        (name: 'tags', pk: 0),
      ],
      'video_play_urls': [
        (name: 'vod_id', pk: 1),
        (name: 'play_url', pk: 2),
      ],
      'actresses': [
        (name: 'cate_id', pk: 1),
        (name: 'name', pk: 0),
        (name: 'avatar', pk: 0),
      ],
    },
    rowsByTable: {
      'videos': [
        {
          '__mk': 'abc-001',
          '__title': 'ABC-001 作品一',
          '__cover': 'https://img.test/1.jpg',
          '__cat': '有码',
          '__code': 'ABC-001',
          '__play': 'https://cdn.test/1.m3u8',
          'category': '有码',
        },
        {
          '__mk': 'abc-002',
          '__title': 'ABC-002 作品二',
          '__cover': 'https://img.test/2.jpg',
          '__cat': '有码',
          '__code': 'ABC-002',
          '__play': 'https://cdn.test/2.m3u8',
          'category': '有码',
        },
        {
          '__mk': 'xyz-009',
          '__title': 'XYZ-009 作品三',
          '__cover': 'https://img.test/3.jpg',
          '__cat': '无码',
          '__code': 'XYZ-009',
          '__play': 'https://cdn.test/3.m3u8',
          'category': '无码',
        },
      ],
    },
  );
}

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory('all', '全部')];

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
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, const []);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: '');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    databaseFactory = null;
  });

  test('瘦身形库：分类计数＝点开列表条数、播放地址经副表取到', () async {
    databaseFactory = buildDatabaseFactory(
      invokeMethod: _slimBackend().invoke,
    );
    final dir = await Directory.systemTemp.createTemp('mounted_fix_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File(path.join(dir.path, 'slim.db'));
    await file.writeAsBytes([1]); // open() 只查存在性，后端是假件

    final result = await MountedLibraryReader.open(file.path);
    expect(result.isOk, isTrue, reason: result.error ?? '');
    final reader = result.reader!;

    final categories = await reader.categories();
    final byName = {for (final c in categories) c.name: c.count};
    expect(byName['有码'], 2);
    expect(byName['无码'], 1);

    // 计数＝列表条数（逐分类对账）。
    for (final category in categories) {
      final items = await reader.items(category: category.name, limit: 60);
      expect(
        items.length,
        category.count,
        reason: '分类「${category.name}」计数与列表对不上',
      );
      expect(
        items.every((item) => item.rawPlay.isNotEmpty),
        isTrue,
        reason: '播放地址应经 video_play_urls 副表取到',
      );
    }
    final all = await reader.items(limit: 60);
    expect(all.length, 3);
    await reader.close();
  });

  testWidgets('挂载页开库不返回：超时落中文原因＋重试钮、不无限转圈', (
    tester,
  ) async {
    final entry = MountedLibraryEntry(
      path: '/fake/hang.db',
      name: '卡住的库',
      sizeBytes: 1024,
      mountedAtMs: 0,
    );
    final overlayDir = await Directory.systemTemp.createTemp(
      'mounted_overlay_',
    );
    addTearDown(() => overlayDir.delete(recursive: true));
    await tester.pumpWidget(
      MaterialApp(
        home: MountedLibraryPage(
          entry: entry,
          repository: _FakeRepository(),
          store: LocalStore(),
          readerOpener: (_) => Completer<MountedOpenResult>().future,
          overlayStore: MountedOverlayStore(
            directoryResolver: () async => overlayDir,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // 推进过首屏超时上限：落中文原因、转圈消失、有重试。
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('超时'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });
}
