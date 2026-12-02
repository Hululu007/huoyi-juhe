import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/pages/site_browse_page.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/widgets/home/drama_site_grid.dart';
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

/// 帝皇文件夹下钻的假客户端：分类 id 是帝皇 folderCard 的
/// subfolder@@ 过滤串，目录里回的是作品卡（备注＝时长，与帝皇
/// movieItems 的真实形态一致）；detail 同样一调即抛错。
class _GetavFolderClient implements DramaSiteContentClient {
  static const folderId =
      'subfolder@@star@@popular@@sortBy=popular@@subtitles=@@resolution=@@name=SONE';
  final List<String> catalogCalls = [];
  int detailCalls = 0;

  @override
  Future<List<DramaSiteCategory>> categories() async {
    return [DramaSiteCategory('series', '番号系列')];
  }

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async {
    catalogCalls.add('$categoryId@$page');
    if (categoryId != folderId) {
      return const DramaSiteCatalogPage(items: [], hasMore: false);
    }
    return const DramaSiteCatalogPage(
      items: [
        DramaSiteItem(id: 'm-1', title: '作品壹', cover: '', remark: '150分钟'),
        DramaSiteItem(id: 'm-2', title: '作品贰', cover: '', remark: '98分钟'),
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

  testWidgets('帝皇文件夹下钻页：subfolder 串出作品卡，呈现是演员库作品式', (tester) async {
    final client = _GetavFolderClient();
    await tester.pumpWidget(
      MaterialApp(
        home: SiteFolderPage(
          siteId: 'test_getav',
          folderId: _GetavFolderClient.folderId,
          title: 'SONE (831部)',
          client: client,
        ),
      ),
    );
    await pumpUntilText(tester, '作品壹');
    expect(find.text('作品贰'), findsOneWidget);
    // 页标题是文件夹条目名原样，含蜘蛛拼的「(831部)」。
    expect(find.text('SONE (831部)'), findsOneWidget);
    expect(client.catalogCalls, contains('${_GetavFolderClient.folderId}@1'));
    expect(client.detailCalls, 0);
    // 呈现对齐演员库作品网格：作品卡是下钻页专用卡（3:4 封面式），
    // 不是站点网格的 HomeMediaCard；网格度量三列、横距 10、纵距 14。
    expect(find.byType(SiteFolderWorkCard), findsNWidgets(2));
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
    final delegate =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);
    expect(delegate.crossAxisSpacing, 10);
    expect(delegate.mainAxisSpacing, 14);
    // 备注（帝皇作品的时长）落在卡上，不丢。
    expect(find.text('150分钟'), findsWidgets);
  });
}
