// 瘦身库真文件端到端终验（2026-11-29 瘦身批）：拿数据批
// 产物 out/女优库-瘦身-20261129.sql.gz（slim2 修订版）经
// ActressSqlImporter 全量回放导入，计数与母库对平
//（513,768／619,930／32,276／609,537），导入后仍是瘦身
// 结构；再跑磁力自动登记，32 片（31 具名分类＋1 兜底）
// 成立、登记作品数 = 磁力作品 94,699。
//
// 本文件只在终验时跑一遍（真文件 63MB、回放产物约
// 274MB），不进日常回归。跑完自清产物。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;

import 'package:fqapp/actress/actress_library_version.dart';
import 'package:fqapp/actress/actress_magnet_library.dart';
import 'package:fqapp/actress/actress_sql_import.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    '真 .sql.gz 全量导入计数对平＋32 片磁力登记',
    () async {
      final gzPath = path.join(
        Directory.current.path,
        '..',
        'xiuxian_slim_db_20261129',
        'out',
        '女优库-瘦身-20261129.sql.gz',
      );
      // 测试从 tree/ 跑时相对路径如上；找不到就按工作区绝对
      // 路径再试一次。
      final gzFile = File(gzPath).existsSync()
          ? File(gzPath)
          : File(
              '/home/hatch/workspace/xiuxian_slim_db_20261129/out/'
              '女优库-瘦身-20261129.sql.gz',
            );
      expect(await gzFile.exists(), isTrue, reason: '真文件不在');

      final workDir = Directory(
        '/home/hatch/workspace/xiuxian_slim_app_20261129/work/e2e',
      );
      await workDir.create(recursive: true);
      final livePath = path.join(workDir.path, 'live.db');
      for (final suffix in ['', '.bak', '.importing']) {
        final stale = File('$livePath$suffix');
        if (await stale.exists()) await stale.delete();
      }
      addTearDown(() async {
        for (final suffix in ['', '.bak', '.importing']) {
          final f = File('$livePath$suffix');
          if (await f.exists()) await f.delete();
        }
      });

      final importer = ActressSqlImporter(
        executorFactory: (tempPath) async =>
            SqfliteImportExecutor(await FfiDatabase.open(tempPath)),
      );
      final outcome = await importer.importFile(
        sqlPath: gzFile.path,
        dbPath: livePath,
        closeDatabase: () async {},
        onProgress: (_) {},
      );
      expect(outcome.ok, isTrue, reason: outcome.error);
      expect(outcome.videos, 513768);
      expect(outcome.playUrls, 619930);
      expect(outcome.actresses, 32276);

      final db = await FfiDatabase.open(livePath);
      Future<int> scalar(String sql) async {
        final rows = await db.rawQuery(sql);
        return (rows.first['c'] as num).toInt();
      }

      expect(
        await scalar('SELECT COUNT(*) AS c FROM video_actress'),
        609537,
      );
      // 导入后仍是瘦身结构（闸没让归一化毁结构）。
      expect(await isSlimLibraryDb(db), isTrue);
      final tables = {
        for (final row in await db.rawQuery(
          "SELECT name FROM sqlite_master WHERE type='table'",
        ))
          row['name'].toString(),
      };
      expect(tables.contains('video_category'), isFalse);

      // 磁力登记：31 具名分类＋1 兜底 = 32 片；登记作品数
      // 与磁力作品总数对平。
      const store = ActressMagnetLibraryStore();
      final registered = await store.ensureAutoRegistered(
        db,
        sourceName: '女优库-瘦身-20261129.sql.gz',
      );
      expect(registered.changed, isTrue);
      expect(registered.registeredWorks, 94699);
      expect(
        await scalar('SELECT COUNT(*) AS c FROM magnet_libraries'),
        32,
      );
      await db.close();
    },
    timeout: const Timeout(Duration(minutes: 9)),
  );
}
