// 数据库市场一键路真文件全链实证（2026-12-03 批）：
// 拿真 slim3 数据包（工地 slim3/actress_db.exe，79MB）经
// ActressDbMarketImport 真任务跑完整链——流式下载（本地
// 文件假流）→ 整包哈希 → 抽载荷 → 统一导入分发 → 女优库
// 导入尾段 → 激活账——再用 App 自己的查询层验名单真出、
// 五项计数与定版逐项同数；另两例：校验失败不伤旧库（先置
// 标记库）、本地挂载库与市场路互不串账（先挂载再市场导
// 入，两边各就其位）。
//
// 真文件不在（ACTRESS_DB_FXPK 环境变量未指、工地默认路径
// 也没有）时整组跳过，不进日常回归。sqflite 在 flutter
// test 里跑不起来：导入服务的校验器/版本回读/磁力开库按
// 代码库既有惯例注入 FFI 真件（actress_slim_library_test
// 同款），校验器走真结构检查（格式标记＋必备表＋作品数），
// 其余环节全是生产代码原样。
import 'dart:io';

import 'package:convert/convert.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_market.dart';
import 'package:fqapp/actress/actress_db_package.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/import_job_service.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

String _fxpkPath() {
  final env = Platform.environment['ACTRESS_DB_FXPK'];
  if (env != null && env.isNotEmpty) return env;
  return '/home/hatch/workspace/xiuxian_db_market_import_20261203/'
      'slim3/actress_db.exe';
}

/// FFI 真结构校验（顶替 sqflite 版 validateActressDbFile 的
/// 测试注入件）：格式标记、必备五表、作品数，查的是真文件。
Future<ActressDbValidation> _ffiValidator(String dbPath) async {
  final db = await FfiDatabase.open(dbPath);
  try {
    final tables = {
      for (final row in await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table'",
      ))
        row['name'].toString(),
    };
    const required = {
      'schema_meta',
      'actresses',
      'videos',
      'video_actress',
      'video_play_urls',
      'tags',
    };
    if (!tables.containsAll(required)) {
      return const ActressDbValidation(ok: false, error: '结构不完整');
    }
    final meta = await readActressLibraryVersion(
      (sql) => db.rawQuery(sql),
    );
    if (meta.format != 'actress_library_slim') {
      return const ActressDbValidation(ok: false, error: '格式不对');
    }
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM videos');
    final works = (rows.first['c'] as num).toInt();
    return ActressDbValidation(ok: true, works: works);
  } finally {
    await db.close();
  }
}

/// FFI 真版本回读（顶替 checkActressDbFileVersion 的注入件）。
Future<({ActressLibraryVersionInfo info, String? error})> _ffiVersionChecker(
  String dbPath,
) async {
  final db = await FfiDatabase.open(dbPath);
  try {
    final info = await readActressLibraryVersion((sql) => db.rawQuery(sql));
    return (info: info, error: null);
  } finally {
    await db.close();
  }
}

Stream<List<int>> _fileChunks(File file) async* {
  await for (final chunk in file.openRead()) {
    yield chunk;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final fxpk = File(_fxpkPath());
  final available = fxpk.existsSync();

  group('真 slim3 数据包全链', () {
    late Directory root;
    late String importedPath;
    late ActressDbSource source;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      // 根目录不能放系统临时盘：/tmp 是 512MB tmpfs，255MB
      // 解压产物会把它撑爆（真机上不存在这个限制，纯测试环
      // 境口径）——落工地 e2e 目录，与代码库真文件 e2e 同款。
      root = await Directory(
        '/home/hatch/workspace/xiuxian_db_market_import_20261203/'
        'work/e2e/run_${DateTime.now().microsecondsSinceEpoch}',
      ).create(recursive: true);
      importedPath = path.join(root.path, 'actress', 'imported.db');
      await Directory(path.dirname(importedPath)).create(recursive: true);
      source = ActressDbSource(
        externalPath: () async => '',
        importedPath: () async => importedPath,
        isIOS: () => false,
      );
    });

    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });

    ActressDbImportService makeImportService() => ActressDbImportService(
      source: source,
      dbValidator: _ffiValidator,
      dbVersionChecker: _ffiVersionChecker,
      magnetDbOpener: (p) => FfiDatabase.open(p),
    );

    Future<ImportJobService> runMarketJob({
      required ApkRepoEntry entry,
      required Stream<List<int>> Function(Uri) fetcher,
    }) async {
      final service = ImportJobService(
        supportDirectoryProvider: () async => root,
        foreground: NoopImportForegroundBridge(),
      );
      final dispatch = UnifiedImportDispatch(
        source: source,
        importService: makeImportService(),
        onLibraryChanged: () async {},
      );
      final ok = await ActressDbMarketImport.start(
        entry: entry,
        jobService: service,
        dispatch: dispatch,
        chunkFetcher: fetcher,
        workDirectoryProvider: () async => root,
      );
      expect(ok, isTrue);
      return service;
    }

    Future<ApkRepoEntry> realEntry() async {
      final bytes = await fxpk.length();
      // 整包哈希用流式算（79MB 不整包进内存）。
      final digest = await _sha256OfFile(fxpk);
      return ApkRepoEntry(
        pluginId: ActressDbPackage.packageId,
        name: '🔞女优库数据库',
        version: ActressDbPackage.libraryVersion,
        url: Uri.parse('https://example.test/packages/actress_db.exe'),
        sha256: digest,
        size: bytes,
        category: '数据库',
      );
    }

    test(
      '下载→校验→抽载荷→导入→计数五项同数→名单真出',
      () async {
        final entry = await realEntry();
        final service = await runMarketJob(
          entry: entry,
          fetcher: (uri) => _fileChunks(fxpk),
        );
        expect(
          service.state.value.phase,
          ImportJobPhase.succeeded,
          reason: service.state.value.error,
        );
        // 激活账：库自报版本 = slim3。
        final activation = await source.loadActivation();
        expect(activation, isNotNull);
        expect(activation!.libraryVersion, '20261129slim3');
        expect(activation.formatVersion, '1');
        // 五项计数（走真库 SQL）：作品/播放地址/关联/女优与
        // 定版逐项同数；磁力作品 94,668（被剔除的 3,115 部
        // 里 31 部带磁力地址，REPORT_SLIM3 删除账实证，见
        // 工地报告口径注）。
        final db = await FfiDatabase.open(importedPath);
        Future<int> scalar(String sql) async {
          final rows = await db.rawQuery(sql);
          return (rows.first['c'] as num).toInt();
        }

        expect(await scalar('SELECT COUNT(*) AS c FROM videos'), 510653);
        expect(
          await scalar('SELECT COUNT(*) AS c FROM video_play_urls'),
          616330,
        );
        expect(
          await scalar('SELECT COUNT(*) AS c FROM video_actress'),
          606408,
        );
        expect(await scalar('SELECT COUNT(*) AS c FROM actresses'), 32276);
        expect(
          await scalar(
            "SELECT COUNT(DISTINCT vod_id) AS c FROM video_play_urls "
            "WHERE play_from='magnet'",
          ),
          94668,
        );
        await db.close();
        // 名单真出：走 App 自己的查询层（桥兜底读库）拉女优
        // 名单与作品列表，都必须非空且带真数据。
        final lib = ActressLibraryDbFallback(
          pathResolver: () async => importedPath,
          opener: (p) async => (await FfiDatabase.open(p)).rawQuery,
        );
        final actresses = await lib.handle({'op': 'actresses', 'limit': 30});
        expect(actresses['ok'], isTrue, reason: '${actresses['error']}');
        final names = (actresses['actresses'] as List)
            .map((row) => (row as Map)['name'].toString())
            .where((name) => name.isNotEmpty)
            .toList();
        expect(names.length, greaterThan(10), reason: '名单应有真人名');
        final works = await lib.handle({'op': 'list', 'limit': 5});
        expect(works['ok'], isTrue, reason: '${works['error']}');
        expect((works['items'] as List), isNotEmpty);
      },
      skip: !available,
      timeout: const Timeout(Duration(minutes: 10)),
    );

    test(
      '校验失败不伤旧库：标记库与激活账原样',
      () async {
        // 先置一个标记库（真 slim 小库＋哨兵作品）并激活。
        final marker = await _seedMarkerDb(
          File(path.join(root.path, 'marker.db')),
        );
        await File(marker.path).copy(importedPath);
        await source.markActivated(
          origin: 'import',
          libraryVersion: 'marker-v1',
          formatVersion: '1',
          coreVersion: 'test',
        );
        final beforeBytes = await File(importedPath).readAsBytes();
        // 市场任务给一个整包哈希错的条目：下载完即失败。
        final entry = ApkRepoEntry(
          pluginId: ActressDbPackage.packageId,
          name: '🔞女优库数据库',
          version: ActressDbPackage.libraryVersion,
          url: Uri.parse('https://example.test/packages/actress_db.exe'),
          sha256: '0' * 64,
          size: await fxpk.length(),
          category: '数据库',
        );
        final service = await runMarketJob(
          entry: entry,
          fetcher: (uri) => _fileChunks(fxpk),
        );
        expect(service.state.value.phase, ImportJobPhase.failed);
        expect(service.state.value.error, contains('现有数据库没变'));
        // 旧库字节一字不动、激活账还是标记库。
        expect(await File(importedPath).readAsBytes(), beforeBytes);
        final activation = await source.loadActivation();
        expect(activation!.libraryVersion, 'marker-v1');
      },
      skip: !available,
      timeout: const Timeout(Duration(minutes: 10)),
    );

    test(
      '本地挂载库互不串账：先挂载、再市场导入，两边各就其位',
      () async {
        // 先挂一个本地外部库（简化库那套的登记面）。
        final mountFile = await _seedMarkerDb(
          File(path.join(root.path, 'mounted', '外挂库.db')),
        );
        final mountBytes = await mountFile.readAsBytes();
        final store = MountedLibraryStore(
          directoryResolver: () async =>
              Directory(path.join(root.path, 'docs')),
        );
        // 文档目录在真机上恒存在（登记文件直写不建目录），
        // 测试里先建好，对齐真机前提。
        await Directory(path.join(root.path, 'docs')).create(recursive: true);
        await store.mount(mountFile.path);
        final mountRecordBefore = await File(
          path.join(root.path, 'docs', 'mounted_libraries.json'),
        ).readAsString();
        // 再走市场一键导入 slim3。
        final entry = await realEntry();
        final service = await runMarketJob(
          entry: entry,
          fetcher: (uri) => _fileChunks(fxpk),
        );
        expect(service.state.value.phase, ImportJobPhase.succeeded);
        // 导入槽是 slim3。
        final activation = await source.loadActivation();
        expect(activation!.libraryVersion, '20261129slim3');
        // 挂载登记与挂载文件一字未动。
        expect(
          await File(
            path.join(root.path, 'docs', 'mounted_libraries.json'),
          ).readAsString(),
          mountRecordBefore,
        );
        expect(await mountFile.readAsBytes(), mountBytes);
        final mounted = await store.load();
        expect(mounted.map((e) => e.path), contains(mountFile.path));
      },
      skip: !available,
      timeout: const Timeout(Duration(minutes: 10)),
    );
  });
}

/// 造一个最小 slim 形标记库（带哨兵作品一行）。
Future<File> _seedMarkerDb(File file) async {
  await file.parent.create(recursive: true);
  if (await file.exists()) await file.delete();
  final db = await FfiDatabase.open(file.path);
  try {
    for (final ddl in [
      'CREATE TABLE schema_meta (key TEXT PRIMARY KEY, value TEXT)',
      'CREATE TABLE actresses (cate_id TEXT, name TEXT, avatar TEXT, sex TEXT, PRIMARY KEY (cate_id)) WITHOUT ROWID',
      'CREATE TABLE videos (vod_id TEXT, title TEXT, pic_url TEXT, category TEXT, tags TEXT, stills TEXT, PRIMARY KEY (vod_id)) WITHOUT ROWID',
      'CREATE TABLE video_actress (vod_id TEXT, cate_id TEXT, PRIMARY KEY (vod_id, cate_id)) WITHOUT ROWID',
      'CREATE TABLE video_play_urls (vod_id TEXT, play_url TEXT, play_from TEXT, PRIMARY KEY (vod_id, play_url)) WITHOUT ROWID',
      'CREATE TABLE tags (tag_name TEXT, PRIMARY KEY (tag_name)) WITHOUT ROWID',
    ]) {
      await db.execute(ddl);
    }
    await db.insert('schema_meta', {
      'key': 'format',
      'value': 'actress_library_slim',
    });
    await db.insert('schema_meta', {
      'key': 'library_version',
      'value': 'marker-v1',
    });
    await db.insert('videos', {
      'vod_id': 'marker-001',
      'title': '标记作品',
      'pic_url': '',
      'category': '有码',
      'tags': '',
    });
  } finally {
    await db.close();
  }
  return file;
}

Future<String> _sha256OfFile(File file) async {
  final accumulator = AccumulatorSink<Digest>();
  final sink = sha256.startChunkedConversion(accumulator);
  await for (final chunk in file.openRead()) {
    sink.add(chunk);
  }
  sink.close();
  return accumulator.events.single.toString();
}
