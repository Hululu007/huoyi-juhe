// 演员库原生页 MissAV 分类框架（2026-11-29 搬入）部件测试：
// - 二级行是 MissAV 框架（34 项），默认选中「新作上市」
//   走时间轴总流（桥 list）；
// - 点厂牌分类（GANA）→ 列表全换成本地 GANA 作品（桥
//   categoryWorks 按映射 brands 取数），再点 FC2 → 再全换；
// - 点主分类命中的分类（无码流出）→ 本地无码作品；
// - 点映射为空的分类（中文字幕）→ 空态出中文说明（本地
//   没有且在线也没取到），不假装有数据、也不白屏。
// 假库经 ActressLibraryDbFallback 的 opener 注入（照
// actress_library_native_page_test 的模式），不碰真库真网；
// MissAV 在线尾段走 py 桥，测试环境无平台通道、取不到即
// 收尾（页面逻辑如此），本地段断言不受影响。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_library_native_page.dart';

class _FakeDb {
  final tables = {
    'videos',
    'video_play_urls',
    'video_actress',
    'actresses',
    'video_tag',
    'video_ranking',
    'index_categories',
    'video_category',
  };

  Map<String, Object?> _videoRow(String id) => {
    'vodId': id,
    'title': '作品$id',
    'pic': '',
    'play': 'https://v.hersav.me/h/h.m3u8',
    'playAlt': '',
    'date': '2024-01-01',
    'typeName': '成人影片',
    'actress': '演员甲',
  };

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (sql.contains('sqlite_master')) {
      return [
        for (final t in tables) {'name': t},
      ];
    }
    if (sql.contains('FROM video_ranking')) {
      return [_videoRow('rank-001')];
    }
    // categoryFacets：主分类清单（无码）+ 厂牌清单（gana/fc2）。
    if (sql.contains('FROM video_category GROUP BY 1')) {
      return [
        {'name': '无码', 'c': 10},
      ];
    }
    if (sql.contains('AS brand')) {
      return [
        {'brand': 'GANA', 'c': 5},
        {'brand': 'FC2', 'c': 3},
      ];
    }
    if (sql.contains('FROM actresses a')) {
      return [
        {'name': '演员甲', 'avatar': '', 'cnt': 42},
      ];
    }
    if (sql.contains('FROM video_play_urls')) {
      return [
        {'play_url': 'https://v.hersav.me/h/h.m3u8'},
      ];
    }
    if (sql.contains('FROM videos v')) {
      // categoryWorks 厂牌支：args 带 'gana-%' / 'fc2-%'。
      final joined = (args ?? const []).join(' ');
      if (sql.contains('ESCAPE')) {
        if (joined.contains('gana-')) return [_videoRow('gana-001')];
        if (joined.contains('fc2-')) return [_videoRow('fc2-001')];
        return const [];
      }
      // categoryWorks 主分类支：video_category 子查询、arg=无码。
      if (sql.contains('video_category')) {
        if (joined.contains('无码')) return [_videoRow('wuma-001')];
        return const [];
      }
      if (sql.contains('WHERE v.vod_id = ?')) {
        final id = args?.first?.toString() ?? '';
        return [_videoRow(id)];
      }
      // list（latest/rank 等总流）。
      return [_videoRow('ssis-001'), _videoRow('mida-002')];
    }
    return const [];
  }
}

class _FakeRepository extends AppRepository {
  @override
  Future<List<CatalogCategory>> categories(
    String source, {
    bool force = false,
  }) async => const [CatalogCategory('all', '全部')];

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
  }) async => const PlaybackPlan(url: 'https://example.test/a.m3u8');
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  late LocalStore store;

  setUp(() {
    store = LocalStore();
  });
  tearDown(() => store.dispose());

  Widget app() {
    final db = _FakeDb();
    return MaterialApp(
      home: ActressLibraryNativePage(
        repository: _FakeRepository(),
        store: store,
        fallback: ActressLibraryDbFallback(
          pathResolver: () async => '/fake/女优库.db',
          opener: (path) async => db.query,
        ),
        onlineFetch: (url, headers) async => '',
      ),
    );
  }

  testWidgets('默认新作上市走总流；点 GANA/FC2 列表全换本地厂牌作品', (tester) async {
    await tester.pumpWidget(app());
    await _settle(tester);
    // 默认（release 时间轴）：总流两部。
    expect(find.byKey(const ValueKey('native-work-ssis-001')), findsOneWidget);
    expect(find.byKey(const ValueKey('native-work-mida-002')), findsOneWidget);
    // 点 GANA：只剩本地 GANA 作品，总流两部消失。
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('native-missav-gana')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('native-missav-row')),
        matching: find.byType(Scrollable),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('native-missav-gana')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('native-work-gana-001')), findsOneWidget);
    expect(find.byKey(const ValueKey('native-work-ssis-001')), findsNothing);
    expect(find.byKey(const ValueKey('native-work-mida-002')), findsNothing);
    // 再点 FC2：再全换。
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('native-missav-fc2')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('native-missav-row')),
        matching: find.byType(Scrollable),
      ),
    );
    await _settle(tester);
    await tester.tap(find.byKey(const ValueKey('native-missav-fc2')));
    await _settle(tester);
    expect(find.byKey(const ValueKey('native-work-fc2-001')), findsOneWidget);
    expect(find.byKey(const ValueKey('native-work-gana-001')), findsNothing);
  });

  testWidgets('点无码流出出本地无码作品；点中文字幕（映射空）出中文空态说明', (tester) async {
    await tester.pumpWidget(app());
    await _settle(tester);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('native-missav-uncensored-leak')),
      200,
      scrollable: find.descendant(
        of: find.byKey(const ValueKey('native-missav-row')),
        matching: find.byType(Scrollable),
      ),
    );
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('native-missav-uncensored-leak')),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('native-work-wuma-001')), findsOneWidget);
    expect(find.byKey(const ValueKey('native-work-ssis-001')), findsNothing);
    // 中文字幕是框架第 0 项：行可能已被前面的滚动带走，
    // scrollUntilVisible 只按轴向单向拖、回不到第 0 项，
    // 手动反向拖回行首（已在行首时胶囊本就在树里、循环
    // 不执行）。
    for (
      var i = 0;
      i < 12 &&
          find
              .byKey(const ValueKey('native-missav-chinese-subtitle'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.drag(
        find.byKey(const ValueKey('native-missav-row')),
        const Offset(300, 0),
      );
      await _settle(tester);
    }
    await _settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('native-missav-chinese-subtitle')),
    );
    await _settle(tester);
    expect(find.byKey(const ValueKey('native-work-wuma-001')), findsNothing);
    // 空态两文案之一（本地没有且在线也没取到）。
    expect(find.textContaining('本地库里没有「中文字幕」的作品'), findsOneWidget);
  });
}
