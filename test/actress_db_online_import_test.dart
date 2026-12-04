// 在线数据库导入＋市场联动测试（2026-12-04 批）：
// 四路必测——①在线下载验包失败（哈希不过不调分发、旧库
// 不动）；②导入后回读计数不对平回滚旧库（文件＋激活记录
// 同回导入前）；③并发互斥（任务在跑时第二次发起被拒）；
// ④市场改道（数据库条目点装走后台导入引擎、不落通用安
// 装路）。另加管理页在线入口的面级行为（版本/大小显示、
// 在线/本地两钮并排、互斥中文提示）。
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_manage_page.dart';
import 'package:fqapp/actress/actress_db_market.dart';
import 'package:fqapp/actress/actress_db_package.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/services/plugin_market_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 记录调用的假分发：只记 path/字节，不真导入。
class _RecordingDispatch extends UnifiedImportDispatch {
  _RecordingDispatch()
    : super(
        source: ActressDbSource(
          externalPath: () async => '',
          importedPath: () async => '',
        ),
        importService: ActressDbImportService(
          source: ActressDbSource(
            externalPath: () async => '',
            importedPath: () async => '',
          ),
        ),
      );

  final calls = <({String path, List<int> bytes, String sourceName})>[];

  @override
  Future<ImportJobOutcome> run({
    required String path,
    required String sourceName,
    required bool deleteAfter,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final bytes = await File(path).readAsBytes();
    calls.add((path: path, bytes: bytes, sourceName: sourceName));
    return const ImportJobOutcome(ok: true, message: '女优库数据库：导入成功');
  }
}

List<int> _dbPackageBytes({required List<int> payload}) {
  return buildFxpPackageBytes(
    pluginId: ActressDbPackage.packageId,
    name: '🔞女优库数据库',
    version: ActressDbPackage.libraryVersion,
    payloads: [
      (
        type: 'data',
        name: ActressDbPackage.payloadFileName,
        bytes: payload,
      ),
    ],
  );
}

ApkRepoEntry _entryFor(List<int> packageBytes, {String? shaOverride}) {
  return ApkRepoEntry(
    pluginId: ActressDbPackage.packageId,
    name: '🔞女优库数据库',
    version: ActressDbPackage.libraryVersion,
    url: Uri.parse('https://example.test/packages/actress_db.exe'),
    sha256: shaOverride ?? sha256.convert(packageBytes).toString(),
    size: packageBytes.length,
    category: '数据库',
  );
}

Stream<List<int>> _chunked(List<int> bytes, {int chunkSize = 7}) async* {
  for (var i = 0; i < bytes.length; i += chunkSize) {
    final end = i + chunkSize > bytes.length ? bytes.length : i + chunkSize;
    yield bytes.sublist(i, end);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    tempDir = Directory.systemTemp.createTempSync('db_online_import_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ImportJobService makeJobService() => ImportJobService(
    supportDirectoryProvider: () async => tempDir,
    foreground: NoopImportForegroundBridge(),
  );

  group('① 在线下载：验包失败不落库、验包通过才调分发', () {
    test('整包 sha256 对不上：任务失败、中文原因、分发零调用', () async {
      final payload = List<int>.generate(64, (i) => i);
      final packageBytes = _dbPackageBytes(payload: payload);
      final entry = _entryFor(packageBytes, shaOverride: '0' * 64);
      final jobService = makeJobService();
      final dispatch = _RecordingDispatch();

      final accepted = await ActressDbMarketImport.start(
        entry: entry,
        jobService: jobService,
        dispatch: dispatch,
        chunkFetcher: (_) => _chunked(packageBytes),
        workDirectoryProvider: () async => tempDir,
      );

      expect(accepted, isTrue);
      expect(jobService.state.value.phase, ImportJobPhase.failed);
      expect(jobService.state.value.error, contains('校验'));
      expect(jobService.state.value.error, contains('现有数据库没变'));
      expect(dispatch.calls, isEmpty);
    });

    test('大小对不上（没下完整）：任务失败、分发零调用', () async {
      final payload = List<int>.generate(64, (i) => i);
      final packageBytes = _dbPackageBytes(payload: payload);
      final entry = _entryFor(packageBytes);
      final jobService = makeJobService();
      final dispatch = _RecordingDispatch();

      await ActressDbMarketImport.start(
        entry: entry,
        jobService: jobService,
        dispatch: dispatch,
        // 只喂一半字节：大小与登记对不上。
        chunkFetcher: (_) =>
            _chunked(packageBytes.sublist(0, packageBytes.length ~/ 2)),
        workDirectoryProvider: () async => tempDir,
      );

      expect(jobService.state.value.phase, ImportJobPhase.failed);
      expect(jobService.state.value.error, contains('没下完整'));
      expect(dispatch.calls, isEmpty);
    });

    test('验包通过：抽出的载荷逐字节对、分发恰调一次', () async {
      final payload = List<int>.generate(128, (i) => 255 - i);
      final packageBytes = _dbPackageBytes(payload: payload);
      final entry = _entryFor(packageBytes);
      final jobService = makeJobService();
      final dispatch = _RecordingDispatch();

      await ActressDbMarketImport.start(
        entry: entry,
        jobService: jobService,
        dispatch: dispatch,
        chunkFetcher: (_) => _chunked(packageBytes),
        workDirectoryProvider: () async => tempDir,
      );

      expect(jobService.state.value.phase, ImportJobPhase.succeeded);
      expect(dispatch.calls, hasLength(1));
      expect(dispatch.calls.single.bytes, payload);
    });
  });

  group('② 回读验收：计数对平才算成功、不对平回滚旧库', () {
    late String importedPath;
    late String pickedPath;
    late ActressDbSource source;

    const newInfo = ActressLibraryVersionInfo(
      format: 'actress_library',
      formatVersion: '1',
      coreVersion: '2099.01.01',
      libraryVersion: 'new-ver',
    );

    setUp(() {
      importedPath = '${tempDir.path}/actress/imported.db';
      Directory('${tempDir.path}/actress').createSync(recursive: true);
      pickedPath = '${tempDir.path}/picked.db';
      source = ActressDbSource(
        externalPath: () async => '',
        importedPath: () async => importedPath,
        worksCounter: (_) async => 3,
        preferences: SharedPreferences.getInstance,
        isIOS: () => false,
      );
    });

    ActressDbImportService makeService(ActressDbTableCounts liveCounts) {
      return ActressDbImportService(
        source: source,
        dbValidator: (_) async =>
            const ActressDbValidation(ok: true, works: 3),
        dbVersionChecker: (_) async => (info: newInfo, error: null),
        // 源文件与落槽回读分开给数，模拟「包内实数 vs 回读」。
        tableCounter: (path) async => path == pickedPath
            ? const ActressDbTableCounts(videos: 3, playUrls: 5, actresses: 2)
            : liveCounts,
        magnetDbOpener: (path) async =>
            throw StateError('测试不登记磁力'),
      );
    }

    test('回读作品数对不上：回滚——旧库文件顶回、激活记录恢复、中文报错', () async {
      await File(importedPath).writeAsString('OLD-DB');
      await File(pickedPath).writeAsString('NEW-DB');
      await source.markActivated(origin: 'import', libraryVersion: 'old-ver');

      final outcome = await makeService(
        const ActressDbTableCounts(videos: 2, playUrls: 5, actresses: 2),
      ).importLocalFile(localPath: pickedPath, closeDatabase: () async {});

      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('回读对不上'));
      expect(outcome.error, contains('作品数期望 3、回读 2'));
      expect(outcome.error, contains('已恢复原来的数据库'));
      expect(outcome.needsReload, isTrue);
      // 文件回滚：live 是旧库，.bak 已被顶回消费掉。
      expect(await File(importedPath).readAsString(), 'OLD-DB');
      expect(File('$importedPath.bak').existsSync(), isFalse);
      // 激活记录回滚：还是导入前那条。
      final activation = await source.loadActivation();
      expect(activation?.libraryVersion, 'old-ver');
    });

    test('回读全对得上：成功、结果计数取回读数、新库就位、激活记录是新版', () async {
      await File(importedPath).writeAsString('OLD-DB');
      await File(pickedPath).writeAsString('NEW-DB');
      await source.markActivated(origin: 'import', libraryVersion: 'old-ver');

      final outcome = await makeService(
        const ActressDbTableCounts(videos: 3, playUrls: 5, actresses: 2),
      ).importLocalFile(localPath: pickedPath, closeDatabase: () async {});

      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 3);
      expect(outcome.playUrls, 5);
      expect(outcome.actresses, 2);
      expect(await File(importedPath).readAsString(), 'NEW-DB');
      expect(await File('$importedPath.bak').readAsString(), 'OLD-DB');
      final activation = await source.loadActivation();
      expect(activation?.libraryVersion, 'new-ver');
    });

    test('首次导入回读对不上：新库删除、回到未导入态（无激活记录）', () async {
      await File(pickedPath).writeAsString('NEW-DB');

      final outcome = await makeService(
        const ActressDbTableCounts(videos: 9, playUrls: 5, actresses: 2),
      ).importLocalFile(localPath: pickedPath, closeDatabase: () async {});

      expect(outcome.ok, isFalse);
      expect(outcome.error, contains('回读对不上'));
      expect(File(importedPath).existsSync(), isFalse);
      expect(await source.loadActivation(), isNull);
    });

    test('计数通道不可用（基线数不出来）：跳过验收、照常成功不误杀', () async {
      await File(importedPath).writeAsString('OLD-DB');
      await File(pickedPath).writeAsString('NEW-DB');
      final service = ActressDbImportService(
        source: source,
        dbValidator: (_) async =>
            const ActressDbValidation(ok: true, works: 3),
        dbVersionChecker: (_) async => (info: newInfo, error: null),
        tableCounter: (_) async => null,
        magnetDbOpener: (path) async =>
            throw StateError('测试不登记磁力'),
      );

      final outcome = await service.importLocalFile(
        localPath: pickedPath,
        closeDatabase: () async {},
      );

      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 3);
      expect(await File(importedPath).readAsString(), 'NEW-DB');
    });
  });

  group('③ 并发互斥：任务在跑时第二次发起被拒', () {
    test('ImportJobService 忙时 start 回 false；市场路同口径被拒', () async {
      final jobService = makeJobService();
      final gate = Completer<void>();
      final first = jobService.start(
        sourceName: '第一份',
        runner: (onProgress, isCancelled) async {
          await gate.future;
          return const ImportJobOutcome(ok: true);
        },
      );
      // 互斥判定是同步前缀：发起后状态立即是 running。
      expect(jobService.isRunning, isTrue);

      final second = await jobService.start(
        sourceName: '第二份',
        runner: (onProgress, isCancelled) async =>
            const ImportJobOutcome(ok: true),
      );
      expect(second, isFalse);

      // 市场在线路同一个任务机：忙时 start 直接回 false。
      final payload = List<int>.generate(16, (i) => i);
      final packageBytes = _dbPackageBytes(payload: payload);
      final marketAccepted = await ActressDbMarketImport.start(
        entry: _entryFor(packageBytes),
        jobService: jobService,
        dispatch: _RecordingDispatch(),
        chunkFetcher: (_) => _chunked(packageBytes),
        workDirectoryProvider: () async => tempDir,
      );
      expect(marketAccepted, isFalse);

      gate.complete();
      expect(await first, isTrue);
      expect(jobService.state.value.phase, ImportJobPhase.succeeded);
    });
  });

  group('④ 市场改道：数据库条目走后台导入引擎、不落通用安装路', () {
    test('store.install(dbPackage) 调 dbStarter、回 routedToDbJob 与已转后台导入文案', () async {
      final payload = List<int>.generate(16, (i) => i);
      final entry = _entryFor(_dbPackageBytes(payload: payload));
      final started = <ApkRepoEntry>[];
      final store = PluginMarketStore(
        dbStarter: (e) async {
          started.add(e);
          return true;
        },
      );
      final marketEntry = MarketEntry(
        key: 'pkg:${entry.pluginId}',
        name: entry.name,
        version: entry.version,
        categoryLabel: '数据库',
        route: MarketEntryRoute.dbPackage,
        usable: true,
        size: entry.size,
        repoEntry: entry,
      );

      final outcome = await store.install(marketEntry);

      expect(outcome.ok, isTrue);
      expect(outcome.routedToDbJob, isTrue);
      expect(outcome.message, contains('已转后台导入'));
      expect(started, [entry]);
    });
  });

  group('管理页在线入口', () {
    late ActressDbSource source;
    late String importedPath;

    setUp(() {
      importedPath = '${tempDir.path}/actress/imported.db';
      Directory('${tempDir.path}/actress').createSync(recursive: true);
      source = ActressDbSource(
        externalPath: () async => '',
        importedPath: () async => importedPath,
        worksCounter: (_) async => 42,
        preferences: SharedPreferences.getInstance,
        isIOS: () => false,
      );
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      required bool Function(ApkRepoEntry) starter,
      void Function(ApkRepoEntry)? onStarted,
    }) async {
      final entry = _entryFor(_dbPackageBytes(payload: const [1, 2, 3]));
      await tester.pumpWidget(
        MaterialApp(
          home: ActressDbManagePage(
            source: source,
            importService: ActressDbImportService(
              source: source,
              dbValidator: (_) async =>
                  const ActressDbValidation(ok: true, works: 42),
            ),
            importJobService: ImportJobService(
              supportDirectoryProvider: () async => tempDir,
              foreground: NoopImportForegroundBridge(),
            ),
            magnetLibrariesLoader: () async => [],
            onLibraryChanged: () async {},
            dbOnlineEntryLoader: () async => entry,
            dbOnlineImportStarter: (e) {
              onStarted?.call(e);
              return starter(e);
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    testWidgets('在线条目显示版本与大小，在线/本地两钮并排', (tester) async {
      await pumpPage(tester, starter: (_) => true);
      expect(
        find.byKey(const ValueKey('db-online-entry-info')),
        findsOneWidget,
      );
      expect(find.textContaining('20261129slim3'), findsOneWidget);
      expect(find.textContaining('大小 '), findsOneWidget);
      expect(
        find.byKey(const ValueKey('db-online-import-button')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('dual-import-button')), findsOneWidget);
      expect(find.text('在线导入'), findsOneWidget);
      expect(find.text('本地导入'), findsOneWidget);
    });

    testWidgets('点在线导入：发起拿到条目（同一台引擎入口）', (tester) async {
      ApkRepoEntry? seen;
      await pumpPage(
        tester,
        starter: (_) => true,
        onStarted: (e) => seen = e,
      );
      final button = find.byKey(const ValueKey('db-online-import-button'));
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();
      expect(seen, isNotNull);
      expect(seen!.pluginId, ActressDbPackage.packageId);
    });

    testWidgets('任务机忙（发起被拒）：出中文互斥提示', (tester) async {
      await pumpPage(tester, starter: (_) => false);
      final button = find.byKey(const ValueKey('db-online-import-button'));
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
      await tester.pump();
      expect(find.textContaining('已经有导入在进行了'), findsOneWidget);
    });

    testWidgets('条目装载失败：在线路给中文原因、本地导入照常在', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: ActressDbManagePage(
            source: source,
            importService: ActressDbImportService(
              source: source,
              dbValidator: (_) async =>
                  const ActressDbValidation(ok: true, works: 42),
            ),
            importJobService: ImportJobService(
              supportDirectoryProvider: () async => tempDir,
              foreground: NoopImportForegroundBridge(),
            ),
            magnetLibrariesLoader: () async => [],
            onLibraryChanged: () async {},
            dbOnlineEntryLoader: () async =>
                throw StateError('仓库连不上'),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.textContaining('在线导入不可用'), findsOneWidget);
      expect(find.byKey(const ValueKey('db-online-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('dual-import-button')), findsOneWidget);
    });
  });
}
