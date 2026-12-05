// 数据库导入加固批（2026-12-01）补测：目录授权跨版本/机型。
// 1. 流式拷贝：内容对、进度逐块增量、取消删半截目标。
// 2. 嗅探取消：GB 级全程扫逐块查取消，命中抛
//    UnifiedImportSniffCancelled（分发层据此按已取消收尾），
//    不再扫完才停；不取消时判定与旧口径一致。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/stream_copy.dart';
import 'package:fqapp/services/unified_import.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory tmpDir;
  setUp(() {
    tmpDir = Directory.systemTemp.createTempSync('import_hardening_test');
    addTearDown(() {
      if (tmpDir.existsSync()) tmpDir.deleteSync(recursive: true);
    });
  });

  group('流式拷贝 copyFileStreaming', () {
    test('内容一致，进度回调逐块增量、末次等于总量', () async {
      final source = File(path.join(tmpDir.path, 'src.db'));
      // 3MB 伪内容（多块，验证不是整份一把梭）。
      final bytes = List<int>.generate(
        3 * 1024 * 1024,
        (i) => i % 251,
        growable: false,
      );
      await source.writeAsBytes(bytes, flush: true);
      final dest = File(path.join(tmpDir.path, 'sub', 'dst.db'));
      final progress = <int>[];
      final copied = await copyFileStreaming(
        source,
        dest,
        onProgressBytes: progress.add,
      );
      expect(copied, bytes.length);
      expect(await dest.readAsBytes(), bytes);
      expect(progress, isNotEmpty);
      expect(progress.last, bytes.length);
      for (var i = 1; i < progress.length; i++) {
        expect(progress[i], greaterThan(progress[i - 1]));
        expect(progress[i] - progress[i - 1], lessThanOrEqualTo(1024 * 1024));
      }
    });

    test('取消：抛 StreamCopyCancelled 且半截目标被删', () async {
      final source = File(path.join(tmpDir.path, 'src.db'));
      await source.writeAsBytes(
        List<int>.filled(2 * 1024 * 1024, 7),
        flush: true,
      );
      final dest = File(path.join(tmpDir.path, 'dst.db'));
      var calls = 0;
      await expectLater(
        copyFileStreaming(
          source,
          dest,
          isCancelled: () => ++calls > 1,
        ),
        throwsA(isA<StreamCopyCancelled>()),
      );
      expect(dest.existsSync(), isFalse);
    });
  });

  group('嗅探取消', () {
    // 造一份几 MB 的 .sql 形态文件：头部是普通建表语句，
    // 女优标记埋在尾部（合并库实测形态），全程扫才认得出。
    Future<File> plantSql(String name) async {
      final file = File(path.join(tmpDir.path, name));
      final sink = file.openWrite();
      sink.write('CREATE TABLE videos (vod_id TEXT);\n');
      final filler = '-- ${'x' * 1000}\n';
      for (var i = 0; i < 4000; i++) {
        sink.write(filler);
      }
      sink.write(
        "INSERT INTO schema_meta VALUES ('format', 'actress_library');\n",
      );
      sink.write('INSERT INTO videos VALUES (1);\n');
      await sink.close();
      return file;
    }

    test('不取消：全程扫认出女优库（与旧口径一致）', () async {
      final file = await plantSql('a.sql');
      expect(
        await UnifiedImportSniffer.sniff(file.path),
        UnifiedImportKind.actressSql,
      );
      expect(
        await UnifiedImportSniffer.sniffLibraryFormat(file.path),
        'actress_library',
      );
    });

    test('取消：sniff 与 sniffLibraryFormat 都立刻抛取消', () async {
      final file = await plantSql('b.sql');
      await expectLater(
        UnifiedImportSniffer.sniff(file.path, isCancelled: () => true),
        throwsA(isA<UnifiedImportSniffCancelled>()),
      );
      await expectLater(
        UnifiedImportSniffer.sniffLibraryFormat(
          file.path,
          isCancelled: () => true,
        ),
        throwsA(isA<UnifiedImportSniffCancelled>()),
      );
    });
  });
}
