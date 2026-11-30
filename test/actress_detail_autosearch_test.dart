// 详情页自动查找自查验收（2026-11-30，火蚁 003T28-276
// 实报同步）：在线独有作品（本地库没有、只来自在线段）按
// 番号进详情页——①进页自动触发跨站搜线（不用点任何键）；
// ②查找番号已归一（003T28-276 → T28-276，拿原串搜必空）；
// ③搜到自动开播（裁决 #13 自动起播同一链）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:convert';

import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_adapter_repository.dart';
import 'package:fqapp/actress/actress_library_db.dart';
import 'package:fqapp/actress/actress_online_parse.dart';
import 'package:fqapp/actress/actress_work_detail_page.dart';

import 'support/controlled_player.dart';

class _EmptyDb {
  Future<List<Map<String, Object?>>> query(
    String sql, [
    List<Object?>? args,
  ]) async => const [];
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
  }) async => const PlaybackPlan(url: '');
}

/// 记录型 123AV 取数：只认归一番号 T28-276——搜索页回它的
/// 卡、详情页回内联 player、/stream 回真流；拿到原串
/// 003T28-276 的请求一律回空（站方查无此物）。
class _RecordingFetch {
  final urls = <String>[];

  Future<String> call(String url, Map<String, String> headers) async {
    urls.add(url);
    if (url.contains('/stream')) {
      return '{"media":{"stream":"https://cdn.test/t28-276.m3u8"}}';
    }
    if (url.contains('/cn/v/')) {
      return '<html><body>'
          '<h1>T28-276 在线标题</h1>'
          '<script>' +
          r'''player(JSON.parse('[{\u0022number\u0022:1,\u0022name\u0022:\u00221\u0022,\u0022url\u0022:\u0022https:\\/\\/embed.test\\/e\\/T28\u0022}]')''' +
          '</script></body></html>';
    }
    if (url.contains('/cn/search') && url.contains('T28-276')) {
      return '''
<div class="card">
  <a class="card__cover" href="/cn/v/t28-276"><img class="card__img" data-src="https://img.test/p1.jpg" alt=""></a>
  <div class="card__title">T28-276 在线标题</div>
</div>
''';
    }
    return '';
  }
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

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 60,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('在线独有作品进页自动按归一番号搜线并自动开播', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(420, 2600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fetch = _RecordingFetch();
    final player = ControlledNativePlayer();
    final db = _EmptyDb();
    await tester.pumpWidget(
      MaterialApp(
        home: ActressWorkDetailPage.byCode(
          // JavDB 段给的原番号（带渠道序号前缀）。
          code: '003T28-276',
          title: '003T28-276',
          fallback: ActressLibraryDbFallback(
            pathResolver: () async => '/fake/女优库.db',
            opener: (path) async => db.query,
          ),
          repository: _FakeRepository(),
          onlineFetch: fetch.call,
          probeFetch: _probeOk,
          playerFactory: () => player,
          playUrlPrep: (url, headers) async => url,
          raceGate: const Duration(seconds: 10),
        ),
      ),
    );

    // 不点任何键：进页自动搜线，且搜线请求里只有归一形。
    await _until(
      tester,
      () => fetch.urls.any((u) => u.contains('/cn/search')),
    );
    expect(
      fetch.urls.any((u) => u.contains('T28-276')),
      isTrue,
      reason: '搜线应按归一番号 T28-276 发起：${fetch.urls}',
    );
    expect(
      fetch.urls.any((u) => u.contains('003T28')),
      isFalse,
      reason: '搜线不许带原串 003 前缀：${fetch.urls}',
    );

    // 搜到即自动开播（播放器被创建、流地址是命中的那条）。
    await _until(
      tester,
      () => player.calls.any((c) => c.startsWith('create:')),
    );
    expect(
      player.calls.any((c) => c.contains('t28-276.m3u8')),
      isTrue,
      reason: '自动开播应播中命中的流：${player.calls}',
    );
    player.emitFirstFrame();
    await tester.pump();
  });

}
