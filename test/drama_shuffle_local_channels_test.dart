import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/drama_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/drama_channel_preferences.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/swipe_guide_store.dart';

import 'support/controlled_player.dart';

MediaItem _item(String id) => MediaItem(
  id: id,
  title: '剧 $id',
  cover: '',
  author: '演员',
  badge: '',
  ep: '',
  kind: 'video',
);

HomepageLoader _loader() =>
    ({int tabType = 2, int offset = 0, String? sessionId}) async => HomepagePage(
      items: [_item('$tabType-0'), _item('$tabType-1')],
      nextOffset: null,
      sessionId: null,
    );

void main() {
  late Directory hiveDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DramaChannelPreferences.reset();
    hiveDir = await Directory.systemTemp.createTemp(
      'fqapp-drama-shuffle-local-',
    );
    Hive.init(hiveDir.path);
    await SwipeGuideStore.instance.init();
    await SwipeGuideStore.instance.markShown();
  });

  tearDown(() async {
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await hiveDir.delete(recursive: true);
    } catch (_) {
      // 临时目录清不掉只是噪音。
    }
  });

  testWidgets('最近按时间序、收藏按收藏序，顺序不被短剧洗牌打乱', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('fqapp/native_player'),
      (call) async => null,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('fqapp/native_player'),
        null,
      ),
    );

    await tester.runAsync(() async {
      SharedPreferences.setMockInitialValues({});
      final now = DateTime.now().millisecondsSinceEpoch;
      final history = await Hive.openBox<dynamic>('history');
      // 时间从新到旧：甲（最新）→ 乙 → 丙。
      await history.put('h-a', {
        'id': 'h-a',
        'kind': 'video',
        'title': '最近甲',
        'episode': 0,
        'time': now,
      });
      await history.put('h-b', {
        'id': 'h-b',
        'kind': 'video',
        'title': '最近乙',
        'episode': 0,
        'time': now - 1000,
      });
      await history.put('h-c', {
        'id': 'h-c',
        'kind': 'video',
        'title': '最近丙',
        'episode': 0,
        'time': now - 2000,
      });
      await LibraryStore.instance.init();
      await ShelfStore.instance.init();
      await ShelfStore.instance.clear();
      // 收藏序＝ShelfStore.records() 的 addedAt 倒序（新收藏在前）：
      // 甲 → 乙 → 丙 依次加入，页面应按 丙 → 乙 → 甲 显示。
      // 加入之间留真实间隔，否则三条 addedAt 同毫秒、倒序不稳定。
      for (final title in ['收藏甲', '收藏乙', '收藏丙']) {
        await ShelfStore.instance.add(
          MediaItem(
            id: title,
            title: title,
            cover: '',
            author: '',
            badge: '',
            ep: '',
            kind: 'video',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      await SwipeGuideStore.instance.markShown();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => HomeNotifier(
              homepageLoader: _loader(),
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
          dramaProvider.overrideWith(
            () => HomeNotifier(
              initialTabIndex: dramaTabIndex,
              usesLocalTabs: true,
              // 洗牌开着的前提下验证本地频道：feed 顺序被打乱也不许
              // 波及最近/收藏。
              shuffleOnLoad: true,
              shuffleSeedSource: () => 42,
              homepageLoader: _loader(),
              searchLoader: (query, {int page = 1}) async => const [],
            ),
          ),
        ],
        child: MaterialApp(
          home: DramaPage(
            channelLoader: () async => throw StateError('offline'),
            contentLoader: (itemId, tab) async =>
                throw const ApiException('内联取址不可用'),
            playerFactory: ControlledNativePlayer.new,
            historyStore: ControlledReaderStore(),
          ),
        ),
      ),
    );
    await _flush(tester);

    // 阅读序断言：两列格里先按行（dy）再按列（dx）。
    int readingRank(String title) {
      final center = tester.getCenter(find.text(title));
      return (center.dy * 1000 + center.dx).round();
    }

    bool inReadingOrder(List<String> titles) {
      final ranks = [for (final title in titles) readingRank(title)];
      for (var i = 1; i < ranks.length; i++) {
        if (ranks[i] <= ranks[i - 1]) return false;
      }
      return true;
    }

    await tester.tap(find.text('最近'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byKey(const Key('drama_最近_grid')).evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(const Key('drama_最近_grid')), findsOneWidget);
    expect(
      inReadingOrder(['最近甲', '最近乙', '最近丙']),
      isTrue,
      reason: '最近必须保持时间序，洗牌不得波及',
    );

    // 频道条横向滚动后点「收藏」（与既有收藏用例同一手势）。
    await tester.drag(find.text('推荐'), const Offset(-120, 0));
    await _flush(tester);
    await tester.tap(find.text('收藏'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 300));
      if (find.byKey(const Key('drama_收藏_grid')).evaluate().isNotEmpty) {
        break;
      }
    }
    expect(find.byKey(const Key('drama_收藏_grid')), findsOneWidget);
    expect(
      inReadingOrder(['收藏丙', '收藏乙', '收藏甲']),
      isTrue,
      reason: '收藏必须保持收藏序（addedAt 倒序），洗牌不得波及',
    );
    expect(tester.takeException(), isNull);
  });
}

/// 有界刷新：加载指示器在转时不能 pumpAndSettle。
Future<void> _flush(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
}
