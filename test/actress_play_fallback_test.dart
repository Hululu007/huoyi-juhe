
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_play.dart';

import 'package:fqapp/actress/actress_crosssite_probe.dart';
import 'package:fqapp/actress/actress_adapter_http.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';

import 'actress_fixtures.dart';

/// 演员库点卡播放优化（2026-11-18）：兜底 MJV 优先探查、点卡直进
/// 详情页起播、封面按番号先走 MJV。兜底站 key 见
/// [actressFallbackSiteIds]：mjv011（jar）→ chaoliu（py）→
/// v_mjv011（Go 槽）→ 18AV 双生站（av18avmcg、av18av）。

const _mjvJarSite = SourceSite(
  'jar:zakatv:ZakaMjv011',
  '🔞mjv011',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);
const _chaoliuSite = SourceSite(
  'chaoliu',
  '🔞潮流',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);
const _mjvGoSite = SourceSite(
  'v_mjv011',
  '🔞mjv011',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);
const _av18mcgSite = SourceSite(
  'jar:zakatv:av18avmcg',
  '🔞18AV',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);
const _av18Site = SourceSite(
  'jar:zakatv:av18av',
  '🔞18AV',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);
const _otherSite = SourceSite(
  'test-site-other',
  '🔞其他站',
  '测试站',
  section: SourceSite.sectionVideo,
  origin: SourceSite.originImport,
);

const _allFallbackTestSites = [
  _mjvJarSite,
  _chaoliuSite,
  _mjvGoSite,
  _av18mcgSite,
  _av18Site,
  _otherSite,
];

void _registerFallbackTestSites() {
  for (final site in _allFallbackTestSites) {
    SourceSite.importedSites[site.id] = site;
  }
}

/// 验活假探针：永远可播（合成地址 example.test 在测试里没有真服务，
/// 默认探针会判死；链测试只测链逻辑，不测真网络）。
Future<FeedProbeResponse> _alwaysPlayable(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async => const FeedProbeResponse(
  statusCode: 200,
  headers: {'content-type': 'video/mp4'},
  headBytes: [1],
);

/// 按地址判活的假探针：地址含 'dead' 的判死，其余判活。
Future<FeedProbeResponse> _playableUnlessDead(
  String url,
  Map<String, String> headers,
  Duration timeout,
) async => url.contains('dead')
    ? const FeedProbeResponse(statusCode: 404, headers: {}, headBytes: [])
    : const FeedProbeResponse(
        statusCode: 200,
        headers: {'content-type': 'video/mp4'},
        headBytes: [1],
      );

/// 假兜底 json 文档：顶层四键、每行 15 字段同顺序（见
/// validateActressJsonDocument），只给 whos.json 用。


/// 假影视库 db（第一档）：按番号回 DB 行；名字路回空。

/// 假 DB 行：直拼 ActressJsonEntry（不走 json 文本）。

void _unregisterFallbackTestSites() {
  for (final site in _allFallbackTestSites) {
    SourceSite.importedSites.remove(site.id);
  }
}

Future<LocalStore> _makeFallbackStore() async {
  final store = LocalStore();
  addTearDown(store.dispose);
  return store;
}

DramaDetail _fallbackDetailFor(String dramaId, String source, String title) =>
    DramaDetail(Drama(id: dramaId, source: source, title: title), [
      Episode({'id': '1', 'title': 'Full', 'flag': '线路1'}, 1),
    ]);

class _RecordingProbeService extends CrossSiteProbeService {
  _RecordingProbeService({required super.repository, required this.results});

  final Map<String, CrossSiteProbeResult> results;
  final probed = <String>[];

  @override
  Future<CrossSiteProbeResult> probeProvider(
    CrossSiteProvider provider,
    String siteId,
    String avId,
  ) async {
    probed.add(siteId);
    return results[siteId] ??
        CrossSiteProbeResult(
          provider: provider,
          siteId: siteId,
          status: CrossSiteProbeStatus.empty,
        );
  }
}

CrossSiteProbeResult _fallbackFoundResult(
  CrossSiteProvider provider,
  String siteId,
  String dramaId,
  String title,
) => CrossSiteProbeResult(
  provider: provider,
  siteId: siteId,
  status: CrossSiteProbeStatus.found,
  versions: [
    CrossSiteVersion(
      label: dramaId,
      detail: _fallbackDetailFor(dramaId, siteId, title),
      lines: const [CrossSiteLine(label: '线路1', episodeIndex: 0)],
    ),
  ],
);

class _FallbackRepository extends FixtureRepository {
  Map<String, List<Drama>> searchByQuery = {};
  Future<CatalogPage> Function(List<String> sources, String query)?
  searchHandler;
  Map<String, DramaDetail> detailsById = {};
  Set<String> failingResolveIds = {};

  /// 按剧 id 定取流地址：不设时一律回合成地址。
  Map<String, String> resolveUrls = {};

  /// 大于等于 0 时：前 N 次 resolve 成功，之后全部失败（widget 测试
  /// 用：链预检成功一次，播放器起播再解时失败进错误态，不建真
  /// 播放器）。-1 表示永远成功。
  var resolveSuccessBudget = -1;
  final resolveCalls = <String>[];
  final searchCalls = <({List<String> sources, String query})>[];

  @override
  Future<CatalogPage> searchAcross(List<String> sources, String query) async {
    searchCalls.add((sources: List.of(sources), query: query));
    final handler = searchHandler;
    if (handler != null) return handler(sources, query);
    return CatalogPage(searchByQuery[query] ?? const []);
  }

  @override
  Future<DramaDetail> detail(Drama drama) async =>
      detailsById[drama.id] ?? super.detail(drama);

  @override
  Future<PlaybackPlan> resolve(
    Drama drama,
    Episode episode, {
    bool adBlock = true,
    int quality = 0,
    int route = 0,
  }) async {
    resolveCalls.add(drama.id);
    if (failingResolveIds.contains(drama.id)) {
      throw AppFailure('合成解析失败');
    }
    if (resolveSuccessBudget == 0) {
      throw AppFailure('合成解析失败');
    }
    if (resolveSuccessBudget > 0) resolveSuccessBudget--;
    return PlaybackPlan(
      url: resolveUrls[drama.id] ?? 'https://example.test/synthetic.mp4',
    );
  }

  @override
  Future<String> cover(Drama drama, {bool force = false}) async => '';
}

void main() {
  group('兜底链探查顺序', () {
    late _FallbackRepository repository;
    late LocalStore store;

    setUp(() async {
      _registerFallbackTestSites();
      addTearDown(_unregisterFallbackTestSites);
      repository = _FallbackRepository();
      store = await _makeFallbackStore();
    });

    ActressPlayChain chainWith(
      _RecordingProbeService probe, {
      List<SourceSite>? sites,
      FeedProbeFetch? verifyFetch,
    }) => ActressPlayChain(
      repository: repository,
      store: store,
      avId: 'SSIS-00123',
      candidateSites:
          sites ??
          [
            _otherSite,
            _av18Site,
            _mjvGoSite,
            _chaoliuSite,
            _av18mcgSite,
            _mjvJarSite,
          ],
      probeService: probe,
      probeConcurrency: 1,
      verifyFetch: verifyFetch ?? _alwaysPlayable,
    );

    test('先探 MJV 系再探 18AV 再探其他站', () async {
      final probe = _RecordingProbeService(
        repository: repository,
        results: const {},
      );
      final chain = chainWith(probe);
      expect(
        await chain.nextPlayable(profileEpoch: store.profileEpoch),
        isNull,
      );
      expect(probe.probed, [
        'jar:zakatv:ZakaMjv011',
        'chaoliu',
        'v_mjv011',
        'jar:zakatv:av18avmcg',
        'jar:zakatv:av18av',
        'test-site-other',
      ]);
    });

    test('MJV 命中直接返回，不再探其他站', () async {
      final probe = _RecordingProbeService(
        repository: repository,
        results: {
          'jar:zakatv:ZakaMjv011': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'jar:zakatv:ZakaMjv011',
              name: '🔞mjv011',
              siteIds: ['jar:zakatv:ZakaMjv011'],
              lazy: false,
            ),
            'jar:zakatv:ZakaMjv011',
            'mjv-drama',
            'SSIS-00123 MJV 标题',
          ),
        },
      );
      final chain = chainWith(probe);
      final candidate = await chain.nextPlayable(
        profileEpoch: store.profileEpoch,
      );
      expect(candidate, isNotNull);
      expect(candidate!.detail.drama.source, 'jar:zakatv:ZakaMjv011');
      expect(probe.probed, ['jar:zakatv:ZakaMjv011']);
    });

    test('MJV 未命中回落全站探查', () async {
      final probe = _RecordingProbeService(
        repository: repository,
        results: {
          'test-site-other': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'test-site-other',
              name: '🔞其他站',
              siteIds: ['test-site-other'],
              lazy: false,
            ),
            'test-site-other',
            'other-drama',
            'SSIS-00123 其他标题',
          ),
        },
      );
      final chain = chainWith(probe);
      final candidate = await chain.nextPlayable(
        profileEpoch: store.profileEpoch,
      );
      expect(candidate, isNotNull);
      expect(candidate!.detail.drama.source, 'test-site-other');
      expect(probe.probed, [
        'jar:zakatv:ZakaMjv011',
        'chaoliu',
        'v_mjv011',
        'jar:zakatv:av18avmcg',
        'jar:zakatv:av18av',
        'test-site-other',
      ]);
    });

    test('兜底取流失败自动换下一条', () async {
      repository.failingResolveIds = {'mjv-drama'};
      final probe = _RecordingProbeService(
        repository: repository,
        results: {
          'jar:zakatv:ZakaMjv011': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'jar:zakatv:ZakaMjv011',
              name: '🔞mjv011',
              siteIds: ['jar:zakatv:ZakaMjv011'],
              lazy: false,
            ),
            'jar:zakatv:ZakaMjv011',
            'mjv-drama',
            'SSIS-00123 MJV 标题',
          ),
          'test-site-other': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'test-site-other',
              name: '🔞其他站',
              siteIds: ['test-site-other'],
              lazy: false,
            ),
            'test-site-other',
            'other-drama',
            'SSIS-00123 其他标题',
          ),
        },
      );
      final chain = chainWith(probe);
      final candidate = await chain.nextPlayable(
        profileEpoch: store.profileEpoch,
      );
      expect(candidate, isNotNull);
      expect(candidate!.detail.drama.source, 'test-site-other');
      expect(repository.resolveCalls, ['mjv-drama', 'other-drama']);
    });

    test('直链验活失败换下一条，不开死地址', () async {
      repository.resolveUrls = {
        'mjv-drama': 'https://example.test/dead-mjv.mp4',
        'other-drama': 'https://example.test/other.mp4',
      };
      final probe = _RecordingProbeService(
        repository: repository,
        results: {
          'jar:zakatv:ZakaMjv011': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'jar:zakatv:ZakaMjv011',
              name: '🔞mjv011',
              siteIds: ['jar:zakatv:ZakaMjv011'],
              lazy: false,
            ),
            'jar:zakatv:ZakaMjv011',
            'mjv-drama',
            'SSIS-00123 MJV 标题',
          ),
          'test-site-other': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'test-site-other',
              name: '🔞其他站',
              siteIds: ['test-site-other'],
              lazy: false,
            ),
            'test-site-other',
            'other-drama',
            'SSIS-00123 其他标题',
          ),
        },
      );
      final chain = chainWith(probe, verifyFetch: _playableUnlessDead);
      final candidate = await chain.nextPlayable(
        profileEpoch: store.profileEpoch,
      );
      expect(candidate, isNotNull);
      expect(candidate!.detail.drama.source, 'test-site-other');
      expect(repository.resolveCalls, ['mjv-drama', 'other-drama']);
      // 死地址的站也记进已试：链耗尽时报数有据。
      expect(
        chain.triedSources,
        containsAll(['jar:zakatv:ZakaMjv011', 'test-site-other']),
      );
    });

    test('resetForRetry 后重探同一条，不复用死候选', () async {
      final probe = _RecordingProbeService(
        repository: repository,
        results: {
          'jar:zakatv:ZakaMjv011': _fallbackFoundResult(
            const CrossSiteProvider(
              id: 'jar:zakatv:ZakaMjv011',
              name: '🔞mjv011',
              siteIds: ['jar:zakatv:ZakaMjv011'],
              lazy: false,
            ),
            'jar:zakatv:ZakaMjv011',
            'mjv-drama',
            'SSIS-00123 MJV 标题',
          ),
        },
      );
      final chain = chainWith(probe);
      final first = await chain.nextPlayable(profileEpoch: store.profileEpoch);
      expect(first, isNotNull);
      expect(first!.detail.drama.id, 'mjv-drama');
      expect(probe.probed, ['jar:zakatv:ZakaMjv011']);
      chain.resetForRetry();
      expect(chain.triedSources, isEmpty);
      final second = await chain.nextPlayable(profileEpoch: store.profileEpoch);
      expect(second, isNotNull);
      expect(second!.detail.drama.id, 'mjv-drama');
      expect(probe.probed, ['jar:zakatv:ZakaMjv011', 'jar:zakatv:ZakaMjv011']);
    });

    test('preferSiteId 让作品自己的站先探', () async {
      final probe = _RecordingProbeService(
        repository: repository,
        results: const {},
      );
      final chain = ActressPlayChain(
        repository: repository,
        store: store,
        avId: 'SSIS-00123',
        candidateSites: const [
          _otherSite,
          _av18Site,
          _mjvGoSite,
          _chaoliuSite,
          _av18mcgSite,
          _mjvJarSite,
        ],
        probeService: probe,
        probeConcurrency: 1,
        verifyFetch: _alwaysPlayable,
        preferSiteId: 'chaoliu',
      );
      expect(
        await chain.nextPlayable(profileEpoch: store.profileEpoch),
        isNull,
      );
      expect(probe.probed, [
        'chaoliu',
        'jar:zakatv:ZakaMjv011',
        'v_mjv011',
        'jar:zakatv:av18avmcg',
        'jar:zakatv:av18av',
        'test-site-other',
      ]);
      expect(chain.triedSources, hasLength(6));
    });
  });


  // 暂缓：'嗅探页接受加载失败回调' 未移植——SniffWebViewPage 是
  // 魔蚁 playback_sniffer.dart 的嗅探页，修仙版没有等价物；
  // 女优库点播只走数据库，不走嗅探页。
}
