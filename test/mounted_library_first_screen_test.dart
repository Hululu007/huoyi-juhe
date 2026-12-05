// 挂载库浏览器补令两条验收（2026-12-04 用户录屏令）：
// ① 首屏：第一页作品先行、分类计数后补——计数查询（全表
//    GROUP BY）被闸门挂住时，第一页卡必须先出来；放行后
//    分类片带计数补上。
// ② 切分类不闪空态：新分类取页被闸门挂住时，列表区出转
//    圈、不许出现「这个分类下没有作品」；放行后出新分类卡。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_library_page.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

/// 假 sqflite 后端（与 mounted_library_fix_test 同路、同夹
/// 具形状），多两道可控闸门：计数查询与指定分类的取页查
/// 询可以被挂住，用来钉死先后次序。
class _GatedBackend {
  Completer<void>? groupByGate;
  Completer<void>? categoryItemsGate;
  String? gatedCategory;

  static const _schema = <String, List<({String name, int pk})>>{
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
    ],
  };

  static const _rows = <Map<String, Object?>>[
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
  ];

  var _nextId = 0;

  List<Map<String, Object?>> _respond(String sql, List<Object?> args) {
    final upper = sql.toUpperCase();
    if (upper.contains('SQLITE_MASTER')) {
      if (upper.contains('COUNT(')) {
        return [
          {'COUNT(*)': _schema.length},
        ];
      }
      return [for (final table in _schema.keys) {'name': table}];
    }
    if (upper.startsWith('PRAGMA')) {
      final table = RegExp(r'"([^"]+)"').firstMatch(sql)?.group(1) ?? '';
      return [
        for (final col in _schema[table] ?? const [])
          {'name': col.name, 'pk': col.pk, 'type': 'TEXT'},
      ];
    }
    if (upper.contains('GROUP BY')) {
      final counts = <String, int>{};
      for (final row in _rows) {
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
    if (upper.contains('__TITLE')) {
      var rows = [..._rows];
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
        final upper = sql.toUpperCase();
        if (upper.contains('GROUP BY')) {
          final gate = groupByGate;
          if (gate != null) await gate.future;
        } else if (upper.contains('__TITLE')) {
          final gate = categoryItemsGate;
          final category = sqlArgs.whereType<String>().firstOrNull;
          if (gate != null && category != null && category == gatedCategory) {
            await gate.future;
          }
        }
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

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    databaseFactory = null;
  });

  Future<void> pumpBrowser(
    WidgetTester tester,
    _GatedBackend backend,
  ) async {
    databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
    late final Directory overlayDir;
    late final File dbFile;
    await tester.runAsync(() async {
      overlayDir = await Directory.systemTemp.createTemp('mounted_first_');
      // open() 只查存在性、后端是假件：给一个真文件路径。
      dbFile = File(path.join(overlayDir.path, 'lib.db'));
      await dbFile.writeAsBytes([1]);
    });
    addTearDown(() async {
      try {
        await overlayDir.delete(recursive: true);
      } catch (_) {}
    });
    final entry = MountedLibraryEntry(
      path: dbFile.path,
      name: '测试库.db',
      sizeBytes: 1024,
      mountedAtMs: 0,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: MountedLibraryPage(
          entry: entry,
          repository: _FakeRepository(),
          store: LocalStore(),
          overlayStore: MountedOverlayStore(
            directoryResolver: () async => overlayDir,
          ),
        ),
      ),
    );
  }

  testWidgets('首屏第一页先行：计数被挂住时卡先出、计数后补', (tester) async {
    final backend = _GatedBackend()..groupByGate = Completer<void>();
    await pumpBrowser(tester, backend);

    // 计数查询还挂着：第一页卡必须已经出来，分类片（带计数）
    // 还不许出现。
    await _until(
      tester,
      () => find.text('ABC-001 作品一').evaluate().isNotEmpty,
    );
    expect(find.text('ABC-001 作品一'), findsOneWidget);
    expect(find.text('有码 2'), findsNothing);
    expect(find.text('无码 1'), findsNothing);

    // 放行计数：分类片带计数补上。
    backend.groupByGate!.complete();
    backend.groupByGate = null;
    await _until(tester, () => find.text('有码 2').evaluate().isNotEmpty);
    expect(find.text('有码 2'), findsOneWidget);
    expect(find.text('无码 1'), findsOneWidget);
  });

  testWidgets('切分类取页未回时出转圈、不闪「没有作品」', (tester) async {
    final backend = _GatedBackend();
    await pumpBrowser(tester, backend);
    await _until(tester, () => find.text('有码 2').evaluate().isNotEmpty);
    expect(find.text('ABC-001 作品一'), findsOneWidget);

    // 挂住「无码」分类的取页，点分类片。
    backend.gatedCategory = '无码';
    backend.categoryItemsGate = Completer<void>();
    await tester.tap(find.text('无码 1'));
    await _until(tester, () => find.byType(CircularProgressIndicator).evaluate().isNotEmpty, rounds: 10);

    // 取页未回：只许转圈，不许闪空态文案。
    expect(find.text('这个分类下没有作品'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsWidgets);

    // 放行：新分类的卡出来，空态文案仍不在。
    backend.categoryItemsGate!.complete();
    backend.categoryItemsGate = null;
    await _until(
      tester,
      () => find.text('XYZ-009 作品三').evaluate().isNotEmpty,
    );
    expect(find.text('XYZ-009 作品三'), findsOneWidget);
    expect(find.text('这个分类下没有作品'), findsNothing);
  });
}
