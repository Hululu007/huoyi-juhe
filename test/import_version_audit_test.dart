// 导入链系统版本强取点专查（2026-11-29）：
// 1. importFailureZh 对版本差异下最常见的几类异常（空值强取、
//    通道异常、文件系统、超时）一律给中文，英文原文不上界面；
// 2. SAF 镜像拷贝被通道拒（PlatformException）时，镜像错误与
//    绑定 note 都是清洗后的中文，不带 PlatformException 包装壳；
// 3. 外部根目录提供方抛错/回空时绑定解析不崩、落中文未绑定态。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/actress_storage_access.dart';
import 'package:fqapp/services/sql_text_stream.dart';
import 'package:shared_preferences/shared_preferences.dart';

String? _nullString() => null;

Object _captureNullCheckError() {
  try {
    _nullString()!.length;
  } catch (e) {
    return e;
  }
  throw StateError('预期空值强取要抛错');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('importFailureZh 异常中文化（强取点专查）', () {
    test('空值强取异常（Null check operator）回总括中文', () {
      final zh = importFailureZh(_captureNullCheckError());
      expect(zh, '出错了，现有数据库没有改动');
      expect(zh, isNot(contains('Null check')));
    });

    test('PlatformException 带中文消息：脱壳后保留中文、不带包装', () {
      final zh = importFailureZh(
        PlatformException(code: 'copy_failed', message: '拷贝失败：空间不足'),
      );
      expect(zh, contains('拷贝失败'));
      expect(zh, isNot(contains('PlatformException')));
    });

    test('PlatformException 纯英文消息：回总括中文', () {
      final zh = importFailureZh(
        PlatformException(code: 'error', message: 'Unable to copy file'),
      );
      expect(zh, '出错了，现有数据库没有改动');
      expect(zh, isNot(contains('Unable')));
    });

    test('FileSystemException 换中文说法、不带类名', () {
      final zh = importFailureZh(
        const FileSystemException('Cannot open file', '/data/x.db'),
      );
      expect(zh, contains('文件读写失败'));
      expect(zh, isNot(contains('FileSystemException')));
      expect(zh, isNot(contains('Cannot open')));
    });

    test('TimeoutException 回中文、不带类名', () {
      final zh = importFailureZh(
        TimeoutException('slow', const Duration(seconds: 20)),
      );
      expect(zh, isNot(contains('TimeoutException')));
      expect(zh, contains('没有改动'));
    });

    test('StateError 定版中文保留、剥掉 Bad state 英文前缀', () {
      final zh = importFailureZh(StateError('导入库路径不可用，没法导入磁力分类库'));
      expect(zh, '导入库路径不可用，没法导入磁力分类库');
      expect(zh, isNot(contains('Bad state')));
    });
  });

  group('SAF 镜像与绑定 note 的清洗', () {
    late Directory docsDir;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      docsDir = Directory.systemTemp.createTempSync('version_audit_docs');
      addTearDown(() {
        if (docsDir.existsSync()) docsDir.deleteSync(recursive: true);
      });
    });

    ActressStorageAccess copyFailingStorage() {
      return ActressStorageAccess(
        pickTree: () async => null,
        pickFile: () async => null,
        listDbFiles: (_) async => const [
          ActressDbDocument(
            uri: 'content://tree/db/女优库.db',
            name: '女优库.db',
            relPath: 'db/女优库.db',
            size: 3,
            lastModifiedMs: 7,
          ),
        ],
        statDocument: (_) async => null,
        copyDocument: (_, _) async => throw PlatformException(
          code: 'copy_failed',
          message: '拷贝失败：Permission denied',
        ),
        hasGrant: (_) async => true,
      );
    }

    test('镜像主库拷贝被通道拒：error 是清洗后中文', () async {
      final mirror = ActressDbMirror(access: copyFailingStorage());
      final result = await mirror.sync(
        documentsDir: docsDir,
        treeUri: 'content://tree',
      );
      expect(result.ok, isFalse);
      expect(result.error, isNotNull);
      expect(result.error, contains('主库镜像失败'));
      expect(result.error, contains('拷贝失败'));
      expect(result.error, isNot(contains('PlatformException')));
      expect(result.error, isNot(contains('Bad state')));
    });

    test('绑定 note 带镜像失败原因：清洗后中文、无包装壳', () async {
      SharedPreferences.setMockInitialValues({
        ActressDbGrantStore.keyTreeUri: 'content://tree',
      });
      final bind = ActressMytvBind(
        externalRoot: () async => null,
        documentsDir: () async => docsDir,
        storageAccess: copyFailingStorage(),
        isIOS: () => false,
      );
      final result = await bind.ensureBound();
      expect(result.bound, isFalse);
      expect(result.note, isNotNull);
      expect(result.note, contains('未找到外置数据库'));
      expect(result.note, contains('主库镜像失败'));
      expect(result.note, isNot(contains('PlatformException')));
      expect(result.note, isNot(contains('Bad state')));
    });

    test('外部根目录提供方抛错：绑定不崩、落中文未绑定态', () async {
      final bind = ActressMytvBind(
        externalRoot: () async => throw StateError('通道回空'),
        documentsDir: () async => docsDir,
        storageAccess: copyFailingStorage(),
        isIOS: () => false,
      );
      final result = await bind.ensureBound();
      expect(result.bound, isFalse);
      expect(result.dbPath, '');
      expect(result.note, contains('外部存储不可用'));
      expect(result.note, contains('未找到外置数据库'));
    });
  });
}
