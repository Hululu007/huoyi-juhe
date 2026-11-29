// 启动链顺序对齐测试（2026-11-29，取数链对齐火蚁批）：
// 演员库首页 _boot 改「作品首屏先行」——分类取数人为卡住时，
// 首屏作品不等它、未点按即出列表；启动链随后推进到分类那步
// 且它还卡着；分类放行后胶囊补齐、列表不受影响。
// 修前串行口径（收藏→影视库→分类→作品）下本测必败：分类不
// 回来，作品请求永远发不出。
// 夹具照 actress_nvku_keepalive_test 同款：假仓库 + 假影视库
// 服务 + 内存库，不碰真库、不走网络。
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_film_library.dart';
import 'package:fqapp/actress/actress_generic_db.dart';
import 'package:fqapp/actress/actress_mytv_bind.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';
import 'package:fqapp/actress/actress_nvku_page.dart';
import 'package:fqapp/actress/whos_local_library.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_fixtures.dart';

/// 分类取数人为卡住的仓库：categories 的 Future 由测试手动
/// 放行，模拟真机上蜘蛛取分类慢/卡的那段时间；目录沿用夹具。
class _BlockingCategoriesRepository extends FixtureRepository {
  final categoriesGate = Completer<List<CatalogCategory>>();
  var categoriesCalls = 0;

  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) {
    categoriesCalls++;
    return categoriesGate.future;
  }
}

/// 极简假影视库服务：开库/标签/文件夹都立即回固定值，
/// 本测只关心它不挡作品与分类的相对顺序。
class _FakeFilmService extends FilmLibraryService {
  _FakeFilmService({required super.database});

  @override
  Future<FilmLibraryOpenResult> open() async => const FilmLibraryOpenResult(
    dbPath: '/fake/MYTV/db/女优库.db',
    displayPath: 'MYTV/db/女优库.db',
    strict: true,
    total: 0,
    schema: GenericDbSchema(tables: [], fingerprint: 'test'),
    domain: '',
  );

  @override
  Future<({String key, List<(String, int)> values})> tags() async =>
      (key: 'video_tag.tag_name', values: const <(String, int)>[]);

  @override
  Future<List<(String, int)>> typeFolders({
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) async => const [];
}

/// 真时间沉降：_boot 链里有真异步，FakeAsync 定步 pump 等不到，
/// 在 runAsync 里用真时间轮询到条件成立（照 keepalive 批口径）。
Future<void> _settleReal(
  WidgetTester tester, {
  required bool Function() until,
  int maxRounds = 50,
}) async {
  await tester.runAsync(() async {
    for (var i = 0; i < maxRounds; i++) {
      if (until()) return;
      await Future.delayed(const Duration(milliseconds: 200));
      await tester.pump(const Duration(milliseconds: 100));
    }
  });
}

void main() {
  late LocalStore store;
  late MemoryActressDatabase db;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    NvkuEntryCache.clearForTest();
    store = LocalStore();
    addTearDown(store.dispose);
    db = MemoryActressDatabase();
    await ActressMytvBind.instance.ensureBound();
    // 预热本地库单例（同 keepalive 批 setUp 口径）：分类链后半段
    // 的 ensureLoaded 首次跑是真异步，先在真异步区跑完缓存住。
    await WhosLocalLibrary.shared.ensureLoaded();
  });

  testWidgets('分类取数卡住时首屏不等它：未点按即出列表', (tester) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _BlockingCategoriesRepository();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: ActressNvkuPage(
          repository: repository,
          store: store,
          database: db,
          filmService: _FakeFilmService(database: db),
        ),
      ),
    );
    // 全程没点按任何东西：作品首屏自己加载出来（夹具目录的
    // 第三条标题）。旧串行口径下作品排在分类之后，这一步永远
    // 等不到、会耗尽沉降轮次。
    await _settleReal(
      tester,
      until: () => find.text('第1页短剧').evaluate().isNotEmpty,
    );
    expect(find.text('第1页短剧'), findsOneWidget);
    // 启动链随后推进到分类那步、且它还卡着——列表是在分类
    // 回来之前就出的，不是等分类顺带出的。
    await _settleReal(tester, until: () => repository.categoriesCalls >= 1);
    expect(repository.categoriesCalls, 1);
    expect(repository.categoriesGate.isCompleted, isFalse);
    expect(find.text('第1页短剧'), findsOneWidget);
    // 分类放行后胶囊补齐，列表不受影响。
    repository.categoriesGate.complete(const [
      CatalogCategory('c0', '有码 · 100'),
    ]);
    await _settleReal(
      tester,
      until: () => find.textContaining('有码').evaluate().isNotEmpty,
    );
    expect(find.textContaining('有码'), findsWidgets);
    expect(find.text('第1页短剧'), findsOneWidget);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
