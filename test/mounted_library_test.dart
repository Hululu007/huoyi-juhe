// 挂载库（2026-11-29 定版）验收·数据层：
// 1. 登记存储：挂载/取消挂载只登记不删文件、落盘可重读。
// 2. 目录扫描：只要 .db、跳过空文件/残留后缀/排除名单。
// 3. 容错读取器：MacCMS 形/异名形/女优库形三种结构都只
//    取四样（分类/标题/封面/播放链接），多余列不读；认不
//    出的库给中文原因不崩。
// 4. 打包链接拆集：多集 # 分隔、名称$链接、多线路 $$$、
//    JSON 形态、同址去重、磁力识别。
// 5. 失效判定纯函数：标题（空/哈希/乱码/magnet 串）、封
//    面（空/非 http）。
// 6. 覆盖层存储：键＝挂载库路径|行键，写后读回、按库分拣。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/actress/mounted_library_detail_page.dart';
import 'package:fqapp/actress/mounted_library_page.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

import 'actress_fixtures.dart';

/// 假 sqflite 后端：按夹具 schema 应答结构探针（表名/
/// PRAGMA），按别名行应答读取器的分类/计数/分页查询。
class _MountedFakeBackend {
  _MountedFakeBackend({
    required this.schema,
    required this.rowsByTable,
    required this.categoriesByTable,
  });

  /// 表名 → 列（name/pk）。
  final Map<String, List<({String name, int pk})>> schema;

  /// 表名 → 作品行（读取器 SELECT 的别名键形态）。
  final Map<String, List<Map<String, Object?>>> rowsByTable;

  /// 表名 → 分类 distinct 行。
  final Map<String, List<({String name, int count})>> categoriesByTable;

  var _nextId = 0;

  String _tableOf(String sql) =>
      RegExp(r'FROM "([^"]+)"').firstMatch(sql)?.group(1) ?? '';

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
    if (upper.contains('ROWID')) return const [];
    if (upper.contains('GROUP BY')) {
      final table = _tableOf(sql);
      return [
        for (final c in categoriesByTable[table] ?? const [])
          {'name': c.name, 'c': c.count},
      ];
    }
    final table = _tableOf(sql);
    List<Map<String, Object?>> rows = [
      ...(rowsByTable[table] ?? const <Map<String, Object?>>[]),
    ];
    final category = args.whereType<String>().firstOrNull;
    if (category != null) {
      rows = [for (final row in rows) if (row['__cat'] == category) row];
    }
    if (upper.contains('COUNT(*) AS C')) {
      return [
        {'c': rows.length},
      ];
    }
    if (upper.contains('__TITLE')) {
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

void _installBackend(_MountedFakeBackend backend) {
  databaseFactory = buildDatabaseFactory(invokeMethod: backend.invoke);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    databaseFactory = null;
  });

  group('打包链接拆集（splitMountedPlayField）', () {
    test('空串无集', () {
      expect(splitMountedPlayField(''), isEmpty);
      expect(splitMountedPlayField('   '), isEmpty);
    });

    test('裸地址单集叫正片', () {
      final episodes = splitMountedPlayField('https://cdn.example/x.m3u8');
      expect(episodes, hasLength(1));
      expect(episodes.single.name, '正片');
      expect(episodes.single.url, 'https://cdn.example/x.m3u8');
      expect(episodes.single.isMagnet, isFalse);
    });

    test('多集 # 分隔＋名称\$链接', () {
      final episodes = splitMountedPlayField(
        '第1集\$https://cdn.example/a1.m3u8#第2集\$https://cdn.example/a2.m3u8',
      );
      expect(episodes, hasLength(2));
      expect(episodes[0].name, '第1集');
      expect(episodes[0].url, 'https://cdn.example/a1.m3u8');
      expect(episodes[1].name, '第2集');
      expect(episodes[1].url, 'https://cdn.example/a2.m3u8');
    });

    test('多线路 \$\$\$ 分段带线路标', () {
      final episodes = splitMountedPlayField(
        '正片\$https://cdn.example/a.m3u8\$\$\$正片\$https://cdn.example/b.m3u8',
      );
      expect(episodes, hasLength(2));
      expect(episodes[0].sourceLabel, '线路1');
      expect(episodes[1].sourceLabel, '线路2');
    });

    test('同址去重保序', () {
      final episodes = splitMountedPlayField(
        '正片\$https://cdn.example/a.m3u8#备用\$https://cdn.example/a.m3u8',
      );
      expect(episodes, hasLength(1));
    });

    test('JSON 数组形态', () {
      final episodes = splitMountedPlayField(
        '[{"name":"正片","url":"https://cdn.example/j.m3u8"}]',
      );
      expect(episodes, hasLength(1));
      expect(episodes.single.url, 'https://cdn.example/j.m3u8');
    });

    test('磁力整串识别', () {
      final episodes = splitMountedPlayField(
        'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
      );
      expect(episodes, hasLength(1));
      expect(episodes.single.isMagnet, isTrue);
    });
  });

  group('失效判定（纯函数）', () {
    test('标题：空/哈希/乱码/magnet 串算失效、正常标题不算', () {
      expect(mountedTitleLooksBroken(''), isTrue);
      expect(mountedTitleLooksBroken('magnet-1663f760dd9abc'), isTrue);
      expect(
        mountedTitleLooksBroken('1663f760dd9abc1234def567890abcdef12'),
        isTrue,
      );
      expect(mountedTitleLooksBroken('标题�乱码'), isTrue);
      expect(mountedTitleLooksBroken('magnet:?xt=urn:btih:aa'), isTrue);
      expect(mountedTitleLooksBroken('正常的作品标题'), isFalse);
      expect(mountedTitleLooksBroken('ABC-123 作品'), isFalse);
    });

    test('封面：空/非 http 算失效', () {
      expect(mountedCoverLooksBroken(''), isTrue);
      expect(mountedCoverLooksBroken('poster.jpg'), isTrue);
      expect(mountedCoverLooksBroken('https://img.example/a.jpg'), isFalse);
      expect(mountedCoverLooksBroken('http://img.example/a.jpg'), isFalse);
    });
  });

  group('登记与覆盖层存储', () {
    late Directory temp;

    setUp(() {
      temp = Directory.systemTemp.createTempSync();
      addTearDown(() => temp.deleteSync(recursive: true));
    });

    test('挂载/取消挂载只登记、落盘可重读、不删文件', () async {
      final dbFile = File(path.join(temp.path, '别人的库.db'))
        ..writeAsStringSync('db-bytes');
      final store = MountedLibraryStore(
        directoryResolver: () async => temp,
      );
      await store.mount(dbFile.path);
      expect(await store.isMounted(dbFile.path), isTrue);
      expect(dbFile.existsSync(), isTrue);

      final reread = MountedLibraryStore(
        directoryResolver: () async => temp,
      );
      final entries = await reread.load();
      expect(entries, hasLength(1));
      expect(entries.single.name, '别人的库.db');

      await reread.unmount(dbFile.path);
      expect(await reread.isMounted(dbFile.path), isFalse);
      expect(dbFile.existsSync(), isTrue);
    });

    test('覆盖层写后读回、按挂载库分拣', () async {
      final store = MountedOverlayStore(
        directoryResolver: () async => temp,
      );
      await store.write(
        '/mnt/a.db',
        'id:1',
        const MountedRowOverlay(title: '站点标题', code: 'ABC-123'),
      );
      await store.write(
        '/mnt/b.db',
        'id:9',
        const MountedRowOverlay(title: '另一库的'),
      );
      final reread = MountedOverlayStore(
        directoryResolver: () async => temp,
      );
      final forA = await reread.forMount('/mnt/a.db');
      expect(forA.keys, ['id:1']);
      expect(forA['id:1']!.title, '站点标题');
      expect(forA['id:1']!.code, 'ABC-123');
      final one = await reread.read('/mnt/b.db', 'id:9');
      expect(one!.title, '另一库的');
    });
  });

  group('目录扫描（scanMountedDbCandidates）', () {
    test('只要 .db、跳过空文件/残留/排除名单', () {
      final temp = Directory.systemTemp.createTempSync();
      addTearDown(() => temp.deleteSync(recursive: true));
      File(path.join(temp.path, 'a.db')).writeAsStringSync('x' * 16);
      File(path.join(temp.path, 'b.db')).writeAsStringSync('');
      File(path.join(temp.path, 'c.txt')).writeAsStringSync('x' * 16);
      File(path.join(temp.path, 'd.db.bak')).writeAsStringSync('x' * 16);
      File(path.join(temp.path, 'e.db')).writeAsStringSync('x' * 16);
      final candidates = scanMountedDbCandidates(
        temp,
        excludePaths: {path.join(temp.path, 'e.db')},
      );
      expect([for (final c in candidates) c.name], ['a.db']);
    });
  });

  group('容错读取器', () {
    test('MacCMS 形：四样取对、打包拆集、多余列不读', () async {
      _installBackend(
        _MountedFakeBackend(
          schema: {
            'vod': [
              (name: 'vod_id', pk: 1),
              (name: 'vod_name', pk: 0),
              (name: 'vod_pic', pk: 0),
              (name: 'type_name', pk: 0),
              (name: 'vod_play_url', pk: 0),
              (name: 'vod_remarks', pk: 0),
            ],
          },
          rowsByTable: {
            'vod': [
              {
                '__mk': 1,
                '__title': '作品甲',
                '__cover': 'https://img.example/a.jpg',
                '__cat': '有码',
                '__code': 1,
                '__play':
                    '第1集\$https://cdn.example/a1.m3u8#第2集\$https://cdn.example/a2.m3u8',
              },
              {
                '__mk': 2,
                '__title': '作品乙',
                '__cover': 'https://img.example/b.jpg',
                '__cat': '无码',
                '__code': 2,
                '__play': 'https://cdn.example/b.m3u8',
              },
              {
                '__mk': 3,
                '__title': '作品丙',
                '__cover': '',
                '__cat': '有码',
                '__code': 3,
                '__play':
                    'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
              },
            ],
          },
          categoriesByTable: {
            'vod': [(name: '有码', count: 2), (name: '无码', count: 1)],
          },
        ),
      );
      final file = File(
        path.join(Directory.systemTemp.path, 'mounted_maccms.db'),
      )..writeAsStringSync('fake');
      addTearDown(() => file.deleteSync());
      final result = await MountedLibraryReader.open(file.path);
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      expect(reader.tableName, 'vod');
      expect(await reader.categories(), [
        (name: '有码', count: 2),
        (name: '无码', count: 1),
      ]);
      expect(await reader.count(), 3);
      expect(await reader.count(category: '有码'), 2);
      final items = await reader.items();
      expect(items, hasLength(3));
      expect(items[0].title, '作品甲');
      expect(items[0].cover, 'https://img.example/a.jpg');
      expect(items[0].category, '有码');
      expect(items[0].episodes, hasLength(2));
      expect(items[0].episodes[1].url, 'https://cdn.example/a2.m3u8');
      expect(items[1].episodes.single.name, '正片');
      expect(items[2].episodes.single.isMagnet, isTrue);
      final filtered = await reader.items(category: '无码');
      expect([for (final item in filtered) item.title], ['作品乙']);
    });

    test('异名形：movie_title/poster_img/category_name/video_url', () async {
      _installBackend(
        _MountedFakeBackend(
          schema: {
            'movies': [
              (name: 'movie_id', pk: 1),
              (name: 'movie_title', pk: 0),
              (name: 'poster_img', pk: 0),
              (name: 'category_name', pk: 0),
              (name: 'video_url', pk: 0),
              (name: 'studio', pk: 0),
            ],
          },
          rowsByTable: {
            'movies': [
              {
                '__mk': 7,
                '__title': '异名作品',
                '__cover': 'https://img.example/x.jpg',
                '__cat': '剧情',
                '__code': 7,
                '__play': '正片\$https://cdn.example/x.mp4',
              },
            ],
          },
          categoriesByTable: {
            'movies': [(name: '剧情', count: 1)],
          },
        ),
      );
      final file = File(
        path.join(Directory.systemTemp.path, 'mounted_alt.db'),
      )..writeAsStringSync('fake');
      addTearDown(() => file.deleteSync());
      final result = await MountedLibraryReader.open(file.path);
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      final items = await reader.items();
      expect(items.single.title, '异名作品');
      expect(items.single.cover, 'https://img.example/x.jpg');
      expect(items.single.category, '剧情');
      expect(items.single.episodes.single.url, 'https://cdn.example/x.mp4');
    });

    test('女优库形：多表里挑 videos、schema_meta 不当作品表', () async {
      _installBackend(
        _MountedFakeBackend(
          schema: {
            'actresses': [(name: 'id', pk: 1), (name: 'name', pk: 0)],
            'schema_meta': [(name: 'key', pk: 0), (name: 'value', pk: 0)],
            'videos': [
              (name: 'id', pk: 1),
              (name: 'title', pk: 0),
              (name: 'pic_url', pk: 0),
              (name: 'type_name', pk: 0),
              (name: 'play_url', pk: 0),
            ],
          },
          rowsByTable: {
            'videos': [
              {
                '__mk': 11,
                '__title': '女优库作品',
                '__cover': 'https://img.example/y.jpg',
                '__cat': '国产',
                '__code': 11,
                '__play': 'https://cdn.example/y.m3u8',
              },
            ],
          },
          categoriesByTable: {
            'videos': [(name: '国产', count: 1)],
          },
        ),
      );
      final file = File(
        path.join(Directory.systemTemp.path, 'mounted_actress.db'),
      )..writeAsStringSync('fake');
      addTearDown(() => file.deleteSync());
      final result = await MountedLibraryReader.open(file.path);
      expect(result.isOk, isTrue, reason: result.error ?? '');
      final reader = result.reader!;
      addTearDown(reader.close);
      expect(reader.tableName, 'videos');
      final items = await reader.items();
      expect(items.single.title, '女优库作品');
      expect(items.single.episodes.single.url, 'https://cdn.example/y.m3u8');
    });

    test('认不出：给中文原因不崩', () async {
      _installBackend(
        _MountedFakeBackend(
          schema: {
            'notes': [
              (name: 'id', pk: 1),
              (name: 'memo', pk: 0),
              (name: 'created_at', pk: 0),
            ],
          },
          rowsByTable: const {},
          categoriesByTable: const {},
        ),
      );
      final file = File(
        path.join(Directory.systemTemp.path, 'mounted_notes.db'),
      )..writeAsStringSync('fake');
      addTearDown(() => file.deleteSync());
      final result = await MountedLibraryReader.open(file.path);
      expect(result.isOk, isFalse);
      expect(result.error, contains('没找到能认的视频列表'));
    });

    test('文件不存在：给中文原因不崩', () async {
      final result = await MountedLibraryReader.open(
        path.join(Directory.systemTemp.path, 'mounted_missing_404.db'),
      );
      expect(result.isOk, isFalse);
      expect(result.error, contains('找不到了'));
    });
  });

  group('浏览页', () {
    testWidgets('分类条＋卡网格出数、点卡进详情', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      _installBackend(
        _MountedFakeBackend(
          schema: {
            'vod': [
              (name: 'vod_id', pk: 1),
              (name: 'vod_name', pk: 0),
              (name: 'vod_pic', pk: 0),
              (name: 'type_name', pk: 0),
              (name: 'vod_play_url', pk: 0),
            ],
          },
          rowsByTable: {
            'vod': [
              {
                '__mk': 1,
                '__title': '浏览作品甲',
                '__cover': 'https://img.example/a.jpg',
                '__cat': '有码',
                '__code': 1,
                '__play': 'https://cdn.example/a.m3u8',
              },
              {
                '__mk': 2,
                '__title': '浏览作品乙',
                '__cover': 'https://img.example/b.jpg',
                '__cat': '无码',
                '__code': 2,
                '__play': 'https://cdn.example/b.m3u8',
              },
            ],
          },
          categoriesByTable: {
            'vod': [(name: '有码', count: 1), (name: '无码', count: 1)],
          },
        ),
      );
      final file = File(
        path.join(Directory.systemTemp.path, 'mounted_browse.db'),
      )..writeAsStringSync('fake');
      addTearDown(() => file.deleteSync());
      SharedPreferences.setMockInitialValues({});
      final store = LocalStore();
      addTearDown(store.dispose);
      final temp = Directory.systemTemp.createTempSync();
      addTearDown(() => temp.deleteSync(recursive: true));
      await tester.pumpWidget(
        MaterialApp(
          home: MountedLibraryPage(
            entry: MountedLibraryEntry(
              path: file.path,
              name: '浏览测试.db',
              sizeBytes: 4,
              mountedAtMs: 0,
            ),
            repository: FixtureRepository(),
            store: store,
            overlayStore: MountedOverlayStore(
              directoryResolver: () async => temp,
            ),
          ),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.text('浏览作品甲'), findsOneWidget);
      expect(find.text('浏览作品乙'), findsOneWidget);
      expect(find.text('有码 1'), findsOneWidget);
      await tester.tap(find.text('无码 1'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pump();
      expect(find.text('浏览作品甲'), findsNothing);
      expect(find.text('浏览作品乙'), findsOneWidget);
      await tester.tap(find.text('浏览作品乙'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      // 进了详情页（两页顶栏同名，转场中会同屏，用类型断言）。
      expect(find.byType(MountedLibraryDetailPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
