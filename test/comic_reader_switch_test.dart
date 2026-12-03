import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/chapter_media.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/comic_reader_page.dart';
import 'package:fqapp/services/chapter_cache_store.dart';
import 'package:fqapp/services/library_store.dart';

// 漫画阅读器换源钮（2026-12-03 主聊裁决「补」）：ComicReaderPage 顶栏
// 应在传入 onSwitchSource 时出现「换源」钮、点后回调当前章节下标；不传
// 时不显示，与站源链 PicsViewerPage 同款。

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ui.Image image;

  setUpAll(() async {
    image = await createTestImage(width: 100, height: 200, cache: false);
  });
  tearDownAll(() {
    image.dispose();
  });
  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  final chapters = <Chapter>[
    Chapter(itemId: 'chapter-1', title: '第一章', volumeName: ''),
    Chapter(itemId: 'chapter-2', title: '第二章', volumeName: ''),
  ];

  List<ComicImage> loader(Chapter chapter) => [
    ComicImage(
      url: 'https://images.test/${chapter.itemId}/0.png',
      width: 100,
      height: 200,
    ),
  ];

  ImageProvider<Object> provider(ComicImage comic) =>
      _TestImageProvider(Future.value(image));

  Widget app({void Function(int index)? onSwitchSource, int startIndex = 0}) =>
      MaterialApp(
        home: ComicReaderPage(
          bookId: 'comic-test',
          title: '漫画',
          chapters: chapters,
          startIndex: startIndex,
          readerStore: _FakeStore(),
          chapterLoader: (chapter) async => loader(chapter),
          imageProviderFactory: provider,
          // 假缓存：_rememberCatalogue 不走真实 ChapterCacheStore，免得
          // 拉起加密盒的 10 秒定时器、测试收尾报 Timer pending。
          cache: _FakeCache(),
          onSwitchSource: onSwitchSource,
        ),
      );

  testWidgets('换源钮出现且点按回调当前章节下标', (tester) async {
    var calledWith = -1;
    await tester.pumpWidget(
      app(startIndex: 1, onSwitchSource: (index) => calledWith = index),
    );
    await tester.pumpAndSettle();
    expect(find.byTooltip('换源'), findsOneWidget);
    await tester.tap(find.byTooltip('换源'));
    await tester.pump();
    expect(calledWith, 1);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });

  testWidgets('不传回调时不显示换源钮', (tester) async {
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.byTooltip('换源'), findsNothing);
    expect(tester.takeException(), isNull);
    await _leave(tester);
  });
}

// 页内 500ms 防抖存进度定时器：先放行它跑完再离页，否则测试收尾会报
// 「Timer is still pending」（与 comic_reader_page_test.dart 的 _leave 同款）。
Future<void> _leave(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 1));
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump();
}

class _TestImageProvider extends ImageProvider<_TestImageProvider> {
  final Future<ui.Image> future;
  _TestImageProvider(this.future);

  @override
  Future<_TestImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    _TestImageProvider key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(
    future.then((image) => ImageInfo(image: image.clone())),
  );
}

class _FakeCache implements ChapterCache {
  @override
  Future<String?> read({required String bookId, required String chapterId}) async => null;

  @override
  Future<void> write({
    required String bookId,
    required String chapterId,
    required String title,
    required String text,
    bool pinned = false,
  }) async {}

  @override
  Future<void> saveBook(CachedBook book) async {}

  @override
  Future<Set<String>> cachedChapterIds(String bookId) async => {};

  @override
  Future<CachedBook?> cachedBook(String bookId) async => null;

  @override
  Future<CachedBook?> savedCatalogue(String bookId) async => null;

  @override
  int get chapterCapacity => 0;
}

class _FakeStore implements ReaderStore {
  final records = <String, Map<String, dynamic>>{};

  @override
  Future<Map<String, dynamic>?> historyEntry(String id) async =>
      records[id] == null ? null : Map.of(records[id]!);

  @override
  Future<void> addHistory(Map<String, dynamic> entry) async {
    records[entry['id'] as String] = Map.of(entry);
  }

  @override
  Future<void> updateProgress(
    String id,
    int episode,
    double progress, {
    String? chapterId,
    double? position,
    double? maxScroll,
  }) async {
    final entry = records[id];
    if (entry != null) {
      records[id] = {
        ...entry,
        'episode': episode,
        'chapterId': chapterId,
        'position': position,
        'maxScroll': maxScroll,
      };
    }
  }

  @override
  Future<void> accumulateReadTime(
    String bookId,
    String kind,
    double seconds, {
    DateTime? at,
  }) async {}

  @override
  Future<Set<String>> watchedEpisodeIds(String id) async => {};

  @override
  Future<void> markEpisodeWatched(
    String id,
    Iterable<String> episodeIds,
  ) async {}

  @override
  Future<void> forgetWatchedEpisodes(String id) async {}
}
