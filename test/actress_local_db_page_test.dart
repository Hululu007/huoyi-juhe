// 本地数据库页（2026-12-03 用户令）验收：
// 1. 空态：还没挂载库时给引导，不显空列表。
// 2. 主库卡：显文件名与大小，路径完整可读；未激活给中文引导。
// 3. 挂载库：全部列出（名字/大小/挂载时间/路径），点名字进库页，
//    「取消挂载」真的从登记里去掉。
// 4. 添加挂载库：选中 .db 就登记上并出现在列表里，选别的格式不登记。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_local_db_page.dart';
import 'package:fqapp/actress/mounted_library.dart';
import 'package:path/path.dart' as path;

import 'actress_fixtures.dart';

void main() {
  late Directory tmp;
  late LocalStore localStore;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('local_db_page_test');
    localStore = LocalStore();
  });

  tearDown(() async {
    localStore.dispose();
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  MountedLibraryStore mountStoreIn(Directory dir) =>
      MountedLibraryStore(directoryResolver: () async => dir);

  Future<File> writeDb(String name, {int bytes = 2 * 1024 * 1024}) async {
    final file = File(path.join(tmp.path, name));
    await file.writeAsBytes(List<int>.filled(bytes, 7));
    return file;
  }

  Widget wrap(Widget child) => MaterialApp(home: child);

  testWidgets('空态：没挂载库时给引导文案', (tester) async {
    final store = mountStoreIn(Directory(path.join(tmp.path, 'reg')));
    await tester.pumpWidget(
      wrap(
        ActressLocalDbPage(
          repository: FixtureRepository(),
          store: localStore,
          mountStore: store,
          effectivePath: () async => '',
          openManagePage: () => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('local-db-mount-empty')), findsOneWidget);
    expect(find.text('本地数据库'), findsOneWidget);
    // 未激活主库给中文引导（不是空白）。
    expect(find.textContaining('还没激活女优库'), findsOneWidget);
  });

  testWidgets('主库卡显文件名与大小', (tester) async {
    final main = await writeDb('女优库.db', bytes: 4 * 1024 * 1024);
    final store = mountStoreIn(Directory(path.join(tmp.path, 'reg')));
    await tester.pumpWidget(
      wrap(
        ActressLocalDbPage(
          repository: FixtureRepository(),
          store: localStore,
          mountStore: store,
          effectivePath: () async => main.path,
          mainLibrarySize: (p) async => 4 * 1024 * 1024,
          openManagePage: () => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('女优库.db（4 MB）'), findsOneWidget);
    expect(find.textContaining(main.path), findsOneWidget);
    expect(find.byKey(const ValueKey('local-db-manage')), findsOneWidget);
  });

  testWidgets('挂载库全部列出，能取消挂载', (tester) async {
    final store = mountStoreIn(Directory(path.join(tmp.path, 'reg')));
    final a = await writeDb('一号库.db', bytes: 1024 * 1024);
    final b = await writeDb('二号库.db', bytes: 3 * 1024 * 1024);
    await store.mount(a.path);
    await store.mount(b.path);

    await tester.pumpWidget(
      wrap(
        ActressLocalDbPage(
          repository: FixtureRepository(),
          store: localStore,
          mountStore: store,
          effectivePath: () async => '',
          openManagePage: () => const SizedBox.shrink(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('一号库.db'), findsOneWidget);
    expect(find.text('二号库.db'), findsOneWidget);
    expect(find.textContaining('挂载于'), findsNWidgets(2));

    await tester.tap(find.byKey(ValueKey('local-db-unmount-${a.path}')));
    await tester.pumpAndSettle();

    expect(find.text('一号库.db'), findsNothing);
    expect(find.text('二号库.db'), findsOneWidget);
    final left = await store.load();
    expect(left.map((e) => e.name), ['二号库.db']);
  });

  testWidgets('添加挂载库：选 .db 就登记，选别的格式不登记', (tester) async {
    final store = mountStoreIn(Directory(path.join(tmp.path, 'reg')));
    final picked = await writeDb('新挂载.db', bytes: 1024 * 1024);
    var pickCalls = 0;

    await tester.pumpWidget(
      wrap(
        ActressLocalDbPage(
          repository: FixtureRepository(),
          store: localStore,
          mountStore: store,
          effectivePath: () async => '',
          openManagePage: () => const SizedBox.shrink(),
          mountFilePicker: () async {
            pickCalls++;
            return pickCalls == 1 ? picked.path : '${picked.path}.txt';
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('local-db-mount-add')));
    await tester.pumpAndSettle();

    expect(find.text('新挂载.db'), findsOneWidget);
    expect((await store.load()).single.path, picked.path);

    // 第二次选到非 .db：不登记、给中文提示。
    await tester.tap(find.byKey(const ValueKey('local-db-mount-add')));
    await tester.pumpAndSettle();
    expect((await store.load()).length, 1);
    expect(find.textContaining('挂载只认 .db'), findsOneWidget);
  });
}
