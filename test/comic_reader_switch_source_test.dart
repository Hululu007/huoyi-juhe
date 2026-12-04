import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/comic_reader_page.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/widgets/comic/comic_chrome_button.dart';

import 'support/fakes.dart';

/// 补项：漫画阅读器页内换源钮（主聊 2026-12-03 13:50 裁决「补」）。
/// F2 换开原生 ComicReaderPage 后页内换源钮曾丢失；本测试钉住注入点——
/// 未传回调不挂钮，传了回调挂钮且点按把当前章序号传回（与 ReaderPage
/// 同款 onSwitchSource 口径）。只写未跑：本机无 Dart SDK，待 CI。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'reader_page_mode': 'scroll'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    directory = await Directory.systemTemp.createTemp(
      'fqapp-comic-switch-source-',
    );
    Hive.init(directory.path);
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
  });

  tearDown(() async {
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpComicReader(
    WidgetTester tester, {
    void Function(int index)? onSwitchSource,
    int startIndex = 0,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ComicReaderPage(
          bookId: 'comic-switch-source',
          title: '漫画换源测试书',
          chapters: _chapters,
          startIndex: startIndex,
          readerStore: MemoryReaderStore(),
          chapterLoader: (chapter) async => const [
            ComicImage(url: 'memory://page-1'),
          ],
          imageProviderFactory: (_) => MemoryImage(_transparentPng),
          onSwitchSource: onSwitchSource,
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pump();
  }

  testWidgets('未传 onSwitchSource 时顶栏不挂换源钮', (tester) async {
    await pumpComicReader(tester);
    expect(
      find.byKey(const Key('comic_reader_switch_source_button')),
      findsNothing,
    );
  });

  testWidgets('传了 onSwitchSource 时点换源钮回传当前章序号', (tester) async {
    var receivedIndex = -1;
    await pumpComicReader(
      tester,
      startIndex: 1,
      onSwitchSource: (index) => receivedIndex = index,
    );

    final button = find.byKey(
      const Key('comic_reader_switch_source_button'),
    );
    expect(button, findsOneWidget);
    expect(tester.widget<ComicChromeButton>(button).tooltip, '换源');

    await tester.tap(button);
    expect(receivedIndex, 1);
  });
}

final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章', volumeName: '正文'),
];

/// 1×1 透明 PNG：漫画占位图不必真的联网。
final _transparentPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/'
  'q842iQAAAABJRU5ErkJggg==',
);
