// 数据库市场一键下载导入测试（2026-12-03 批）：
// 索引类目/白名单/组包解析、市场任务 runner（假下载流＋假
// 分发：抽载荷逐字节对、哈希不过不调分发、取消清半截）、
// 进度窗最小化↔小条还原的面级行为。真 slim3 全链在
// actress_db_market_realfile_test.dart（真文件不在时跳过）。
import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_market.dart';
import 'package:fqapp/actress/actress_db_package.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/widgets/db_market_import_face.dart';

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
    onProgress(
      const ImportJobProgress(
        kind: 'actress',
        phaseLabel: '正在导入数据库',
        statements: 42,
        fraction: 1,
      ),
    );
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
    tempDir = Directory.systemTemp.createTempSync('db_market_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  ImportJobService makeJobService() => ImportJobService(
    supportDirectoryProvider: () async => tempDir,
    foreground: NoopImportForegroundBridge(),
  );

  group('索引与白名单', () {
    test('索引解析带类目，数据库条目在可见列表里', () {
      final index = parseApkRepoIndex(
        '''
{"name":"凡人站点插件仓库","plugins":[
 {"pluginId":"com.fanren.plugin.data.actress_db","name":"🔞女优库数据库",
  "version":"20261129slim3","url":"packages/actress_db.exe","format":"fxp1",
  "sha256":"abc","size":79475412,"stations":0,"updatedAt":"2026-12-03",
  "category":"数据库"}
]}''',
        indexUrl: apkPluginRepoIndexUrl,
      );
      expect(index.entries, hasLength(1));
      final entry = index.entries.single;
      expect(entry.category, '数据库');
      expect(
        entry.url.toString(),
        'https://raw.githubusercontent.com/hoyittvggfh45/'
        'fanren-apk-plugins/main/packages/actress_db.exe',
      );
      final visible = visibleApkRepoEntries(
        index.entries,
        uninstalledVersions: const {},
      );
      expect(visible, hasLength(1));
    });

    test('数据库包 id 在数据包白名单内，组包能被装载器解析', () {
      expect(
        kKnownDataPackageIds.contains(ActressDbPackage.packageId),
        isTrue,
      );
      final bytes = _dbPackageBytes(payload: [1, 2, 3, 4]);
      final parsed = parseFxpPackage(bytes);
      expect(parsed.manifest.pluginId, ActressDbPackage.packageId);
      expect(
        parsed.manifest.dataFiles.map((f) => f.file),
        contains(ActressDbPackage.payloadFileName),
      );
    });
  });

  group('市场任务 runner', () {
    test('全链成功：抽出的载荷逐字节对、进度单调、临时件清净', () async {
      final payload = List<int>.generate(5000, (i) => i % 251);
      final packageBytes = _dbPackageBytes(payload: payload);
      final entry = _entryFor(packageBytes);
      final dispatch = _RecordingDispatch();
      final service = makeJobService();
      final progresses = <ImportJobProgress>[];
      service.state.addListener(() {
        final p = service.state.value.progress;
        if (p != null) progresses.add(p);
      });
      final started = await ActressDbMarketImport.start(
        entry: entry,
        jobService: service,
        dispatch: dispatch,
        chunkFetcher: (uri) => _chunked(packageBytes),
        workDirectoryProvider: () async => tempDir,
      );
      expect(started, isTrue);
      expect(service.state.value.phase, ImportJobPhase.succeeded);
      expect(dispatch.calls, hasLength(1));
      expect(dispatch.calls.single.bytes, payload);
      expect(dispatch.calls.single.sourceName, entry.name);
      // 进度：下载段在前、分数单调不减、终点到 1。
      expect(progresses.first.kind, 'download');
      for (var i = 1; i < progresses.length; i++) {
        expect(
          progresses[i].fraction,
          greaterThanOrEqualTo(progresses[i - 1].fraction),
        );
      }
      expect(progresses.last.fraction, 1);
      // 临时件清净：工作目录里不许剩包/载荷/半截文件。
      final workDir = Directory(
        '${tempDir.path}/${ActressDbMarketImport.workDirName}',
      );
      expect(await workDir.exists(), isTrue);
      expect(await workDir.list().toList(), isEmpty);
    });

    test('整包哈希对不上：失败、不调分发、报中文原因', () async {
      final packageBytes = _dbPackageBytes(payload: [9, 9, 9]);
      final entry = _entryFor(packageBytes, shaOverride: '0' * 64);
      final dispatch = _RecordingDispatch();
      final service = makeJobService();
      await ActressDbMarketImport.start(
        entry: entry,
        jobService: service,
        dispatch: dispatch,
        chunkFetcher: (uri) => _chunked(packageBytes),
        workDirectoryProvider: () async => tempDir,
      );
      expect(service.state.value.phase, ImportJobPhase.failed);
      expect(service.state.value.error, contains('校验没通过'));
      expect(service.state.value.error, contains('现有数据库没变'));
      expect(dispatch.calls, isEmpty);
    });

    test('载荷哈希对不上（包头登记错）：失败、不调分发', () async {
      // 手工组一个包头里载荷 sha256 写错的包：整包哈希按实
      // 际字节算对，只有载荷登记错——抽载荷段必须拦下。
      final payload = [5, 6, 7, 8];
      final good = _dbPackageBytes(payload: payload);
      // 改包头 JSON 里的 sha256：把载荷登记哈希替换成全 0。
      final payloadSha = sha256.convert(payload).toString();
      final text = String.fromCharCodes(good);
      expect(text.contains(payloadSha), isTrue);
      final bad = text.replaceFirst(payloadSha, '0' * 64).codeUnits;
      final entry = _entryFor(bad);
      final dispatch = _RecordingDispatch();
      final service = makeJobService();
      await ActressDbMarketImport.start(
        entry: entry,
        jobService: service,
        dispatch: dispatch,
        chunkFetcher: (uri) => _chunked(bad),
        workDirectoryProvider: () async => tempDir,
      );
      expect(service.state.value.phase, ImportJobPhase.failed);
      expect(service.state.value.error, contains('校验没通过'));
      expect(dispatch.calls, isEmpty);
    });

    test('下载中途取消：真停、清半截、不调分发', () async {
      final packageBytes = _dbPackageBytes(
        payload: List<int>.generate(100000, (i) => i % 253),
      );
      final entry = _entryFor(packageBytes);
      final dispatch = _RecordingDispatch();
      final service = makeJobService();
      final gate = Completer<void>();
      Stream<List<int>> gated(Uri uri) async* {
        yield packageBytes.sublist(0, 100);
        await gate.future;
        yield packageBytes.sublist(100);
      }

      final started = ActressDbMarketImport.start(
        entry: entry,
        jobService: service,
        dispatch: dispatch,
        chunkFetcher: gated,
        workDirectoryProvider: () async => tempDir,
      );
      // 等第一块落盘后取消，再放行流。
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(service.isRunning, isTrue);
      service.cancel();
      gate.complete();
      expect(await started, isTrue);
      expect(service.state.value.phase, ImportJobPhase.failed);
      expect(service.state.value.error, contains('已取消'));
      expect(dispatch.calls, isEmpty);
      final workDir = Directory(
        '${tempDir.path}/${ActressDbMarketImport.workDirName}',
      );
      expect(await workDir.list().toList(), isEmpty);
    });
  });

  group('进度窗与小条（面级）', () {
    // 面级测试只验面：任务状态由服务持有、面是订阅者，这里
    // 直接推进单例的状态机（服务与 runner 的真集成在
    // import_job_service_test 与本文件 runner 组里验）。
    tearDown(() {
      ImportJobService.instance.dismissResult();
      DbMarketImportFace.minimized.value = false;
    });

    testWidgets('最小化后任务续跑到完成，小条点开还原见结果', (tester) async {
      final service = ImportJobService.instance;
      service.state.value = const ImportJobState(
        phase: ImportJobPhase.running,
        sourceName: '🔞女优库数据库',
        progress: ImportJobProgress(
          kind: 'download',
          phaseLabel: '正在下载数据库',
          statements: 1048576,
          fraction: 0.4,
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Builder(
                  builder: (context) => Center(
                    child: ElevatedButton(
                      onPressed: () => showDbMarketImportWindow(context),
                      child: const Text('打开'),
                    ),
                  ),
                ),
                const Positioned(
                  left: 16,
                  right: 16,
                  bottom: 100,
                  child: DbMarketImportStrip(),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      // 进度条是不确定型动画，pumpAndSettle 永远等不到静止，
      // 用定时 pump 推帧（应用行为本身没问题）。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('db-market-import-dialog')),
        findsOneWidget,
      );
      expect(find.textContaining('正在下载数据库'), findsWidgets);
      // 最小化：窗关、小条出、任务状态还是进行中。
      await tester.tap(
        find.byKey(const ValueKey('db-market-import-minimize')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('db-market-import-dialog')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey('db-market-import-strip')),
        findsOneWidget,
      );
      expect(find.textContaining('正在下载数据库 40%'), findsOneWidget);
      expect(service.isRunning, isTrue);
      // 任务在后台跑完（服务侧状态推进）：小条变完成态。
      service.state.value = const ImportJobState(
        phase: ImportJobPhase.succeeded,
        sourceName: '🔞女优库数据库',
        message: '女优库数据库：导入成功',
      );
      await tester.pump();
      expect(find.text('数据库已导入'), findsOneWidget);
      // 点小条还原：窗里见成功结果。
      await tester.tap(
        find.byKey(const ValueKey('db-market-import-strip')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('女优库数据库：导入成功'), findsOneWidget);
      await tester.tap(
        find.byKey(const ValueKey('db-market-import-close')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.byKey(const ValueKey('db-market-import-strip')),
        findsNothing,
      );
    });
  });
}
