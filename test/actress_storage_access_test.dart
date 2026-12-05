// 演员库安卓兼容批（2026-11-26）补测：SAF 存储授权层。
// 1. 镜像同步：首次只急拷主库（副库登记待拷）、二次零拷
//    （戳记命中）、变更只拷主库、授权里去掉的库镜像被清、
//    主库认 db/女优库.db。副库调 mirrorDocument 按需补拷。
//    （导入加固批 2026-12-01 改语义，原「首次全拷」作废。）
// 2. 没有主库（目录里没 女优库.db）：报清原因、副库登记待拷。
// 3. 单文件授权：选的那本就是主库，不论文件名。
// 4. 主库拷贝失败：整单失败报清；副库补拷失败回 null。
// 5. 授权存档：SharedPreferences 往返与清除。
// 6. 导入加固批：元数据未知信旧戳记不重拷＋强制重拷主库、
//    授权回收/取消拷贝接线、同步串行不并发。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_storage_access.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

/// 假通道层：文档清单与内容由测试给，copy 真写文件（镜像逻辑
/// 要验真实落盘与戳记）。
class _FakeStorage {
  _FakeStorage(this.docs, this.contents);

  List<ActressDbDocument> docs;
  final Map<String, List<int>> contents;
  final copiedUris = <String>[];
  String? failCopyUri;

  ActressStorageAccess get access => ActressStorageAccess(
    pickTree: () async => null,
    pickFile: () async => null,
    listDbFiles: (_) async => docs,
    statDocument: (_) async => null,
    copyDocument: (uri, destPath) async {
      if (uri == failCopyUri) throw StateError('假拷贝失败');
      final bytes = contents[uri] ?? const [1];
      await File(destPath).writeAsBytes(bytes, flush: true);
      copiedUris.add(uri);
      return bytes.length;
    },
    hasGrant: (_) async => true,
  );
}

ActressDbDocument _doc(
  String relPath, {
  required String uri,
  required int size,
  int lastModifiedMs = 1000,
}) {
  return ActressDbDocument(
    uri: uri,
    name: path.basename(relPath),
    relPath: relPath,
    size: size,
    lastModifiedMs: lastModifiedMs,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory docsDir;
  setUp(() {
    docsDir = Directory.systemTemp.createTempSync('actress_mirror_test');
    addTearDown(() {
      if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
    });
  });

  group('镜像同步', () {
    test('首次只急拷主库、副库待拷、补拷后齐全、变更只拷主库', () async {
      final main = _doc('db/女优库.db', uri: 'u-main', size: 4);
      final side = _doc('db/副库.db', uri: 'u-side', size: 3);
      final fake = _FakeStorage([main, side], {
        'u-main': [1, 2, 3, 4],
        'u-side': [5, 6, 7],
      });
      final mirror = ActressDbMirror(access: fake.access);

      final first = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(first.ok, isTrue);
      expect(first.copiedCount, 1);
      expect(fake.copiedUris, ['u-main']);
      expect(
        first.mainDbPath,
        path.join(
          docsDir.path,
          ActressDbMirror.mirrorDirName,
          'db__女优库.db',
        ),
      );
      expect(first.dbPaths.length, 1);
      expect(first.deferredDocs.map((d) => d.uri), ['u-side']);
      expect(File(first.mainDbPath).readAsBytesSync(), [1, 2, 3, 4]);

      // 二次同步：主库戳记命中零拷，副库仍待拷。
      fake.copiedUris.clear();
      final second = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(second.ok, isTrue);
      expect(second.copiedCount, 0);
      expect(fake.copiedUris, isEmpty);
      expect(second.deferredDocs.map((d) => d.uri), ['u-side']);

      // 按需补拷副库：落盘＋戳记，之后同步认它没变。
      final sidePath = await mirror.mirrorDocument(
        documentsDir: docsDir,
        doc: side,
      );
      expect(sidePath, isNotNull);
      expect(File(sidePath!).readAsBytesSync(), [5, 6, 7]);
      fake.copiedUris.clear();
      final third = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(third.ok, isTrue);
      expect(third.copiedCount, 0);
      expect(third.dbPaths.length, 2);
      expect(third.deferredDocs, isEmpty);

      // 主库变了（时间戳变）：只重拷主库。
      fake.docs = [
        _doc('db/女优库.db', uri: 'u-main', size: 4, lastModifiedMs: 2000),
        side,
      ];
      fake.copiedUris.clear();
      final fourth = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(fourth.ok, isTrue);
      expect(fourth.copiedCount, 1);
      expect(fake.copiedUris, ['u-main']);
    });

    test('授权里去掉的库，镜像被清掉', () async {
      final main = _doc('db/女优库.db', uri: 'u-main', size: 2);
      final side = _doc('db/副库.db', uri: 'u-side', size: 2);
      final fake = _FakeStorage([main, side], {
        'u-main': [1, 2],
        'u-side': [3, 4],
      });
      final mirror = ActressDbMirror(access: fake.access);
      final first = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      // 副库先按需补拷出镜像，再验证撤授权后被清。
      final sidePath = await mirror.mirrorDocument(
        documentsDir: docsDir,
        doc: side,
      );
      final sideMirror = File(sidePath!);
      expect(sideMirror.existsSync(), isTrue);
      expect(first.mirrorDir.path, sideMirror.parent.path);

      fake.docs = [main];
      final second = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(second.ok, isTrue);
      expect(sideMirror.existsSync(), isFalse);
      expect(second.dbPaths.length, 1);
    });

    test('目录里没有 女优库.db：报清原因、副库登记待拷', () async {
      final side = _doc('db/副库.db', uri: 'u-side', size: 2);
      final fake = _FakeStorage([side], {
        'u-side': [3, 4],
      });
      final mirror = ActressDbMirror(access: fake.access);
      final result = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(result.ok, isFalse);
      expect(result.mainDbPath, isEmpty);
      expect(result.error, contains('没有 女优库.db'));
      expect(result.dbPaths, isEmpty);
      expect(result.deferredDocs.map((d) => d.uri), ['u-side']);
    });

    test('单文件授权：选的那本就是主库，不论文件名', () async {
      final picked = _doc('AV总库.db', uri: 'u-picked', size: 3);
      final fake = _FakeStorage(const [], {
        'u-picked': [9, 9, 9],
      });
      final mirror = ActressDbMirror(access: fake.access);
      final result = await mirror.sync(
        documentsDir: docsDir,
        fileDoc: picked,
      );
      expect(result.ok, isTrue);
      expect(path.basename(result.mainDbPath), 'AV总库.db');
      expect(File(result.mainDbPath).readAsBytesSync(), [9, 9, 9]);
    });

    test('主库拷贝失败整单失败；副库补拷失败回 null', () async {
      final main = _doc('db/女优库.db', uri: 'u-main', size: 2);
      final side = _doc('db/副库.db', uri: 'u-side', size: 2);
      final fake = _FakeStorage([main, side], {
        'u-main': [1, 2],
        'u-side': [3, 4],
      });
      final mirror = ActressDbMirror(access: fake.access);

      fake.failCopyUri = 'u-main';
      final failed = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(failed.ok, isFalse);
      expect(failed.error, contains('主库镜像失败'));

      // 副库同步时只登记不拷，拷贝失败挪到按需补拷时回 null。
      fake.failCopyUri = 'u-side';
      final partial = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(partial.mainDbPath, isNotEmpty);
      expect(partial.dbPaths.length, 1);
      expect(partial.error, isNull);
      expect(
        await mirror.mirrorDocument(documentsDir: docsDir, doc: side),
        isNull,
      );
    });

    test('空目录：报没有 .db 文件', () async {
      final fake = _FakeStorage(const [], const {});
      final mirror = ActressDbMirror(access: fake.access);
      final result = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/empty',
      );
      expect(result.ok, isFalse);
      expect(result.error, contains('没有找到 .db 文件'));
    });
  });

  group('导入加固批', () {
    test('元数据未知：信旧戳记不重拷，强制重拷只对主库', () async {
      // 提供方不给大小/时间戳（size=-1、mtime=0）的机型形态。
      final main = _doc(
        'db/女优库.db',
        uri: 'u-main',
        size: -1,
        lastModifiedMs: 0,
      );
      final fake = _FakeStorage([main], {
        'u-main': [7, 7],
      });
      final mirror = ActressDbMirror(access: fake.access);

      final first = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(first.ok, isTrue);
      expect(first.copiedCount, 1);

      // 旧口径这里恒判已变、每轮重拷；新口径信戳记零拷。
      fake.copiedUris.clear();
      final second = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(second.ok, isTrue);
      expect(second.copiedCount, 0);
      expect(fake.copiedUris, isEmpty);

      // 重新授权后的一次性强制重拷：只这一次、只主库。
      final third = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
        forceRecopyMain: true,
      );
      expect(third.copiedCount, 1);
      fake.copiedUris.clear();
      final fourth = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree/MYTV',
      );
      expect(fourth.copiedCount, 0);
    });

    test('授权回收与取消拷贝：保留集与目标路径原样透传', () async {
      Set<String>? kept;
      String? cancelledDest;
      final access = ActressStorageAccess(
        pickTree: () async => null,
        pickFile: () async => null,
        listDbFiles: (_) async => const [],
        statDocument: (_) async => null,
        copyDocument: (_, _) async => 0,
        hasGrant: (_) async => true,
        prunePersistedGrants: (keepUris) async {
          kept = keepUris;
          return 3;
        },
        cancelCopy: (destPath) async {
          cancelledDest = destPath;
        },
      );
      final released = await access.prunePersistedGrants(
        keepUris: {'content://tree/MYTV', 'content://doc/1'},
      );
      expect(released, 3);
      expect(kept, {'content://tree/MYTV', 'content://doc/1'});
      await access.cancelCopy('/tmp/x.db');
      expect(cancelledDest, '/tmp/x.db');
    });

    test('并发两轮同步串行执行，拷贝不交叠', () async {
      final main = _doc('db/女优库.db', uri: 'u-main', size: 2);
      var inFlight = false;
      var overlapped = false;
      final access = ActressStorageAccess(
        pickTree: () async => null,
        pickFile: () async => null,
        listDbFiles: (_) async => [main],
        statDocument: (_) async => null,
        copyDocument: (uri, destPath) async {
          if (inFlight) overlapped = true;
          inFlight = true;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight = false;
          await File(destPath).writeAsBytes([1, 2], flush: true);
          return 2;
        },
        hasGrant: (_) async => true,
      );
      final mirror = ActressDbMirror(access: access);
      final results = await Future.wait([
        mirror.sync(documentsDir: docsDir, treeUri: 'content://tree/MYTV'),
        mirror.sync(documentsDir: docsDir, treeUri: 'content://tree/MYTV'),
      ]);
      expect(overlapped, isFalse);
      expect(results.every((r) => r.ok), isTrue);
    });
  });

  group('授权存档', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('目录/单文件授权往返与清除', () async {
      await ActressDbGrantStore.saveTree('content://tree/MYTV');
      await ActressDbGrantStore.saveFile('content://doc/1', '总库.db');
      final loaded = await ActressDbGrantStore.load();
      expect(loaded.treeUri, 'content://tree/MYTV');
      expect(loaded.fileUri, 'content://doc/1');
      expect(loaded.fileName, '总库.db');

      await ActressDbGrantStore.clear();
      final cleared = await ActressDbGrantStore.load();
      expect(cleared.treeUri, isNull);
      expect(cleared.fileUri, isNull);
      expect(cleared.fileName, isNull);
    });
  });

  group('文档解析', () {
    test('原生 map 解析：缺字段给默认值，uri 空的丢掉', () {
      final doc = ActressDbDocument.fromNative({
        'uri': 'content://doc/9',
        'name': 'a.db',
        'relPath': 'db/a.db',
        'size': 12,
        'lastModified': 34,
      });
      expect(doc, isNotNull);
      expect(doc!.size, 12);
      expect(doc.lastModifiedMs, 34);
      expect(ActressDbDocument.fromNative({'name': 'x.db'}), isNull);
      expect(ActressDbDocument.fromNative(null), isNull);
    });
  });
}
