import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_manager.dart';

/// 段4 换核全程＋坏芯回滚演练（日记账状态机层）：
/// CoreLibraryManager 的导入文件要在落盘前过格式/架构/FRB 契约关，
/// 启用靠日记账（core_library.json）在下个进程的 prepareForStartup
/// 选核；上次启动留 attempting=true = 健康检查没过完，启动链先把
/// 导入核删掉退回内置（坏芯回滚），并留 recoveryNotice 一次性提示。
///
/// 本组用真实文件＋真实日记账逐场景演：装芯（导入门）→切换
/// （selected 落账）→重启生效（新实例 prepare 选中导入核）→健康
/// 提交（attempting 落账清除、再启仍用导入核）→回滚（attempting
/// 遗留/显式 rollBack →退内置＋文件清）→换回内置常显路。
void main() {
  late Directory support;
  late Directory backend;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('seg4_swap');
    backend = Directory('${support.path}/backend');
    await backend.create(recursive: true);
  });

  tearDown(() async {
    if (await support.exists()) await support.delete(recursive: true);
  });

  CoreLibraryManager newManager() =>
      CoreLibraryManager(supportDirectory: () async => support);

  Future<void> writeJournal(Map<String, dynamic> journal) async {
    await File(
      '${backend.path}/core_library.json',
    ).writeAsString(jsonEncode(journal));
  }

  Future<Map<String, dynamic>> readJournal() async {
    final text = await File(
      '${backend.path}/core_library.json',
    ).readAsString();
    return jsonDecode(text) as Map<String, dynamic>;
  }

  Future<File> stageImported(String name) async {
    final file = File('${backend.path}/$name');
    await file.writeAsBytes(const [1, 2, 3, 4]);
    return file;
  }

  test('坏芯回滚：上次启动健康检查没过（attempting 遗留）→启动先退内置＋删文件＋留提示', () async {
    final staged = await stageImported('core-import-bad.so');
    await writeJournal({
      'selected': true,
      'attempting': true,
      'importedFile': 'core-import-bad.so',
    });
    final manager = newManager();
    await manager.prepareForStartup();
    expect(manager.startupUsesImportedCore, isFalse);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(manager.currentState.recoveryNotice, isTrue);
    expect(await staged.exists(), isFalse);
    final journal = await readJournal();
    expect(journal['selected'], isFalse);
    expect(journal['attempting'], isFalse);
  });

  test('换核全程：选中→重启生效→健康提交→再启仍用导入核', () async {
    await stageImported('core-import-good.so');
    await writeJournal({
      'selected': true,
      'attempting': false,
      'importedFile': 'core-import-good.so',
    });
    // 第一次启动（＝换核后的重启）：导入核被选中启用，并把日记账
    // 置 attempting，等健康检查收口。
    final first = newManager();
    await first.prepareForStartup();
    expect(first.startupUsesImportedCore, isTrue);
    expect(first.currentState.source, CoreLibrarySource.imported);
    expect(first.currentState.activeSource, CoreLibrarySource.imported);
    expect((await readJournal())['attempting'], isTrue);
    // 健康检查通过 → 提交。
    await first.markStartupHealthy();
    expect((await readJournal())['attempting'], isFalse);
    // 第二次启动：账已收口，仍用导入核、不回滚。
    final second = newManager();
    await second.prepareForStartup();
    expect(second.startupUsesImportedCore, isTrue);
    expect(second.currentState.recoveryNotice, isFalse);
  });

  test('运行时回滚：rollBackImportedCore 退内置、删文件、留一次性提示', () async {
    final staged = await stageImported('core-import-roll.so');
    await writeJournal({
      'selected': true,
      'attempting': false,
      'importedFile': 'core-import-roll.so',
    });
    final manager = newManager();
    await manager.prepareForStartup();
    expect(manager.startupUsesImportedCore, isTrue);
    await manager.rollBackImportedCore();
    expect(manager.startupUsesImportedCore, isFalse);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(await staged.exists(), isFalse);
    expect(await manager.takeRecoveryNotice(), isTrue);
    expect(await manager.takeRecoveryNotice(), isFalse);
  });

  test('换回内置：restoreBundledCore 后下个进程用内置核', () async {
    final staged = await stageImported('core-import-back.so');
    await writeJournal({
      'selected': true,
      'attempting': false,
      'importedFile': 'core-import-back.so',
    });
    final manager = newManager();
    await manager.refreshState();
    expect(manager.currentState.source, CoreLibrarySource.imported);
    await manager.restoreBundledCore();
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(await staged.exists(), isFalse);
    final next = newManager();
    await next.prepareForStartup();
    expect(next.startupUsesImportedCore, isFalse);
    expect(next.currentState.source, CoreLibrarySource.bundled);
  });

  test('坏芯导入门：非核心文件在导入链第一关被拒、不落盘不改账', () async {
    final junk = File('${support.path}/junk.so');
    await junk.writeAsString('this is not an ELF core at all');
    final manager = newManager();
    await expectLater(
      manager.importCoreFile(XFile(junk.path)),
      throwsA(isA<CoreLibraryImportException>()),
    );
    final leftovers = await backend
        .list()
        .where((entity) => entity.path.contains('core-import-'))
        .toList();
    expect(leftovers, isEmpty);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
  });

  test('已选核文件丢失：启动自动收口退内置并留提示，不硬启坏账', () async {
    await writeJournal({
      'selected': true,
      'attempting': false,
      'importedFile': 'core-import-gone.so',
    });
    final manager = newManager();
    await manager.prepareForStartup();
    expect(manager.startupUsesImportedCore, isFalse);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(manager.currentState.recoveryNotice, isTrue);
  });
}
