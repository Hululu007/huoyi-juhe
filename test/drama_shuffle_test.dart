import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/drama_channel_preferences.dart';
import 'package:fqapp/services/home_feed_cache.dart';
import 'package:fqapp/services/swipe_guide_store.dart';


MediaItem _item(String id) => MediaItem(
  id: id,
  title: '剧 $id',
  cover: '',
  author: '演员',
  badge: '',
  ep: '',
  kind: 'video',
);

const _pageOne = [
  'v0',
  'v1',
  'v2',
  'v3',
  'v4',
  'v5',
  'v6',
  'v7',
  'v8',
  'v9',
];
const _pageTwo = [
  'v10',
  'v11',
  'v12',
  'v13',
  'v14',
  'v15',
  'v16',
  'v17',
  'v18',
  'v19',
];

/// 服务端原序两页：offset 0 → v0..v9（还有下一页），offset 10 → v10..v19。
HomepageLoader _pagedLoader() =>
    ({int tabType = 2, int offset = 0, String? sessionId}) async {
      if (offset == 0) {
        return HomepagePage(
          items: [for (final id in _pageOne) _item(id)],
          nextOffset: 10,
          sessionId: 's1',
        );
      }
      return HomepagePage(
        items: [for (final id in _pageTwo) _item(id)],
        nextOffset: null,
        sessionId: 's1',
      );
    };

/// 种子队列：每次 load 取下一个（循环）。
int Function() _seedQueue(List<int> seeds) {
  var index = 0;
  return () => seeds[index++ % seeds.length];
}

NotifierProvider<HomeNotifier, HomeState> _provider({
  bool shuffle = true,
  int Function()? seeds,
  HomeFeedCache? cache,
}) => NotifierProvider<HomeNotifier, HomeState>(
  () => HomeNotifier(
    initialTabIndex: dramaTabIndex,
    usesLocalTabs: true,
    shuffleOnLoad: shuffle,
    shuffleSeedSource: seeds,
    feedCache: cache ?? HomeFeedCache(),
    homepageLoader: _pagedLoader(),
    searchLoader: (query, {int page = 1}) async => const [],
  ),
);

List<String> _ids(HomeState state) => [
  for (final item in state.items) item.id,
];

Future<List<String>> _openOnce(
  NotifierProvider<HomeNotifier, HomeState> provider,
) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  await container.read(provider.notifier).load();
  return _ids(container.read(provider));
}

void main() {
  late Directory hiveDir;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    DramaChannelPreferences.reset();
    // 快照隔离：hiveReady=false 时 HomeFeedCache 读写都是 no-op，
    // 需要真快照的续接用例自己打开。
    HomeFeedCache.hiveReady = false;
    hiveDir = await Directory.systemTemp.createTemp('fqapp-drama-shuffle-');
    Hive.init(hiveDir.path);
    await SwipeGuideStore.instance.init();
    await SwipeGuideStore.instance.markShown();
  });

  tearDown(() async {
    HomeFeedCache.hiveReady = false;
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

  group('短剧区随机显示（notifier 层）', () {
    test('两次打开顺序不同，且都是服务端全集的一个排列', () async {
      final orderA = await _openOnce(_provider(seeds: _seedQueue([101])));
      final orderB = await _openOnce(_provider(seeds: _seedQueue([202])));

      expect(orderA.toSet(), _pageOne.toSet());
      expect(orderB.toSet(), _pageOne.toSet());
      expect(orderA, isNot(orderB), reason: '换种子打开，顺序必须变');
      expect(orderA, isNot(_pageOne), reason: '洗牌后不应还是服务端原序');
    });

    test('同一种子两次打开顺序相同（种子缝确定性）', () async {
      final orderA = await _openOnce(_provider(seeds: _seedQueue([7])));
      final orderB = await _openOnce(_provider(seeds: _seedQueue([7])));
      expect(orderA, orderB);
    });

    test('开关关闭时保持服务端原序（首页口径不受影响）', () async {
      final order = await _openOnce(
        _provider(shuffle: false, seeds: _seedQueue([101])),
      );
      expect(order, _pageOne);
    });

    test('下拉刷新（再次 load）重新洗牌', () async {
      final provider = _provider(seeds: _seedQueue([11, 22]));
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      final first = _ids(container.read(provider));
      await notifier.load(manualRefresh: true);
      final second = _ids(container.read(provider));

      expect(second.toSet(), _pageOne.toSet());
      expect(second, isNot(first), reason: '刷新必须换一副顺序');
    });

    test('同会话翻页不重不漏，已展示前缀不重排', () async {
      final provider = _provider(seeds: _seedQueue([5]));
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      final firstPage = _ids(container.read(provider));
      expect(firstPage.toSet(), _pageOne.toSet());

      await notifier.loadMore();
      final all = _ids(container.read(provider));
      expect(all.length, 20);
      expect(all.toSet().length, 20, reason: '翻页不得重复');
      expect(all.toSet(), {..._pageOne, ..._pageTwo}, reason: '翻页不得漏');
      expect(
        all.sublist(0, 10),
        firstPage,
        reason: '已展示的第一页顺序在追加后必须原样保留',
      );
    });

    test('快照续接：续接卡留首位，其余每次打开重新洗', () async {
      HomeFeedCache.hiveReady = true;
      final cache = HomeFeedCache();
      // 上一会话的落地快照：顺序是上一轮洗出来的（这里用逆序模拟），
      // 续接点是它的第一张。
      final previous = _pageOne.reversed.toList();
      await cache.save(
        dramaTabIndex,
        [for (final id in previous) _item(id)],
        hasMore: true,
        lastVid: previous.first,
      );

      final provider = _provider(seeds: _seedQueue([31, 97]), cache: cache);
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(provider.notifier);

      await notifier.load();
      final openA = _ids(container.read(provider));
      expect(openA.first, previous.first, reason: '续接卡必须留在首位不翻面');
      expect(openA.toSet(), _pageOne.toSet());
      expect(openA, isNot(previous), reason: '续接之外的部分必须重新洗');

      // 等本轮快照落盘后再「下一次打开」：续接卡仍是同一张，尾巴再换。
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await notifier.load();
      final openB = _ids(container.read(provider));
      expect(openB.first, previous.first);
      expect(openB.toSet(), _pageOne.toSet());
      expect(openB, isNot(openA), reason: '每次打开尾巴顺序都要变');
    });
  });
}
