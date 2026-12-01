// 导入闪退修复批（2026-12-01）补测：用户在平板上点「从
// MYTV/db 导入」、第二次授权后 App 后台死亡。根因与修法
// 见工地 REPORT.md。本文件用 GB 级稀疏文件造一个假
// MYTV/db，证明：
// 1. 列表只回名字＋大小，不读内容（GB 级文件秒回）；
// 2. 认库对 .db 只读文件头、对头部有标记的 .sql 头部定案
//    （不整读）；取消口径首块即生效；
// 3. 点选导入的拷贝走流式分块：进度增量有界、总量对得上、
//    取消删半截目标；
// 4. 镜像在提供方给不出元数据时信旧戳记、不每个冷启重拷；
// 5. 重新授权后持久授权回收被以「新目录＋已存单文件」为
//    保留集调用（防配额攒满）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_db_import.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/actress_storage_access.dart';
import 'package:fqapp/services/stream_copy.dart';
import 'package:fqapp/services/unified_import.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

const _gb = 1024 * 1024 * 1024;

/// 造稀疏文件：逻辑大小 [size]，只在指定偏移写真实字节，
/// 其余是空洞（磁盘上不占空间、读出来是 0）。
Future<File> sparseFile(
  Directory dir,
  String name,
  int size, {
  Map<int, List<int>> patches = const {},
}) async {
  final file = File(path.join(dir.path, name));
  await file.parent.create(recursive: true);
  final raf = await file.open(mode: FileMode.write);
  try {
    for (final entry in patches.entries) {
      await raf.setPosition(entry.key);
      await raf.writeFrom(entry.value);
    }
    await raf.setPosition(size - 1);
    await raf.writeFrom([0]);
  } finally {
    await raf.close();
  }
  return file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('import_crash_fix_test');
    addTearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });
  });

  group('假 MYTV/db（多个 GB 级稀疏文件）', () {
    Future<Directory> fakeMytvDb() async {
      final dbDir = Directory(path.join(root.path, 'MYTV', 'db'));
      await dbDir.create(recursive: true);
      // 与用户现场同量级的名字与大小（稀疏造，不占真空间）。
      await sparseFile(dbDir, '女优库.db', (0.97 * _gb).round(), patches: {
        0: 'SQLite format 3\u0000'.codeUnits,
      });
      await sparseFile(dbDir, '女优库_old.db', (1.09 * _gb).round());
      await sparseFile(dbDir, '站点.sql', (0.93 * _gb).round());
      await sparseFile(dbDir, 'merged.sql', (0.91 * _gb).round());
      await sparseFile(dbDir, '瘦身.db', 255 * 1024 * 1024);
      await sparseFile(dbDir, '磁力库.sql', 106 * 1024 * 1024);
      await File(path.join(dbDir.path, '说明.txt')).writeAsString('x');
      return dbDir;
    }

    test('列表只回名字＋大小且快速，不读文件内容', () async {
      await fakeMytvDb();
      final service = ActressDbImportService(
        publicRootProvider: () async => root.path,
      );
      final watch = Stopwatch()..start();
      final files = await service.listMytvDbImportFiles();
      watch.stop();
      // 6 份可导文件（.txt 被排除），按名排序，大小与逻辑
      // 大小一致；全程只 stat 不读内容，GB 级也应秒回。
      expect(files.length, 6);
      expect(files.map((f) => f.name), [
        'merged.sql',
        '女优库.db',
        '女优库_old.db',
        '瘦身.db',
        '磁力库.sql',
        '站点.sql',
      ]);
      final main = files.firstWhere((f) => f.name == '女优库.db');
      expect(main.sizeBytes, (0.97 * _gb).round());
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('认库：1.2GB 稀疏 .db 只凭文件头定案，不整读', () async {
      final file = await sparseFile(
        root,
        '大库.db',
        (1.2 * _gb).round(),
        patches: {0: 'SQLite format 3\u0000'.codeUnits},
      );
      final watch = Stopwatch()..start();
      final kind = await UnifiedImportSniffer.sniff(file.path);
      watch.stop();
      expect(kind, UnifiedImportKind.actressDb);
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('认库：标记在头部的 .sql 头部定案，不扫全程', () async {
      final head = '-- dump\n'
          'CREATE TABLE videos (id INTEGER);\n'
          "INSERT INTO schema_meta VALUES('format','actress_library');\n";
      final file = await sparseFile(
        root,
        '头部标记.sql',
        (0.9 * _gb).round(),
        patches: {0: head.codeUnits},
      );
      final watch = Stopwatch()..start();
      final kind = await UnifiedImportSniffer.sniff(file.path);
      watch.stop();
      expect(kind, UnifiedImportKind.actressSql);
      expect(watch.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('认库：取消口径在扫描首块即抛取消异常', () async {
      // 无任何标记的 GB 级 .sql：正常要扫全程；取消标志一
      // 置位必须立刻停，不许把全程扫完。
      final file = await sparseFile(root, '无标记.sql', (0.9 * _gb).round());
      await expectLater(
        UnifiedImportSniffer.sniff(file.path, isCancelled: () => true),
        throwsA(isA<UnifiedImportSniffCancelled>()),
      );
    });
  });

  group('流式拷贝', () {
    test('64MB 稀疏文件：进度增量 ≤1MB、总量对、内容对', () async {
      final source = await sparseFile(
        root,
        '源.db',
        64 * 1024 * 1024,
        patches: {
          0: 'SQLite format 3\u0000'.codeUnits,
          32 * 1024 * 1024: [7, 7, 7],
        },
      );
      final destPath = path.join(root.path, '落点', '目标.db');
      final progress = <int>[];
      final total = await copyFileStreaming(
        source.path,
        destPath,
        onProgress: progress.add,
      );
      expect(total, 64 * 1024 * 1024);
      expect(await File(destPath).length(), 64 * 1024 * 1024);
      var previous = 0;
      for (final value in progress) {
        expect(value - previous, lessThanOrEqualTo(1024 * 1024));
        previous = value;
      }
      expect(progress.last, total);
      final raf = await File(destPath).open();
      try {
        await raf.setPosition(32 * 1024 * 1024);
        expect(await raf.read(3), [7, 7, 7]);
      } finally {
        await raf.close();
      }
    });

    test('取消：抛 StreamCopyCancelled 且半截目标被删', () async {
      final source = await sparseFile(root, '源2.db', 64 * 1024 * 1024);
      final destPath = path.join(root.path, '目标2.db');
      var calls = 0;
      await expectLater(
        copyFileStreaming(
          source.path,
          destPath,
          isCancelled: () => ++calls > 1,
        ),
        throwsA(isA<StreamCopyCancelled>()),
      );
      expect(await File(destPath).exists(), isFalse);
    });
  });

  group('镜像与授权', () {
    ActressStorageAccess fakeAccess({
      required List<ActressDbDocument> docs,
      required Map<String, List<int>> contents,
      required List<String> copiedUris,
    }) {
      return ActressStorageAccess(
        pickTree: () async => null,
        pickFile: () async => null,
        listDbFiles: (_) async => docs,
        statDocument: (_) async => null,
        copyDocument: (uri, destPath) async {
          final bytes = contents[uri] ?? const [1];
          await File(destPath).writeAsBytes(bytes, flush: true);
          copiedUris.add(uri);
          return bytes.length;
        },
        hasGrant: (_) async => true,
      );
    }

    test('提供方给不出元数据时信旧戳记，二次同步不重拷', () async {
      // 某些文档提供方 size=-1、时间戳=0：旧口径戳记永远比
      // 不出「没变」，每个冷启全量重拷几个 GB（重进死循环
      // 的根）。新口径：有旧戳记且镜像在，就信旧拷贝。
      final main = ActressDbDocument(
        uri: 'u-main',
        name: '女优库.db',
        relPath: 'db/女优库.db',
        size: -1,
        lastModifiedMs: 0,
      );
      final copied = <String>[];
      final mirror = ActressDbMirror(
        access: fakeAccess(
          docs: [main],
          contents: {'u-main': [1, 2, 3]},
          copiedUris: copied,
        ),
      );
      final first = await mirror.sync(documentsDir: root, treeUri: 't');
      expect(first.ok, isTrue);
      expect(first.copiedCount, 1);
      copied.clear();
      final second = await mirror.sync(documentsDir: root, treeUri: 't');
      expect(second.ok, isTrue);
      expect(second.copiedCount, 0);
      expect(copied, isEmpty);
      // 但重新授权强制重拷主库仍生效（用户换了文件又给不出
      // 元数据时的兜底）。
      final third = await mirror.sync(
        documentsDir: root,
        treeUri: 't',
        forceRecopyMain: true,
      );
      expect(third.copiedCount, 1);
    });

    test('重新授权后回收多余持久授权，保留集=新目录＋已存单文件', () async {
      SharedPreferences.setMockInitialValues({});
      await ActressDbGrantStore.saveFile('content://doc/old', '旧库.db');
      List<String>? keepSeen;
      final access = ActressStorageAccess(
        pickTree: () async => {'uri': 'content://tree/new'},
        pickFile: () async => null,
        listDbFiles: (_) async => const [],
        statDocument: (_) async => null,
        copyDocument: (_, _) async => 0,
        hasGrant: (_) async => true,
        pruneGrants: (keep) async {
          keepSeen = keep;
          return 3;
        },
      );
      final bind = ActressMytvBind(
        storageAccess: access,
        isIOS: () => false,
      );
      expect(await bind.grantFolderAccess(), isTrue);
      expect(keepSeen, ['content://tree/new', 'content://doc/old']);
    });
  });
}
