// 导入内存纪律 + 换库原子性（2026-11-29 导入闪退修复批）：
// ① 两个流式导入器的临时连接都必须先钉 PRAGMA cache_size
//    =-32768（32MB）与 mmap_size=0 再干活；
// ② .db 路换库是改名口径：旧库变 .bak、新库就位，不再整份
//    拷贝、没有「删 live 再改名」的缺失窗口；
// ③ 换库窗口恢复：live 缺失但 .bak 在时，ActressDbSource
//    .status() 先把 .bak 改名恢复再解析。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/actress_sql_import.dart';
import 'package:fqapp/services/import_memory_pragmas.dart';
import 'package:fqapp/services/site_library_bundle.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingSqlExec implements SqlImportExecutor {
  final executed = <String>[];

  @override
  Future<void> execute(String sql) async => executed.add(sql);

  @override
  Future<void> executeBatch(List<String> statements) async {}

  @override
  Future<List<Map<String, Object?>>> query(String sql) async => [];

  @override
  Future<void> close() async {}
}

class _RecordingSiteExec implements SiteLibrarySqlExecutor {
  final executed = <String>[];

  @override
  Future<void> execute(String sql) async => executed.add(sql);

  @override
  Future<void> executeBatch(List<String> statements) async {}

  @override
  Future<List<Map<String, Object?>>> query(String sql) async => [];

  @override
  Future<void> close() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('applyImportMemoryPragmas 口径：32MB 缓存 + 关映射', () async {
    final sqls = <String>[];
    await applyImportMemoryPragmas((sql) async => sqls.add(sql));
    expect(sqls, ['PRAGMA cache_size = -32768', 'PRAGMA mmap_size = 0']);
  });

  test('ActressSqlImporter 临时连接先钉内存纪律', () async {
    final dir = Directory.systemTemp.createTempSync('pragma_actress_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final sql = File('${dir.path}/tiny.sql');
    await sql.writeAsString('CREATE TABLE videos(id INTEGER);\n');
    final exec = _RecordingSqlExec();
    final importer = ActressSqlImporter(
      executorFactory: (tempPath) async {
        await File(tempPath).writeAsString('');
        return exec;
      },
    );
    final result = await importer.importFile(
      sqlPath: sql.path,
      dbPath: '${dir.path}/live.db',
      closeDatabase: () async {},
      onProgress: (_) {},
    );
    // 假执行器查不到表，校验必拒——但 PRAGMA 在校验之前就已
    // 经下发，这正是要钉的顺序。
    expect(result.ok, isFalse);
    expect(exec.executed, contains('PRAGMA cache_size = -32768'));
    expect(exec.executed, contains('PRAGMA mmap_size = 0'));
  });

  test('合并文件导入器 staging 临时连接先钉内存纪律', () async {
    final dir = Directory.systemTemp.createTempSync('pragma_bundle_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final sql = File('${dir.path}/tiny.sql');
    await sql.writeAsString('CREATE TABLE stations(site_id TEXT);\n');
    final exec = _RecordingSiteExec();
    final importer = SiteLibraryBundleImporter(
      executorFactory: (tempPath) async {
        await File(tempPath).writeAsString('');
        return exec;
      },
    );
    final outcome = await importer.importBundle(
      sqlPath: sql.path,
      siteDbPath: '${dir.path}/site_library.db',
      workDir: dir.path,
      onProgress: (_) {},
    );
    // 无 bundle_manifest 表 → 回 null 交回调用方，但 staging
    // 执行前必须已先钉内存纪律 PRAGMA。
    expect(outcome, isNull);
    expect(exec.executed, contains('PRAGMA cache_size = -32768'));
    expect(exec.executed, contains('PRAGMA mmap_size = 0'));
    expect(exec.executed, contains('PRAGMA synchronous=OFF'));
  });

  group('.db 路换库（改名口径）', () {
    late Directory dir;
    late String importedPath;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('db_swap_');
      importedPath = '${dir.path}/imported.db';
    });
    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    ActressDbImportService makeService() {
      final source = ActressDbSource(
        importedPath: () async => importedPath,
        externalPath: () async => '',
        preferences: SharedPreferences.getInstance,
        isIOS: () => false,
      );
      return ActressDbImportService(
        source: source,
        dbValidator: (_) async =>
            const ActressDbValidation(ok: true, works: 7),
        dbVersionChecker: (_) async =>
            (info: const ActressLibraryVersionInfo(), error: null),
      );
    }

    test('旧库变 .bak、新库就位、内容对平', () async {
      await File(importedPath).writeAsString('OLD');
      final picked = File('${dir.path}/picked.db');
      await picked.writeAsString('NEW');
      final outcome = await makeService().importLocalFile(
        localPath: picked.path,
        closeDatabase: () async {},
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(await File(importedPath).readAsString(), 'NEW');
      expect(await File('$importedPath.bak').readAsString(), 'OLD');
      // 中转文件不残留。
      expect(File('$importedPath.importing-db').existsSync(), isFalse);
    });

    test('无旧库时直接就位、不造 .bak', () async {
      final picked = File('${dir.path}/picked.db');
      await picked.writeAsString('NEW');
      final outcome = await makeService().importLocalFile(
        localPath: picked.path,
        closeDatabase: () async {},
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(await File(importedPath).readAsString(), 'NEW');
      expect(File('$importedPath.bak').existsSync(), isFalse);
    });
  });

  test('换库窗口恢复：live 缺失+.bak 在，status() 先恢复', () async {
    final dir = Directory.systemTemp.createTempSync('bak_recovery_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final importedPath = '${dir.path}/imported.db';
    await File('$importedPath.bak').writeAsString('RESCUED');
    final source = ActressDbSource(
      importedPath: () async => importedPath,
      externalPath: () async => '',
      worksCounter: (_) async => 5,
      preferences: SharedPreferences.getInstance,
      isIOS: () => false,
    );
    final status = await source.status();
    expect(await File(importedPath).readAsString(), 'RESCUED');
    expect(status.imported.exists, isTrue);
    expect(status.activated, isTrue);
  });
}
