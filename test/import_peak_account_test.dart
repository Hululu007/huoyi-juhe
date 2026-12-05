// Peak-memory account for the 20261129+2 device import crash
// (xiuxian_sites_import_fix_20261129): desktop FFI executor driving
// the PRODUCTION ActressSqlImporter on the real merged file the
// user was sent (女优库-磁力合并-20261128.sql.gz), plus the two
// landing-phase operations the earlier bigfile tests never
// measured with production SQL: the segment post-process index
// builds (same six CREATE INDEX statements on the same data
// volume) and the .db route (validate queries + file copy).
// Fixtures are large local files not in the repo: when a fixture
// is missing the case skips itself.
import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_sql_import.dart';
import 'package:fqapp/services/site_library_bundle.dart'
    show actressSegmentIndexDdl;

// ---- libsqlite3 bindings (same set as sql_import_bigfile_test) ----
typedef _OpenNative = Int32 Function(Pointer<Utf8>, Pointer<Pointer<Void>>);
typedef _OpenDart = int Function(Pointer<Utf8>, Pointer<Pointer<Void>>);
typedef _CloseNative = Int32 Function(Pointer<Void>);
typedef _CloseDart = int Function(Pointer<Void>);
typedef _ExecNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _ExecDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Void>,
      Pointer<Pointer<Utf8>>,
    );
typedef _ErrmsgNative = Pointer<Utf8> Function(Pointer<Void>);
typedef _ErrmsgDart = Pointer<Utf8> Function(Pointer<Void>);
typedef _PrepareNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Int32,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PrepareDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      int,
      Pointer<Pointer<Void>>,
      Pointer<Pointer<Utf8>>,
    );
typedef _StepNative = Int32 Function(Pointer<Void>);
typedef _StepDart = int Function(Pointer<Void>);
typedef _FinalizeNative = Int32 Function(Pointer<Void>);
typedef _FinalizeDart = int Function(Pointer<Void>);
typedef _ColCountNative = Int32 Function(Pointer<Void>);
typedef _ColCountDart = int Function(Pointer<Void>);
typedef _ColNameNative = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _ColNameDart = Pointer<Utf8> Function(Pointer<Void>, int);
typedef _ColTypeNative = Int32 Function(Pointer<Void>, Int32);
typedef _ColTypeDart = int Function(Pointer<Void>, int);
typedef _ColIntNative = Int64 Function(Pointer<Void>, Int32);
typedef _ColIntDart = int Function(Pointer<Void>, int);
typedef _ColDoubleNative = Double Function(Pointer<Void>, Int32);
typedef _ColDoubleDart = double Function(Pointer<Void>, int);
typedef _ColTextNative = Pointer<Utf8> Function(Pointer<Void>, Int32);
typedef _ColTextDart = Pointer<Utf8> Function(Pointer<Void>, int);

class _Sqlite {
  _Sqlite._(DynamicLibrary lib)
    : open = lib.lookupFunction<_OpenNative, _OpenDart>('sqlite3_open'),
      close = lib.lookupFunction<_CloseNative, _CloseDart>('sqlite3_close'),
      exec = lib.lookupFunction<_ExecNative, _ExecDart>('sqlite3_exec'),
      errmsg = lib.lookupFunction<_ErrmsgNative, _ErrmsgDart>('sqlite3_errmsg'),
      prepare =
          lib.lookupFunction<_PrepareNative, _PrepareDart>(
            'sqlite3_prepare_v2',
          ),
      step = lib.lookupFunction<_StepNative, _StepDart>('sqlite3_step'),
      finalize =
          lib.lookupFunction<_FinalizeNative, _FinalizeDart>(
            'sqlite3_finalize',
          ),
      columnCount =
          lib.lookupFunction<_ColCountNative, _ColCountDart>(
            'sqlite3_column_count',
          ),
      columnName =
          lib.lookupFunction<_ColNameNative, _ColNameDart>(
            'sqlite3_column_name',
          ),
      columnType =
          lib.lookupFunction<_ColTypeNative, _ColTypeDart>(
            'sqlite3_column_type',
          ),
      columnInt =
          lib.lookupFunction<_ColIntNative, _ColIntDart>(
            'sqlite3_column_int64',
          ),
      columnDouble =
          lib.lookupFunction<_ColDoubleNative, _ColDoubleDart>(
            'sqlite3_column_double',
          ),
      columnText =
          lib.lookupFunction<_ColTextNative, _ColTextDart>(
            'sqlite3_column_text',
          );

  static final _Sqlite instance = _Sqlite._(
    DynamicLibrary.open('/lib/x86_64-linux-gnu/libsqlite3.so.0'),
  );

  final _OpenDart open;
  final _CloseDart close;
  final _ExecDart exec;
  final _ErrmsgDart errmsg;
  final _PrepareDart prepare;
  final _StepDart step;
  final _FinalizeDart finalize;
  final _ColCountDart columnCount;
  final _ColNameDart columnName;
  final _ColTypeDart columnType;
  final _ColIntDart columnInt;
  final _ColDoubleDart columnDouble;
  final _ColTextDart columnText;
}

class FfiImportExecutor implements SqlImportExecutor {
  FfiImportExecutor._(this._db);

  final Pointer<Void> _db;
  bool _closed = false;

  static Future<FfiImportExecutor> openDb(String path) async {
    final s = _Sqlite.instance;
    final pathPtr = path.toNativeUtf8();
    final dbPtr = calloc<Pointer<Void>>();
    try {
      final rc = s.open(pathPtr, dbPtr);
      final db = dbPtr.value;
      if (rc != 0) {
        final msg = db == nullptr
            ? 'sqlite3_open failed rc=$rc'
            : s.errmsg(db).toDartString();
        if (db != nullptr) s.close(db);
        throw StateError(msg);
      }
      return FfiImportExecutor._(db);
    } finally {
      calloc.free(pathPtr);
      calloc.free(dbPtr);
    }
  }

  String _err() {
    try {
      return _Sqlite.instance.errmsg(_db).toDartString();
    } catch (_) {
      return 'unknown sqlite error';
    }
  }

  void _execRaw(String sql) {
    final s = _Sqlite.instance;
    final sqlPtr = sql.toNativeUtf8();
    try {
      final rc = s.exec(_db, sqlPtr, nullptr, nullptr, nullptr);
      if (rc != 0) {
        throw StateError(
          '${_err()} [sql head: ${sql.length > 100 ? sql.substring(0, 100) : sql}]',
        );
      }
    } finally {
      calloc.free(sqlPtr);
    }
  }

  @override
  Future<void> execute(String sql) async => _execRaw(sql);

  @override
  Future<void> executeBatch(List<String> statements) async {
    _execRaw('BEGIN');
    try {
      for (final st in statements) {
        _execRaw(st);
      }
    } catch (e) {
      try {
        _execRaw('ROLLBACK');
      } catch (_) {}
      rethrow;
    }
    _execRaw('COMMIT');
  }

  @override
  Future<List<Map<String, Object?>>> query(String sql) async {
    final s = _Sqlite.instance;
    final sqlPtr = sql.toNativeUtf8();
    final stmtPtr = calloc<Pointer<Void>>();
    try {
      final rc = s.prepare(_db, sqlPtr, -1, stmtPtr, nullptr);
      if (rc != 0) throw StateError(_err());
      final stmt = stmtPtr.value;
      final rows = <Map<String, Object?>>[];
      try {
        final n = s.columnCount(stmt);
        final names = <String>[
          for (var i = 0; i < n; i++) s.columnName(stmt, i).toDartString(),
        ];
        while (true) {
          final stepRc = s.step(stmt);
          if (stepRc == 101) break;
          if (stepRc != 100) throw StateError(_err());
          final row = <String, Object?>{};
          for (var i = 0; i < n; i++) {
            final type = s.columnType(stmt, i);
            Object? value;
            switch (type) {
              case 1:
                value = s.columnInt(stmt, i);
              case 2:
                value = s.columnDouble(stmt, i);
              case 3:
                final p = s.columnText(stmt, i);
                value = p == nullptr ? null : p.toDartString();
              case 5:
                value = null;
              default:
                final p = s.columnText(stmt, i);
                value = p == nullptr ? null : p.toDartString();
            }
            row[names[i]] = value;
          }
          rows.add(row);
        }
      } finally {
        s.finalize(stmt);
      }
      return rows;
    } finally {
      calloc.free(sqlPtr);
      calloc.free(stmtPtr);
    }
  }

  Future<int> count(String table) async {
    final rows = await query('SELECT COUNT(*) AS c FROM "$table"');
    return (rows.first['c'] as num).toInt();
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _Sqlite.instance.close(_db);
  }
}

// ---- peak sampler ----------------------------------------------------------

class _Peak {
  var peakRss = 0;
  Timer? _timer;
  final sw = Stopwatch()..start();

  void start() {
    _timer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      sample();
    });
  }

  void sample() {
    final rss = ProcessInfo.currentRss;
    if (rss > peakRss) peakRss = rss;
  }

  void note(String label, String what) {
    sample();
    // ignore: avoid_print
    print(
      '[$label] t=${sw.elapsed.inSeconds}s $what '
      'rss=${(ProcessInfo.currentRss / 1048576).toStringAsFixed(1)}MB '
      'peak=${(peakRss / 1048576).toStringAsFixed(1)}MB',
    );
  }

  void stop() => _timer?.cancel();

  double get peakMb => peakRss / 1048576;
}

// ---- fixtures ---------------------------------------------------------------

const _workDir = '/home/hatch/workspace/xiuxian_sites_import_fix_20261129/work';
const _mergedSqlGz =
    '/home/hatch/workspace/xiuxian_db_merge_magnet_20261128/out/'
    '女优库-磁力合并-20261128.sql.gz';
const _mergedDb =
    '/home/hatch/workspace/xiuxian_db_merge_magnet_20261128/out/'
    '女优库-磁力合并-20261128.db';

void main() {
  test('peak A: merged sql.gz via production ActressSqlImporter', () async {
    if (!await File(_mergedSqlGz).exists()) {
      markTestSkipped('fixture missing: $_mergedSqlGz');
      return;
    }
    await Directory(_workDir).create(recursive: true);
    final dbPath = '$_workDir/merged_repro.db';
    for (final p in [dbPath, '$dbPath.bak', '$dbPath.importing']) {
      final f = File(p);
      if (await f.exists()) await f.delete();
    }
    final peak = _Peak()..start();
    var lastPrint = -200000;
    final importer = ActressSqlImporter(
      executorFactory: (tempPath) => FfiImportExecutor.openDb(tempPath),
    );
    final result = await importer.importFile(
      sqlPath: _mergedSqlGz,
      dbPath: dbPath,
      closeDatabase: () async {},
      onProgress: (progress) {
        peak.sample();
        if (progress.statements - lastPrint >= 200000) {
          lastPrint = progress.statements;
          peak.note(
            'A',
            'phase=${progress.phase} statements=${progress.statements}',
          );
        }
      },
    );
    peak.stop();
    peak.note(
      'A',
      'RESULT ok=${result.ok} error=${result.error} '
      'videos=${result.videos} actresses=${result.actresses} '
      'playUrls=${result.playUrls}',
    );
    expect(result.ok, isTrue, reason: 'import failed: ${result.error}');
    expect(result.videos, 513768);
    expect(result.actresses, 32276);
    expect(result.playUrls, 619930);
    expect(
      peak.peakRss,
      lessThan(500 * 1024 * 1024),
      reason: 'peak RSS ${peak.peakMb.toStringAsFixed(1)}MB >= 500MB',
    );
  }, timeout: const Timeout(Duration(minutes: 90)));

  test('peak B: segment post-process index builds on merged data', () async {
    if (!await File(_mergedDb).exists()) {
      markTestSkipped('fixture missing: $_mergedDb');
      return;
    }
    await Directory(_workDir).create(recursive: true);
    final copyPath = '$_workDir/index_repro.db';
    final copy = File(copyPath);
    if (await copy.exists()) await copy.delete();
    await File(_mergedDb).copy(copyPath);
    final peak = _Peak()..start();
    final db = await FfiImportExecutor.openDb(copyPath);
    try {
      // Mirror of productionSegmentDbPostProcess: drop the six
      // standard indexes (the offline-built .db already has them),
      // then rebuild with the exact production DDL list. When the
      // IMPORT_FIX_PRAGMAS env flag is set, apply the same
      // connection pragmas the fixed production code applies.
      if (Platform.environment['IMPORT_FIX_PRAGMAS'] == '1') {
        await db.execute('PRAGMA cache_size = -32768');
        await db.execute('PRAGMA mmap_size = 0');
        peak.note('B', 'fix pragmas applied (cache 32MB, mmap 0)');
      }
      for (final ddl in actressSegmentIndexDdl) {
        final name = RegExp(r'INDEX IF NOT EXISTS (\w+)').firstMatch(ddl)![1];
        await db.execute('DROP INDEX IF EXISTS "$name"');
      }
      peak.note('B', 'indexes dropped');
      for (final ddl in actressSegmentIndexDdl) {
        final name = RegExp(r'INDEX IF NOT EXISTS (\w+)').firstMatch(ddl)![1];
        final t = Stopwatch()..start();
        await db.execute(ddl);
        peak.note('B', 'built $name in ${t.elapsed.inSeconds}s');
      }
    } finally {
      await db.close();
    }
    peak.stop();
    expect(
      peak.peakRss,
      lessThan(500 * 1024 * 1024),
      reason: 'peak RSS ${peak.peakMb.toStringAsFixed(1)}MB >= 500MB',
    );
  }, timeout: const Timeout(Duration(minutes: 60)));

  test('peak C: merged .db route (validate queries + copy)', () async {
    if (!await File(_mergedDb).exists()) {
      markTestSkipped('fixture missing: $_mergedDb');
      return;
    }
    await Directory(_workDir).create(recursive: true);
    final peak = _Peak()..start();
    // Same queries validateActressDbFile runs (production function
    // itself needs sqflite; SQL and file operations are identical).
    final db = await FfiImportExecutor.openDb(_mergedDb);
    try {
      final tables = await db.query(
        "SELECT name FROM sqlite_master WHERE type='table'",
      );
      final names = {for (final row in tables) '${row['name']}'};
      expect(names.contains('videos'), isTrue);
      final works = await db.count('videos');
      peak.note('C', 'validated videos=$works');
      expect(works, 513768);
    } finally {
      await db.close();
    }
    final target = File('$_workDir/db_route_copy.db');
    if (await target.exists()) await target.delete();
    await File(_mergedDb).copy(target.path);
    peak.note('C', 'copied ${await target.length()} bytes');
    peak.stop();
    expect(
      peak.peakRss,
      lessThan(500 * 1024 * 1024),
      reason: 'peak RSS ${peak.peakMb.toStringAsFixed(1)}MB >= 500MB',
    );
  }, timeout: const Timeout(Duration(minutes: 30)));
}
