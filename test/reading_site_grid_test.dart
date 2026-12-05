import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/zone_source_gate.dart';
import 'package:fqapp/widgets/home/reading_site_grid.dart';

/// 阅读区单源目录网格测试（2026-12-02，漫画区同日续补）：钉住
/// 「切换后消费端用新源」——选了哪个源，目录就从哪个源的客户端
/// 按当前分类取，翻页接着同源同分类往下取；换源 / 换分类
/// （siteId / categoryId 变）重新从第一页取。不点卡（点卡走站内
/// 详情链路，归详情页测试管），本文件只验取数与渲染。
class _FakeReadingClient implements DramaSiteContentClient {
  _FakeReadingClient(this.pages);

  /// (分类, 页) → 该页条目（标题即 id，方便断言）。
  final Map<(String, int), List<String>> pages;
  final List<(String, int)> catalogCalls = [];

  @override
  Future<List<DramaSiteCategory>> categories() async => const [
    DramaSiteCategory('all', '全部'),
    DramaSiteCategory('xuanhuan', '玄幻'),
  ];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    catalogCalls.add((categoryId, page));
    final titles = pages[(categoryId, page)] ?? const <String>[];
    return DramaSiteCatalogPage(
      items: [
        for (final title in titles)
          DramaSiteItem(id: title, title: title, cover: ''),
      ],
      hasMore: pages.containsKey((categoryId, page + 1)),
    );
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) =>
      throw UnimplementedError('本测试不点卡');

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) =>
      throw UnimplementedError('本测试不点卡');

  @override
  Future<List<DramaSiteItem>> search(String query) async => const [];
}

Widget _host(ReadingSiteGrid grid) {
  return MaterialApp(
    home: Scaffold(
      body: CustomScrollView(slivers: [grid]),
    ),
  );
}

void main() {
  testWidgets('按所选源 + 当前分类取目录并渲染', (tester) async {
    final client = _FakeReadingClient({
      ('xuanhuan', 1): ['斗破苍穹', '凡人修仙传'],
    });
    await tester.pumpWidget(
      _host(
        ReadingSiteGrid(
          siteId: 'yinse',
          zone: ReadingZone.novel,
          categoryId: 'xuanhuan',
          gridWidth: 360,
          client: client,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.catalogCalls, [('xuanhuan', 1)]);
    expect(find.text('斗破苍穹'), findsOneWidget);
    expect(find.text('凡人修仙传'), findsOneWidget);
  });

  testWidgets('加载更多接着同源同分类取下一页并追加', (tester) async {
    final client = _FakeReadingClient({
      ('all', 1): ['第一页书'],
      ('all', 2): ['第二页书'],
    });
    await tester.pumpWidget(
      _host(
        ReadingSiteGrid(
          siteId: 'hsvoice31',
          zone: ReadingZone.audio,
          categoryId: 'all',
          gridWidth: 360,
          client: client,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('第一页书'), findsOneWidget);
    expect(find.text('第二页书'), findsNothing);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(client.catalogCalls, [('all', 1), ('all', 2)]);
    expect(find.text('第一页书'), findsOneWidget);
    expect(find.text('第二页书'), findsOneWidget);
  });

  testWidgets('换分类后从第一页重新取（旧分类结果不残留）', (tester) async {
    final client = _FakeReadingClient({
      ('all', 1): ['全部里的书'],
      ('xuanhuan', 1): ['玄幻里的书'],
    });
    ReadingSiteGrid grid(String categoryId) => ReadingSiteGrid(
      key: ValueKey('grid-$categoryId'),
      siteId: 'aabook',
      zone: ReadingZone.novel,
      categoryId: categoryId,
      gridWidth: 360,
      client: client,
    );
    await tester.pumpWidget(_host(grid('all')));
    await tester.pumpAndSettle();
    expect(find.text('全部里的书'), findsOneWidget);

    await tester.pumpWidget(_host(grid('xuanhuan')));
    await tester.pumpAndSettle();
    expect(client.catalogCalls.last, ('xuanhuan', 1));
    expect(find.text('玄幻里的书'), findsOneWidget);
    expect(find.text('全部里的书'), findsNothing);
  });

  testWidgets('漫画区单源态：按所选漫画源 + 当前分类取目录并渲染', (
    tester,
  ) async {
    final client = _FakeReadingClient({
      ('all', 1): ['一拳超人', '咒术回战'],
      ('all', 2): ['第二页漫画'],
    });
    await tester.pumpWidget(
      _host(
        ReadingSiteGrid(
          siteId: 'kuaikan',
          zone: ReadingZone.comic,
          categoryId: 'all',
          gridWidth: 360,
          client: client,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(client.catalogCalls, [('all', 1)]);
    expect(find.text('一拳超人'), findsOneWidget);
    expect(find.text('咒术回战'), findsOneWidget);

    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();
    expect(client.catalogCalls, [('all', 1), ('all', 2)]);
    expect(find.text('第二页漫画'), findsOneWidget);
  });

  testWidgets('目录为空时给空态，不冒充有内容', (tester) async {
    final client = _FakeReadingClient({});
    await tester.pumpWidget(
      _host(
        ReadingSiteGrid(
          siteId: 'aabook',
          zone: ReadingZone.novel,
          categoryId: 'all',
          gridWidth: 360,
          client: client,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('暂无内容'), findsOneWidget);
  });
}
