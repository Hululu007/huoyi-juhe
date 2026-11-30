// 女优×分类关联作品页验收（2026-11-30 追加令一③）：
// 本地先行、挂载其次、在线补齐，番号归一去重（同番号只
// 出排在前面的那份），顶栏标总数；带女优时在线段只留
// 模糊关联上的（标题含女优名或番号与已出份同片）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_category_works_page.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/missav_categories.dart';

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [];

  @override
  Future<CatalogPage> catalog(
    String source, {
    int page = 1,
    String query = '',
    String category = '',
    bool force = false,
    Map<String, String> filters = const {},
  }) async => CatalogPage(const [], page: page);

  @override
  Future<CatalogPage> searchAcross(List<String> sources, String query) async =>
      CatalogPage(const []);

  @override
  Future<void> searchAcrossProgressive(
    List<String> sources,
    String query, {
    required void Function(String source, List<Drama> items) onSite,
    bool Function()? shouldStop,
  }) async {}

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => drama.cover;

  @override
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, const []);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async => const PlaybackPlan(url: '');
}

CategoryWorkItem _item(String title, String code, String source) =>
    CategoryWorkItem(title: title, cover: '', code: code, sourceLabel: source);

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('三段合并：本地＞挂载＞在线去重、顶栏标总数', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ActressCategoryWorksPage(
          category: const MissavCategory('chinese-subtitle', '中文字幕'),
          repository: _FakeRepository(),
          store: LocalStore(),
          database: MemoryActressDatabase(),
          localLoader: (category, actress) async => [
            _item('本地作品一 ABC-001', 'ABC-001', '本地库'),
            _item('本地作品二 DEF-002', 'DEF-002', '本地库'),
          ],
          mountedLoader: (category, actress) async => [
            // 与本地同番号（带序号前缀形）：归一后同片，应被去重。
            _item('挂载同片 003ABC-001', '003ABC-001', '挂载库 · 库一'),
            _item('挂载独有 GHI-003', 'GHI-003', '挂载库 · 库一'),
          ],
          onlineLoader: (category, page) async => page == 1
              ? [
                  _item('在线同片 GHI-003', 'GHI-003', 'MissAV'),
                  _item('在线独有 JKL-004', 'JKL-004', 'MissAV'),
                ]
              : const [],
        ),
      ),
    );
    await _until(
      tester,
      () =>
          tester
              .widget<Text>(
                find.byKey(const ValueKey('category-works-total')),
              )
              .data ==
          '共 4 部',
    );
    expect(find.text('本地作品一 ABC-001'), findsOneWidget);
    expect(find.text('本地作品二 DEF-002'), findsOneWidget);
    expect(find.text('挂载独有 GHI-003'), findsOneWidget);
    expect(find.text('在线独有 JKL-004'), findsOneWidget);
    expect(find.text('挂载同片 003ABC-001'), findsNothing);
    expect(find.text('在线同片 GHI-003'), findsNothing);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('category-works-total')))
          .data,
      '共 4 部',
    );
  });

  testWidgets('带女优：在线段只留模糊关联上的', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ActressCategoryWorksPage(
          category: const MissavCategory('chinese-subtitle', '中文字幕'),
          actressName: '波多野结衣',
          repository: _FakeRepository(),
          store: LocalStore(),
          database: MemoryActressDatabase(),
          localLoader: (category, actress) async => [
            _item('波多野结衣 本地作品 ABC-001', 'ABC-001', '本地库'),
          ],
          mountedLoader: (category, actress) async => const [],
          onlineLoader: (category, page) async => page == 1
              ? [
                  _item('波多野结衣 在线作品 XYZ-009', 'XYZ-009', 'MissAV'),
                  _item('别人的作品 QWE-100', 'QWE-100', 'MissAV'),
                ]
              : const [],
        ),
      ),
    );
    await _until(
      tester,
      () =>
          tester
              .widget<Text>(
                find.byKey(const ValueKey('category-works-total')),
              )
              .data ==
          '共 2 部',
    );
    expect(find.textContaining('波多野结衣 在线作品'), findsOneWidget);
    expect(find.textContaining('别人的作品'), findsNothing);
    expect(find.textContaining('波多野结衣 · 中文字幕'), findsOneWidget);
  });
}
