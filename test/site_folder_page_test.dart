import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/site_browse_page.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 演员下钻的假客户端：只有以演员条目 id 为分类取目录这一路，
/// 目录里是两部作品卡；detail 一旦被调用就抛错——下钻页若误走
/// 详情链，测试立刻红。
class _ActressFolderClient implements DramaSiteContentClient {
  final List<String> catalogCalls = [];
  int detailCalls = 0;

  @override
  Future<List<DramaSiteCategory>> categories() async {
    return [DramaSiteCategory('act', '演员')];
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    catalogCalls.add('$categoryId@$page');
    if (categoryId != 'actress-folder-id') {
      return const DramaSiteCatalogPage(items: [], hasMore: false);
    }
    return const DramaSiteCatalogPage(
      items: [
        DramaSiteItem(id: 'work-1', title: '作品甲', cover: ''),
        DramaSiteItem(id: 'work-2', title: '作品乙', cover: ''),
      ],
      hasMore: false,
    );
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    detailCalls++;
    throw UnimplementedError('下钻页不许走详情');
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    throw UnimplementedError();
  }

  @override
  Future<List<DramaSiteItem>> search(String query) async => const [];
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<void> pumpUntilText(WidgetTester tester, String text) async {
    for (var i = 0; i < 30; i++) {
      if (find.text(text).evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 100));
    }
    fail('未出现 $text');
  }

  testWidgets('目录下钻页：以条目 id 为分类出作品卡，不走详情', (tester) async {
    final client = _ActressFolderClient();
    await tester.pumpWidget(
      MaterialApp(
        home: SiteFolderPage(
          siteId: 'test_site',
          folderId: 'actress-folder-id',
          title: '波多野結衣',
          client: client,
        ),
      ),
    );
    await pumpUntilText(tester, '作品甲');
    expect(find.text('作品乙'), findsOneWidget);
    // 页标题是演员名。
    expect(find.text('波多野結衣'), findsOneWidget);
    // 取数走的是 catalog(条目 id)，不是 detail。
    expect(client.catalogCalls, contains('actress-folder-id@1'));
    expect(client.detailCalls, 0);
  });
}
