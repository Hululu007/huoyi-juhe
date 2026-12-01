// 演员库页页首标题行删除钉住（2026-12-01 用户令）：
// 页首那一整行——「女优库.db」库名标题＋「在线 + 本地」
// 徽标＋右侧刷新钮——整行删净，搜索框直接居首、不留空带。
// 假影视库服务的 displayPath 故意给 '女优库.db'：旧版式下
// 标题就会显示这个串，删行后全页必须搜不到它。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_film_library.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';
import 'package:fqapp/actress/actress_nvku_page.dart';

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

class _FakeFilmService extends FilmLibraryService {
  _FakeFilmService({required super.database});

  @override
  Future<FilmLibraryOpenResult> open() async {
    return const FilmLibraryOpenResult(
      dbPath: '/fake/女优库.db',
      displayPath: '女优库.db',
      strict: true,
      total: 0,
      schema: GenericDbSchema(tables: [], fingerprint: 'test'),
      domain: '',
    );
  }

  @override
  Future<({String key, List<(String, int)> values})> tags() async =>
      (key: '', values: const <(String, int)>[]);

  @override
  Future<List<(String, int)>> typeFolders({
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) async => const [];

  @override
  Future<Map<String, String>> typeFolderCovers({
    required List<String> typeNames,
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) async => const {};

  @override
  Future<List<FilmLibraryEntry>> listFilms({
    String category = '',
    String site = '',
    String actress = '',
    String query = '',
    String typeName = '',
    String videoTag = '',
    String genericTagKey = '',
    int offset = 0,
    int limit = 60,
  }) async => const [];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    NvkuEntryCache.clearForTest();
    NvkuEntryCache.directoryResolver = null;
  });

  testWidgets('页首无标题行：搜索框居首、无徽标无刷新钮、不留空带', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: ActressNvkuPage(
          repository: _FakeRepository(),
          store: LocalStore(),
          filmService: _FakeFilmService(database: MemoryActressDatabase()),
        ),
      ),
    );
    // 定步推进：让开库（displayPath='女优库.db'）等异步链跑完——
    // 旧版式此时标题已经挂上，删行断言才有意义。
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }

    // 标题与徽标整行不在了。
    expect(find.text('女优库.db'), findsNothing);
    expect(find.text('在线 + 本地'), findsNothing);
    // 刷新钮（页首那颗）不在了：tooltip 与图标都搜不到。
    expect(find.byTooltip('刷新'), findsNothing);
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);

    // 搜索框与设置齿轮仍在。
    final search = find.byKey(const ValueKey('nvku-search'));
    expect(search, findsOneWidget);
    expect(find.byKey(const ValueKey('nvku-manage-open')), findsOneWidget);

    // 搜索框居首、不留空带：顶边只剩顶栏容器 8dp 上边距
    // （旧版式带标题行时约 ≥52dp）。
    final top = tester.getTopLeft(search).dy;
    expect(top, lessThan(24));

    // 其余结构不动：入口行还在。
    expect(find.text('排行榜'), findsWidgets);

    // 卸掉页面，排掉页内异步/定时器残留。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pump(const Duration(seconds: 1));
  });
}
