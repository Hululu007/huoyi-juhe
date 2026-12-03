import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/reader_page.dart';

import 'support/fakes.dart';

// 小说阅读器换源钮（2026-12-03 漫画批同病延伸）：官方宇宙 ReaderPage
// 工具栏早有 onSwitchSource 接线（reader_page_build.dart），详情页
// _openChapter 此前未传回调，阅读器内无钮。本批只补详情页传参，入口
// 与行为与漫画批同款：点后回调当前章节下标、走详情页同一换源面；
// 不传时不显示。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    setSingleChapterPrefs({'reader_page_mode': 'scroll'});
    TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
  });

  testWidgets('换源钮出现且点按回调当前章节下标', (tester) async {
    var calledWith = -1;
    await tester.pumpWidget(
      _readerApp(
        startIndex: 1,
        onSwitchSource: (index) => calledWith = index,
      ),
    );
    await tester.pumpAndSettle();
    await _openMenu(tester);
    expect(find.byTooltip('换源'), findsOneWidget);
    await tester.tap(find.byTooltip('换源'));
    await tester.pump();
    expect(calledWith, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不传回调时不显示换源钮', (tester) async {
    await tester.pumpWidget(_readerApp());
    await tester.pumpAndSettle();
    await _openMenu(tester);
    expect(find.byTooltip('换源'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tapAt(
    tester.getCenter(find.byKey(const ValueKey('reader-page-surface'))),
  );
  await tester.pumpAndSettle();
}

Widget _readerApp({
  int startIndex = 0,
  void Function(int index)? onSwitchSource,
}) {
  return MaterialApp(
    home: ReaderPage(
      bookId: 'reader-test',
      title: '测试书籍',
      chapters: _chapters,
      startIndex: startIndex,
      chapterLoader: _shortChapterLoader,
      readerStore: MemoryReaderStore(),
      chapterCache: MemoryChapterCache(),
      onSwitchSource: onSwitchSource,
    ),
  );
}

final _chapters = [
  Chapter(itemId: 'chapter-1', title: '第一章', volumeName: '正文'),
  Chapter(itemId: 'chapter-2', title: '第二章', volumeName: '正文'),
  Chapter(itemId: 'chapter-3', title: '尾声', volumeName: '正文'),
];

Future<String> _shortChapterLoader(Chapter chapter) async =>
    '${chapter.title}\n这是 ${chapter.title} 的正文。';
