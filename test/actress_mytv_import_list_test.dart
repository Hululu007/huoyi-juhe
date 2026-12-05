import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';

/// MYTV/db 目录清单口径（2026-12-15 用户令：SQL 才叫导入，
/// .db 是挂载直读，两者分开列）：
/// - listMytvDbImportFiles 只列 .sql / .sql.gz
/// - listMytvDbMountFiles 只列 .db / .db.gz
/// 都带真实路径与大小、按名排序、不读内容；目录不存在回空表。
void main() {
  group('ActressDbImportService.listMytvDbImportFiles', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('mytv_list_');
    });

    tearDown(() {
      tempDir.deleteSync(recursive: true);
    });

    ActressDbImportService service() => ActressDbImportService(
      publicRootProvider: () async => tempDir.path,
    );

    test('目录不存在回空表', () async {
      expect(await service().listMytvDbImportFiles(), isEmpty);
    });

    test('导入清单只列 SQL，挂载清单只列 .db', () async {
      final dbDir = Directory('${tempDir.path}/MYTV/db')
        ..createSync(recursive: true);
      File('${dbDir.path}/b.sql').writeAsStringSync('12345');
      File('${dbDir.path}/a.db').writeAsStringSync('123');
      File('${dbDir.path}/c.sql.gz').writeAsStringSync('12');
      File('${dbDir.path}/f.db.gz').writeAsStringSync('1234');
      File('${dbDir.path}/d.txt').writeAsStringSync('nope');
      File('${dbDir.path}/e.SQL').writeAsStringSync('1');
      File('${dbDir.path}/g.DB').writeAsStringSync('1');
      Directory('${dbDir.path}/sub.db').createSync();

      final svc = service();
      final importFiles = await svc.listMytvDbImportFiles();
      expect(importFiles.map((f) => f.name).toList(), [
        'b.sql',
        'c.sql.gz',
        'e.SQL',
      ]);
      expect(importFiles.first.path, '${dbDir.path}/b.sql');
      expect(importFiles.first.sizeBytes, 5);

      final mountFiles = await svc.listMytvDbMountFiles();
      expect(mountFiles.map((f) => f.name).toList(), [
        'a.db',
        'f.db.gz',
        'g.DB',
      ]);
      expect(mountFiles.first.sizeBytes, 3);
    });
  });
}
