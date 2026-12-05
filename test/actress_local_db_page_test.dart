// 本地数据库页验收（2026-12-03 定版：无标题菜单式）。
//
// 2026-12-05 按现行页面重写：旧版断言对着已退役的设计
// （主库卡、挂载列表、逐库「取消挂载」键 local-db-unmount-*、
// 「还没激活女优库」文案），那些键与文案在本页早已不存在，
// 旧文件即便不超时也过不了——这就是它一直没判定的根子。
// 现行口径四例（原四例意图保留）：
// 1. 空态：没挂载库时出 local-db-empty 引导（文案＋两颗去处钮）。
// 2. 主库信息：只在 ⋮ 菜单「数据库管理」项的副行里（文件名＋大小）。
// 3. 挂载库：多库时切换条列全部库名；菜单「取消挂载当前库」
//    真的从登记里去掉。
// 4. 添加挂载库：选 .db 就登记，选别的格式不登记＋中文提示。
//
// 等待一律走 _until（runAsync 放行真实文件 IO），不用
// pumpAndSettle——本页刷新走真实文件读写，假时钟下等不到
// 落定（旧文件另一处死因）。
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_local_db_page.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';
// ignore: implementation_imports
import 'package:sqflite_common/src/mixin/factory.dart'
    show buildDatabaseFactory;

import 'actress_fixtures.dart';

/// 假 sqflite 后端（与 mounted_library_fix_test 同路）：页面
/// 里内嵌的挂载库浏览器真开库时靠它应答，不走真 sqlite。
class _FakeBackend {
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
      return [
        {'name': '有码', 'c': 1},
      ];
    }
    if (upper.contains('__TITLE')) {
      final limit = args.length >= 2
          ? (args[args.length - 2] as num).toInt()
          : _rows.length;
      final offset = args.isNotEmpty ? (args.last as num).toInt() : 0;
      return _rows.skip(offset).take(limit).toList();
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

/// 按大步推进假时钟等（SnackBar 串行排队＋每条停留 4 秒，
/// _until 每轮只推进 50ms，等不到下一条提示冒头）。
Future<void> _untilFake(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 24,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  }
}

/// 开 ⋮ 菜单并点中某一项：菜单项冒头时入场动画还没走完，
/// 立刻点会落空（hit test 只打到菜单遮罩层）——等动画走
/// 完（约 300ms）再点。
Future<void> _tapMenuItem(WidgetTester tester, String label) async {
  await tester.tap(find.byKey(const ValueKey('local-db-menu')));
  await _until(tester, () => find.text(label).evaluate().isNotEmpty);
  await tester.pump(const Duration(milliseconds: 500));
  await tester.tap(find.text(label));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;
  late LocalStore localStore;

  setUp(() {
    localStore = LocalStore();
    databaseFactory = buildDatabaseFactory(
      invokeMethod: _FakeBackend().invoke,
    );
  });

  tearDown(() async {
    databaseFactory = null;
    localStore.dispose();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  /// 真实文件 IO（建目录/写库文件/登记挂载）走 runAsync，
  /// 不在假时钟区里直接 await。
  Future<MountedLibraryStore> prepareStore(
    WidgetTester tester, {
    List<String> mountNames = const [],
  }) async {
    late final MountedLibraryStore store;
    await tester.runAsync(() async {
      tmp = await Directory.systemTemp.createTemp('local_db_page_test');
      store = MountedLibraryStore(
        directoryResolver: () async => Directory(path.join(tmp.path, 'reg')),
      );
      for (final name in mountNames) {
        final file = File(path.join(tmp.path, name));
        await file.writeAsBytes(List<int>.filled(1024 * 1024, 7));
        await store.mount(file.path);
      }
    });
    return store;
  }

  /// 在 prepareStore 已建好的 tmp 里再写一个文件（主库文件用）。
  Future<File> writeFileInTmp(WidgetTester tester, String name) async {
    final file = File(path.join(tmp.path, name));
    await tester.runAsync(
      () => file.writeAsBytes(List<int>.filled(4 * 1024 * 1024, 7)),
    );
    return file;
  }

  Widget page({
    required MountedLibraryStore mountStore,
    required Future<String> Function() effectivePath,
    Future<int?> Function(String path)? mainLibrarySize,
    Future<String?> Function()? mountFilePicker,
  }) {
    return MaterialApp(
      home: ActressLocalDbPage(
        repository: FixtureRepository(),
        store: localStore,
        mountStore: mountStore,
        effectivePath: effectivePath,
        mainLibrarySize: mainLibrarySize,
        mountFilePicker: mountFilePicker,
        openManagePage: () => const SizedBox.shrink(),
      ),
    );
  }

  testWidgets('空态：没挂载库时出引导文案与两颗去处钮', (tester) async {
    final store = await prepareStore(tester);
    await tester.pumpWidget(
      page(mountStore: store, effectivePath: () async => ''),
    );
    await _until(
      tester,
      () => find.byKey(const ValueKey('local-db-empty')).evaluate().isNotEmpty,
    );

    expect(find.byKey(const ValueKey('local-db-empty')), findsOneWidget);
    expect(find.text('还没有挂载库'), findsOneWidget);
    expect(find.byKey(const ValueKey('local-db-mount-add')), findsOneWidget);
    expect(find.byKey(const ValueKey('local-db-manage')), findsOneWidget);
    // 定版口径：本页不显示「本地数据库」标题。
    expect(find.text('本地数据库'), findsNothing);
  });

  testWidgets('主库信息在菜单副行：文件名与大小', (tester) async {
    final store = await prepareStore(tester);
    final main = await writeFileInTmp(tester, '女优库.db');
    await tester.pumpWidget(
      page(
        mountStore: store,
        effectivePath: () async => main.path,
        mainLibrarySize: (p) async => 4 * 1024 * 1024,
      ),
    );
    await _until(
      tester,
      () => find.byKey(const ValueKey('local-db-empty')).evaluate().isNotEmpty,
    );

    // 主库信息不在页面正文，只在 ⋮ 菜单「数据库管理」项副行。
    await tester.tap(find.byKey(const ValueKey('local-db-menu')));
    await _until(
      tester,
      () => find.textContaining('女优主库：').evaluate().isNotEmpty,
    );
    expect(
      find.textContaining('女优主库：女优库.db（4.0 MB）'),
      findsOneWidget,
    );
  });

  testWidgets('挂载库切换条列全部库名，菜单能取消挂载当前库', (tester) async {
    final store = await prepareStore(
      tester,
      mountNames: ['一号库.db', '二号库.db'],
    );
    await tester.pumpWidget(
      page(mountStore: store, effectivePath: () async => ''),
    );
    await _until(tester, () => find.text('二号库.db').evaluate().isNotEmpty);

    // 多库切换条：两个库名都在。
    expect(find.text('一号库.db'), findsOneWidget);
    expect(find.text('二号库.db'), findsOneWidget);

    // 菜单取消挂载当前库（一号库）：登记里真的去掉。
    await _tapMenuItem(tester, '取消挂载当前库');
    await _until(tester, () => find.text('一号库.db').evaluate().isEmpty);

    expect(find.text('一号库.db'), findsNothing);
    final left = await tester.runAsync(() => store.load());
    expect(left!.map((e) => e.name), ['二号库.db']);

    // 收尾等二号库浏览器开库链全落定（卡＋计数后补都到），
    // 不然计数后补那条 .timeout 的计时器会挂到测试结束触
    // 发不变量检查。
    await _until(
      tester,
      () => find.text('ABC-001 作品一').evaluate().isNotEmpty,
    );
    expect(find.text('ABC-001 作品一'), findsOneWidget);
    await _until(tester, () => find.text('有码 1').evaluate().isNotEmpty);
    expect(find.text('有码 1'), findsOneWidget);
  });

  testWidgets('添加挂载库：选 .db 就登记，选别的格式不登记', (tester) async {
    final store = await prepareStore(tester);
    final picked = File(path.join(tmp.path, '新挂载.db'));
    await tester.runAsync(() => picked.writeAsBytes([1]));
    var pickCalls = 0;

    await tester.pumpWidget(
      page(
        mountStore: store,
        effectivePath: () async => '',
        mountFilePicker: () async {
          pickCalls++;
          return pickCalls == 1 ? picked.path : '${picked.path}.txt';
        },
      ),
    );
    await _until(
      tester,
      () => find.byKey(const ValueKey('local-db-empty')).evaluate().isNotEmpty,
    );

    // 空态钮添加：选 .db 登记上，页面切成该库的浏览器。
    await tester.tap(find.byKey(const ValueKey('local-db-mount-add')));
    await _until(
      tester,
      () =>
          find
              .byKey(ValueKey('local-db-browser-${picked.path}'))
              .evaluate()
              .isNotEmpty,
    );
    expect(find.byKey(const ValueKey('local-db-empty')), findsNothing);
    final afterAdd = await tester.runAsync(() => store.load());
    expect(afterAdd!.single.path, picked.path);
    // 等浏览器开库链落定（卡＋计数后补都到），同上例的计
    // 时器口径。
    await _until(
      tester,
      () => find.text('ABC-001 作品一').evaluate().isNotEmpty,
    );
    await _until(tester, () => find.text('有码 1').evaluate().isNotEmpty);

    // 先让第一条「已挂载」SnackBar 退场：SnackBar 串行排
    // 队，它不退，第二条提示出不来。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();

    // 菜单里再添加、选到非 .db：不登记、给中文提示。
    await _tapMenuItem(tester, '添加挂载库（选 .db 文件）');
    await _untilFake(
      tester,
      () => find.textContaining('挂载只认 .db').evaluate().isNotEmpty,
    );
    expect(find.textContaining('挂载只认 .db 数据库文件'), findsOneWidget);
    final afterBad = await tester.runAsync(() => store.load());
    expect(afterBad!.length, 1);

    // 收尾把假时钟推进过 SnackBar 的停留时长，免得它的计
    // 时器挂到测试结束。
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
  });
}
