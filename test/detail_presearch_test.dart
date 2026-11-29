// 详情页并行预搜＋预约切线（2026-11-30，Yumilo B 档吸收）新测。
//
// 片库侧（JavdbDetailSections 开预约模式）：
// - 预搜在番号解析命中即起跑、不等打开在线页签，候选先到先显
//   （onProbeFound 到达序 = 完成序，不是行序）；
// - 预搜不抢播：没打开过在线页签时自动播不触发；宿主压住
//   （库线优先）时开页签也不触发；
// - 点候选 = 预约（选中态「已预约」+ 回调），再点取消；本页
//   还没起播过搜线时预约即起播，已起播则只预约不打断；
// - 当前线起播失败时自动播链先切预约行；没预约回落行序竞速。
//
// 演员库侧（ActressWorkDetailPage，线路不上屏）：
// - 系统自动预约预搜落定的最优候选：正在播的线判死时先切
//   预约线（已探明 ready 的跨站线），不干等池序里还在搜的线；
// - 切到的搜线真出画后照旧落线路缓存；全程不露线路行。
//
// 全部注入假件（假 JavDB 取数/脚本探活服务/假仓储/假库/
// 受控播放器/内存线路缓存），不真连网。
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_line_cache.dart';
import 'package:fqapp/actress/actress_online_parse.dart';
import 'package:fqapp/actress/actress_online_sources.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';
import 'package:fqapp/actress/javdb_detail_sections.dart';
import 'package:fqapp/cloud_drive/cloud_providers.dart' show CloudDirectLink;
import 'package:fqapp/cloud_drive/drive_code_play.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

String _envelope(Object? data) => jsonEncode({'success': 1, 'data': data});

/// 等真异步：真时间轮询 + pump，直到条件成立或轮次耗尽。
Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

// ================= 片库侧：共用组件 =================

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
  }) async => const PlaybackPlan(url: 'https://example.test/x.m3u8');
}

DramaDetail _detailFor(String providerId, String label) {
  final drama = Drama(id: '$providerId-1', source: providerId, title: label);
  return DramaDetail(drama, [
    Episode({'id': 'e1', 'title': '正片', 'flag': '正片'}, 1),
    Episode({'id': 'e2', 'title': '正片', 'flag': '正片'}, 2),
  ]);
}

CrossSiteProbeResult _found(
  CrossSiteProvider provider,
  String siteId,
  String label, {
  int lineCount = 2,
}) {
  return CrossSiteProbeResult(
    provider: provider,
    siteId: siteId,
    status: CrossSiteProbeStatus.found,
    versions: [
      CrossSiteVersion(
        label: label,
        detail: _detailFor(provider.id, label),
        lines: [
          for (var i = 0; i < lineCount; i++)
            CrossSiteLine(label: '正片', episodeIndex: i),
        ],
      ),
    ],
  );
}

/// 脚本探活服务：按 provider id 分发（可挂 Completer 门控），
/// 记录探活发起序。
class _ScriptedProbe extends CrossSiteProbeService {
  _ScriptedProbe(this.handlers) : super(repository: _FakeRepository());

  final Map<String, Future<CrossSiteProbeResult> Function()> handlers;
  final probed = <String>[];

  @override
  Future<CrossSiteProbeResult> probeProvider(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) {
    probed.add('${provider.id}:$siteId');
    final handler = handlers[provider.id];
    if (handler != null) return handler();
    return Future.value(
      CrossSiteProbeResult(
        provider: provider,
        siteId: siteId,
        status: CrossSiteProbeStatus.empty,
      ),
    );
  }
}

JavdbApiClient _fakeClient() {
  return JavdbApiClient(
    fetch: (url) async {
      if (url.contains('api/v2/search')) {
        return _envelope({
          'movies': [
            {'id': 'wKm94b', 'number': 'FPRE-249', 'title': 'FPRE-249 样本'},
          ],
        });
      }
      if (url.contains('/reviews')) return _envelope({'reviews': const []});
      if (url.contains('lists/related')) return _envelope({'lists': const []});
      return _envelope(null);
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpSections(
    WidgetTester tester, {
    required _ScriptedProbe probe,
    bool reserveEnabled = false,
    bool autoPlaySuppressed = false,
    Future<bool> Function(CrossSiteVersion, CrossSiteLine)? onAutoPlayLine,
    Future<void> Function(CrossSiteVersion, CrossSiteLine)? onPlayLine,
    void Function(CrossSiteProbeResult)? onProbeFound,
    void Function(CrossSiteVersion?, CrossSiteLine?)? onReserveChanged,
  }) async {
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: JavdbDetailSections(
              code: 'FPRE-249',
              client: _fakeClient(),
              repository: _FakeRepository(),
              probeService: probe,
              reserveEnabled: reserveEnabled,
              autoPlaySuppressed: autoPlaySuppressed,
              onAutoPlayLine: onAutoPlayLine,
              onPlayLine: onPlayLine ?? (_, _) async {},
              onProbeFound: onProbeFound,
              onReserveChanged: onReserveChanged,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openOnlineTab(WidgetTester tester) async {
    await _until(tester, () => find.text('在线播放').evaluate().isNotEmpty);
    await tester.tap(find.text('在线播放'));
    await tester.pump();
  }

  testWidgets('预搜：解析命中即起探活、不等开页签，候选先到先显且不抢播', (tester) async {
    final avdbGate = Completer<CrossSiteProbeResult>();
    late _ScriptedProbe probe;
    probe = _ScriptedProbe({
      'avdb': () => avdbGate.future,
      'javmenu': () async => _found(
        const CrossSiteProvider(
          id: 'javmenu',
          name: 'JavMenu',
          siteIds: ['seed_javmenu'],
          lazy: false,
        ),
        'seed_javmenu',
        'JavMenu版',
      ),
    });
    final foundOrder = <String>[];
    final autoCalls = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      onProbeFound: (result) => foundOrder.add(result.siteId),
      onAutoPlayLine: (version, line) async {
        autoCalls.add(version.label);
        return true;
      },
    );
    // 没打开在线页签，探活已经起跑（预搜），JavMenu 先回先落定。
    await _until(tester, () => foundOrder.contains('seed_javmenu'));
    expect(probe.probed, contains('avdb:seed_avdb'));
    expect(probe.probed, contains('javmenu:seed_javmenu'));
    expect(foundOrder, ['seed_javmenu']);
    // 预搜只备候选：没开页签，自动播不触发。
    expect(autoCalls, isEmpty);
    // AVDB 后回，落定序在后（先到先显，不是整表等齐、不是行序）。
    avdbGate.complete(
      _found(
        const CrossSiteProvider(
          id: 'avdb',
          name: 'AVDB',
          siteIds: ['seed_avdb'],
          lazy: false,
        ),
        'seed_avdb',
        'AVDB版',
      ),
    );
    await _until(tester, () => foundOrder.length >= 2);
    expect(foundOrder, ['seed_javmenu', 'seed_avdb']);
    expect(autoCalls, isEmpty);
  });

  testWidgets('预约：点候选出选中态与回调、预约即起播，再点取消', (tester) async {
    final probe = _ScriptedProbe({
      'avdb': () async => _found(
        const CrossSiteProvider(
          id: 'avdb',
          name: 'AVDB',
          siteIds: ['seed_avdb'],
          lazy: false,
        ),
        'seed_avdb',
        'AVDB版',
      ),
    });
    final reserveCalls = <String>[];
    final played = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      reserveEnabled: true,
      onReserveChanged: (version, line) => reserveCalls.add(
        version == null ? '清' : '${version.label}:${line?.episodeIndex}',
      ),
      onPlayLine: (version, line) async =>
          played.add('${version.label}:${line.episodeIndex}'),
    );
    await openOnlineTab(tester);
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('javdb-line-chip-线路2-1')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('javdb-line-chip-线路2-1')));
    await tester.pump();
    // 选中态明确：已预约标出现；回调带对版本与集；本页还没
    // 起播过搜线 → 预约即起播。
    expect(find.text('已预约'), findsOneWidget);
    expect(reserveCalls, ['AVDB版:1']);
    expect(played, ['AVDB版:1']);
    // 再点同一条 = 取消预约，选中态消、回调清，不重复起播。
    await tester.tap(find.byKey(const ValueKey('javdb-line-chip-线路2-1')));
    await tester.pump();
    expect(find.text('已预约'), findsNothing);
    expect(reserveCalls, ['AVDB版:1', '清']);
    expect(played, ['AVDB版:1']);
  });

  testWidgets('预约：自动播已起播后点候选只预约不打断', (tester) async {
    final probe = _ScriptedProbe({
      'avdb': () async => _found(
        const CrossSiteProvider(
          id: 'avdb',
          name: 'AVDB',
          siteIds: ['seed_avdb'],
          lazy: false,
        ),
        'seed_avdb',
        'AVDB版',
      ),
    });
    final autoCalls = <String>[];
    final played = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      reserveEnabled: true,
      onAutoPlayLine: (version, line) async {
        autoCalls.add('${version.label}:${line.episodeIndex}');
        return true;
      },
      onPlayLine: (version, line) async =>
          played.add('${version.label}:${line.episodeIndex}'),
    );
    await openOnlineTab(tester);
    await _until(tester, () => autoCalls.isNotEmpty);
    expect(autoCalls, ['AVDB版:0']);
    await tester.tap(find.byKey(const ValueKey('javdb-line-chip-线路2-1')));
    await tester.pump();
    expect(find.text('已预约'), findsOneWidget);
    // 已起播：只预约，不再走手点起播打断当前播放。
    expect(played, isEmpty);
  });

  testWidgets('判死切线：自动播首行失败先切预约行，不按行序', (tester) async {
    CrossSiteProvider provider(String id, String name, String siteId) =>
        CrossSiteProvider(id: id, name: name, siteIds: [siteId], lazy: false);
    final probe = _ScriptedProbe({
      'avdb': () async =>
          _found(provider('avdb', 'AVDB', 'seed_avdb'), 'seed_avdb', 'AVDB版', lineCount: 1),
      'javmenu': () async => _found(
        provider('javmenu', 'JavMenu', 'seed_javmenu'),
        'seed_javmenu',
        'JavMenu版',
        lineCount: 1,
      ),
      'memojav': () async => _found(
        provider('memojav', 'MemoJav', 'seed_memojav'),
        'seed_memojav',
        'MemoJav版',
        lineCount: 1,
      ),
    });
    final avdbGate = Completer<bool>();
    final autoCalls = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      reserveEnabled: true,
      onAutoPlayLine: (version, line) {
        autoCalls.add(version.label);
        if (version.label == 'AVDB版') return avdbGate.future;
        return Future.value(true);
      },
    );
    await openOnlineTab(tester);
    // 自动播已咬住 AVDB（在忙未落定），此时点 MemoJav 候选预约。
    await _until(tester, () => autoCalls.isNotEmpty);
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('javdb-provider-memojav')),
        matching: find.byKey(const ValueKey('javdb-line-chip-线路1-0')),
      ),
    );
    await tester.pump();
    expect(find.text('已预约'), findsOneWidget);
    // AVDB 起播失败 → 先切预约的 MemoJav，不按行序试 JavMenu。
    avdbGate.complete(false);
    await _until(tester, () => autoCalls.length >= 2);
    await tester.pump(const Duration(milliseconds: 100));
    expect(autoCalls, ['AVDB版', 'MemoJav版']);
  });

  testWidgets('没预约：自动播首行失败回落行序竞速', (tester) async {
    CrossSiteProvider provider(String id, String name, String siteId) =>
        CrossSiteProvider(id: id, name: name, siteIds: [siteId], lazy: false);
    final probe = _ScriptedProbe({
      'avdb': () async =>
          _found(provider('avdb', 'AVDB', 'seed_avdb'), 'seed_avdb', 'AVDB版', lineCount: 1),
      'javmenu': () async => _found(
        provider('javmenu', 'JavMenu', 'seed_javmenu'),
        'seed_javmenu',
        'JavMenu版',
        lineCount: 1,
      ),
      'memojav': () async => _found(
        provider('memojav', 'MemoJav', 'seed_memojav'),
        'seed_memojav',
        'MemoJav版',
        lineCount: 1,
      ),
    });
    final autoCalls = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      reserveEnabled: true,
      onAutoPlayLine: (version, line) async {
        autoCalls.add(version.label);
        return version.label != 'AVDB版';
      },
    );
    await openOnlineTab(tester);
    await _until(tester, () => autoCalls.length >= 2);
    await tester.pump(const Duration(milliseconds: 100));
    expect(autoCalls, ['AVDB版', 'JavMenu版']);
  });

  testWidgets('库线优先：压住时预搜照跑、接入照常，自动播不开', (tester) async {
    final probe = _ScriptedProbe({
      'avdb': () async => _found(
        const CrossSiteProvider(
          id: 'avdb',
          name: 'AVDB',
          siteIds: ['seed_avdb'],
          lazy: false,
        ),
        'seed_avdb',
        'AVDB版',
      ),
    });
    final adopted = <String>[];
    final autoCalls = <String>[];
    await pumpSections(
      tester,
      probe: probe,
      autoPlaySuppressed: true,
      onProbeFound: (result) => adopted.add(result.siteId),
      onAutoPlayLine: (version, line) async {
        autoCalls.add(version.label);
        return true;
      },
    );
    // 预搜不被压住：探活照跑、探到照常交宿主接入。
    await _until(tester, () => adopted.contains('seed_avdb'));
    expect(probe.probed, contains('avdb:seed_avdb'));
    expect(autoCalls, isEmpty);
    // 打开页签也不顶掉库线优先：自动播仍不开。
    await openOnlineTab(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(autoCalls, isEmpty);
  });

  // ================= 演员库侧：页内自动预约 =================

  group('演员库详情页自动预约', () {
    late LocalStore store;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      store = LocalStore();
    });
    tearDown(() => store.dispose());

    testWidgets('判死先切自动预约的跨站线（不干等还在搜的线），切中出画照旧落缓存，线路不上屏', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(420, 2600);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final repo = _GateRepository();
      final sectionsProbe = _SectionsProbe();
      final phGate = Completer<String>();
      Future<String> fetch(String url, Map<String, String> headers) {
        if (url.contains('pornhub')) return phGate.future;
        return _fakeAv123Fetch(url, headers);
      }

      String? storedCache;
      final lineCache = ActressLineCache(
        read: () async => storedCache,
        write: (value) async => storedCache = value,
      );
      final players = <ControlledNativePlayer>[];
      await tester.pumpWidget(
        MaterialApp(
          home: ActressWorkDetailPage.online(
            source: const Av123ActressSource(),
            card: const OnlineVideoCard(
              pageUrl: 'https://123av.com/cn/v/sigl-020',
              title: 'SIGL-020 在线标题',
              cover: 'https://img.test/p1.jpg',
            ),
            fallback: _fallback(_FakeDb()),
            repository: repo,
            onlineFetch: fetch,
            javdbClient: JavdbApiClient(fetch: _fakeJavdbFetch),
            javdbProbeService: sectionsProbe,
            drivePlayFinder: DriveCodePlayFinder(
              isLoggedIn: () async => false,
              search: (keyword) async => const [],
              directLink: (file) async =>
                  const CloudDirectLink(url: 'https://x.test/none.m3u8'),
            ),
            probeFetch: _probeOk,
            playerFactory: () {
              final player = ControlledNativePlayer();
              players.add(player);
              return player;
            },
            playUrlPrep: (url, headers) async => url,
            lineCache: lineCache,
          ),
        ),
      );
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('work-detail-poster-play'))
            .evaluate()
            .isNotEmpty,
      );
      // 先等预搜落定：详情正文是懒加载列表，JavDB 区先滚进
      // 视野才会建出来起探活；且列表装配期组件会卸下重挂一
      // 次、第一挂的探活结果作废——等第二次探活（重挂后的
      // 组件常驻）经 onProbeFound 把跨站线接入线路池（本页
      // 的自动预约候选就是它），落定再点播放。
      await tester.scrollUntilVisible(
        find.byType(JavdbDetailSections),
        300,
      );
      await _until(tester, () => sectionsProbe.avdbCalls >= 2);
      expect(sectionsProbe.avdbCalls, greaterThanOrEqualTo(2));
      await _until(tester, () => true, rounds: 6);
      // 点海报：竞速起播 123AV（跨站线解址被仓储门控住、本地
      // 按番号反查无命中、PH 还在搜——都不挡 123AV 先播）。
      await tester.tap(find.byKey(const ValueKey('work-detail-poster-play')));
      await _until(
        tester,
        () => players.any(
          (p) => p.calls.contains('create:https://cdn.test/sigl-020.m3u8'),
        ),
      );
      players.last.emitFirstFrame();
      players.last.emitPosition(const Duration(seconds: 2));
      await tester.pump();
      // 放行跨站线解址：探明 ready 的跨站线验活落定，成为
      // 系统自动预约（排在还在搜的 PH 之前）。
      repo.resolveGate.complete();
      await _until(tester, () => true, rounds: 6);
      // 正在播的线判死：先切预约的跨站线，不干等 PH 搜完。
      players.last.errors.add(StateError('stream dead'));
      await _until(
        tester,
        () => players.any(
          (p) => p.calls.contains('create:https://example.test/whos.m3u8'),
        ),
      );
      expect(
        players.any(
          (p) => p.calls.contains('create:https://example.test/whos.m3u8'),
        ),
        isTrue,
      );
      // 线路列表照旧隐藏：标题与线路行都不上屏。
      expect(find.text('播放线路'), findsNothing);
      expect(
        find.byKey(const ValueKey('work-detail-line-dart-123av')),
        findsNothing,
      );
      // 切中的搜线真出画 → 照旧落线路缓存（xsite 来源一份）。
      players.last.emitFirstFrame();
      players.last.emitPosition(const Duration(seconds: 3));
      var cached = const <CachedActressLine>[];
      await tester.runAsync(() async {
        for (var i = 0; i < 20; i++) {
          cached = await lineCache.linesFor('SIGL-020');
          if (cached.any((line) => line.sourceId.startsWith('xsite-'))) {
            break;
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
      });
      expect(
        cached.any(
          (line) =>
              line.sourceId.startsWith('xsite-') &&
              line.url == 'https://example.test/whos.m3u8',
        ),
        isTrue,
      );
      // 收尾放行 PH 搜索，避免挂起的期约留在测试区。
      if (!phGate.isCompleted) phGate.complete('');
      await tester.pump();
    });
  });
}

/// 仓储：resolve 被门控（跨站线解址的时序由测试掌控），
/// 其余接口照作品详情页既有假仓储。
class _GateRepository extends AppRepository {
  final resolveGate = Completer<void>();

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
  Future<DramaDetail> detail(Drama drama) async => DramaDetail(drama, [
    // 集 id 不是地址形：py 桥线路没法借详情集凑出可播目标，
    // 本场景里能解出真地址的只有跨站线走 resolve 的路。
    Episode({'id': 'episode-1', 'title': '正片'}, 1),
  ]);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    int quality = 0,
    int route = 0,
    bool adBlock = true,
  }) async {
    await resolveGate.future;
    return const PlaybackPlan(url: 'https://example.test/whos.m3u8');
  }
}

/// JavDB 页签探活假件：AVDB 探到一个版本两条线，其余探空。
class _SectionsProbe extends CrossSiteProbeService {
  _SectionsProbe() : super(repository: _GateRepository());

  /// AVDB 探活返回的信号：组件随即经 onProbeFound 把跨站线
  /// 接入详情页线路池，测试等它落定再往下走。
  final avdbProbed = Completer<void>();

  /// AVDB 被探次数：详情页正文列表装配期组件可能卸下重挂，
  /// 第一挂的探活结果随卸载作废——以第二次被探为准。
  var avdbCalls = 0;

  @override
  Future<CrossSiteProbeResult> probeProvider(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) async {
    if (provider.id != 'avdb') {
      return CrossSiteProbeResult(
        provider: provider,
        siteId: siteId,
        status: CrossSiteProbeStatus.empty,
      );
    }
    if (!avdbProbed.isCompleted) avdbProbed.complete();
    avdbCalls++;
    return CrossSiteProbeResult(
      provider: provider,
      siteId: siteId,
      status: CrossSiteProbeStatus.found,
      versions: [
        CrossSiteVersion(
          label: 'AVDB版',
          detail: _detailFor('avdb', 'AVDB版'),
          lines: const [
            CrossSiteLine(label: '正片', episodeIndex: 0),
            CrossSiteLine(label: '正片', episodeIndex: 1),
          ],
        ),
      ],
    );
  }
}

/// 假库（与作品详情页既有测试同构）：detail 回完整样本；
/// search 回不相干作品（按番号反查无命中，跨站线才进得了池）。
class _FakeDb {
  final tables = {
    'videos',
    'video_play_urls',
    'video_actress',
    'actresses',
    'video_tag',
    'video_ranking',
    'index_categories',
  };

  Map<String, Object?> _row(String id, String title) => {
    'vodId': id,
    'title': title,
    'pic': 'https://img.test/poster.jpg',
    'play': 'https://v.hersav.me/abc/abc.m3u8',
    'playAlt': '',
    'date': '2024-05-06',
    'typeName': '剧情',
    'actress': '演员甲',
  };

  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async {
    if (sql.contains('sqlite_master')) {
      return [for (final t in tables) {'name': t}];
    }
    if (sql.contains('PRAGMA table_info(actresses)')) {
      return [
        {'name': 'name'},
        {'name': 'avatar'},
      ];
    }
    if (sql.contains('PRAGMA table_info(videos)')) {
      return [
        {'name': 'content'},
      ];
    }
    if (sql.contains('PRAGMA')) return [];
    if (sql.contains('a.avatar AS avatar')) {
      return [
        {'name': '演员甲', 'avatar': 'https://img.test/av-a.jpg'},
        {'name': '男演员乙', 'avatar': ''},
      ];
    }
    if (sql.contains('content AS content')) {
      return [
        {'content': '这是 SIGL-020 的简介内容。'},
      ];
    }
    if (sql.contains('FROM video_play_urls')) {
      return [
        {'play_url': 'https://v.hersav.me/abc/abc.m3u8'},
      ];
    }
    if (sql.contains('SELECT a.name AS name FROM video_actress')) {
      return [
        {'name': '演员甲'},
        {'name': '男演员乙'},
      ];
    }
    if (sql.contains('SELECT tag_name AS name FROM video_tag')) {
      return [
        {'name': '中文字幕'},
        {'name': '剧情'},
      ];
    }
    if (sql.contains('FROM videos v')) {
      if (sql.contains('WHERE v.vod_id = ?')) {
        return [_row('sigl-020', 'SIGL-020 样本标题')];
      }
      return [_row('mida-002', 'MIDA-002 相关作品')];
    }
    return [];
  }
}

ActressLibraryDbFallback _fallback(_FakeDb db) {
  return ActressLibraryDbFallback(
    pathResolver: () async => '/fake/女优库.db',
    opener: (path) async => db.query,
  );
}

/// 123AV 假取数（与既有测试同构）：详情页回内联 player
/// JSON 与剧照，/stream 回 media.stream。
Future<String> _fakeAv123Fetch(
  String url,
  Map<String, String> headers,
) async {
  if (url.contains('/stream')) {
    return '{"media":{"stream":"https://cdn.test/sigl-020.m3u8"}}';
  }
  if (url.contains('/cn/v/')) {
    return '<html><body>'
        '<h1>SIGL-020 在线标题</h1>'
        '<div class="preview-images">'
        '<img src="https://img.test/still1.jpg">'
        '</div>'
        '<script>'
        r'''player(JSON.parse('[{\u0022number\u0022:1,\u0022name\u0022:\u00221\u0022,\u0022url\u0022:\u0022https:\\\/\\\/embed.test\\\/e\\\/XYZ1\u0022}]')'''
        '</script></body></html>';
  }
  return '''
<div class="card">
  <a class="card__cover" href="/cn/v/sigl-020"><img class="card__img" data-src="https://img.test/p1.jpg" alt=""></a>
  <div class="card__title">SIGL-020 在线标题</div>
</div>
''';
}

/// JavDB 假取数：搜索按番号精确命中，详情回评分与剧照。
Future<String> _fakeJavdbFetch(String url) async {
  if (url.contains('/movies/')) {
    return jsonEncode({
      'success': true,
      'data': {
        'actors': [
          {'name': '演员甲', 'avatar_url': 'https://img.test/av-a.jpg'},
        ],
        'preview_images': [
          {'large_url': 'https://img.test/jdb-still.jpg'},
        ],
        'maker_name': '制作商甲',
        'series_name': '系列甲',
        'score': '8.6',
        'score_count': 321,
      },
    });
  }
  return jsonEncode({
    'success': true,
    'data': {
      'movies': [
        {
          'id': 'm1',
          'number': 'SIGL-020',
          'title': 'SIGL-020 样本标题',
          'thumb_url': 'https://img.test/thumb.jpg',
          'cover_url': 'https://img.test/poster.jpg',
          'duration': 7080,
          'release_date': '2024-05-06',
          'score': '8.6',
        },
      ],
    },
  });
}

Future<FeedProbeResponse> _probeOk(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async {
  return FeedProbeResponse(
    statusCode: 200,
    headers: const {},
    headBytes: utf8.encode('#EXTM3U\n#EXT-X-VERSION:3\n'),
  );
}
