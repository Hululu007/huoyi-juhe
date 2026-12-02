import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/hongguo_fallback.dart';

/// 红果兜底取流的假站客户端：搜索/详情/取流全脚本化，计数调用。
class _FakeHongguoClient extends DramaSiteContentClient {
  _FakeHongguoClient({
    this.searchResults = const [],
    this.details = const {},
    this.sources = const {},
    this.searchError,
    this.playError,
  });

  final List<DramaSiteItem> searchResults;
  final Map<String, DramaSiteDetail> details;
  final Map<String, DramaPlaySource> sources;
  final Object? searchError;
  final Object? playError;

  int searchCalls = 0;
  int detailCalls = 0;
  int playCalls = 0;
  DramaSiteEpisode? lastPlayedEpisode;

  @override
  Future<List<DramaSiteCategory>> categories() async => const [];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async =>
      const DramaSiteCatalogPage(items: [], hasMore: false);

  @override
  Future<List<DramaSiteItem>> search(String query) async {
    searchCalls++;
    final error = searchError;
    if (error != null) throw error;
    return searchResults;
  }

  @override
  Future<DramaSiteDetail> detail(String seriesId) async {
    detailCalls++;
    final found = details[seriesId];
    if (found == null) throw StateError('红果详情 HTTP 404');
    return found;
  }

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async {
    playCalls++;
    lastPlayedEpisode = episode;
    final error = playError;
    if (error != null) throw error;
    final found = sources[episode.videoId];
    if (found == null) throw StateError('红果播放地址获取失败，请稍后重试');
    return found;
  }
}

DramaSiteDetail _detail(
  String id,
  String title,
  int episodeCount,
) => DramaSiteDetail(
  id: id,
  title: title,
  cover: '',
  episodes: [
    for (var i = 0; i < episodeCount; i++)
      DramaSiteEpisode(videoId: '${id}_v${i + 1}', title: '第${i + 1}集'),
  ],
);

const _title = '狂龙出山，我在城里打拼成为枭雄';

void main() {
  group('HongguoFallbackService.fetchEpisode', () {
    test('精确同名命中：按集序取同集源，seriesId 透传给取流', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [
          DramaSiteItem(id: '111', title: '狂龙出山外传', cover: ''),
          DramaSiteItem(id: '222', title: _title, cover: ''),
        ],
        details: {'222': _detail('222', _title, 100)},
        sources: {
          '222_v1': const DramaPlaySource(
            url: 'https://cdn.example.com/kl/ep1.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 0,
        expectedEpisodeCount: 100,
      );
      expect(source, isNotNull);
      expect(source!.url, 'https://cdn.example.com/kl/ep1.mp4');
      expect(fake.lastPlayedEpisode?.videoId, '222_v1');
      expect(fake.lastPlayedEpisode?.seriesId, '222');
    });

    test('只有模糊同名（非精确）时不用，回 null', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [
          DramaSiteItem(id: '111', title: '狂龙出山', cover: ''),
          DramaSiteItem(id: '333', title: '$_title（全集）', cover: ''),
        ],
        details: {
          '111': _detail('111', '狂龙出山', 50),
          '333': _detail('333', '$_title（全集）', 100),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 0,
        expectedEpisodeCount: 100,
      );
      expect(source, isNull);
      expect(fake.playCalls, 0);
    });

    test('标题归一：空白差异不影响精确匹配', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [
          DramaSiteItem(id: '222', title: ' 狂龙出山， 我在城里打拼成为枭雄 ', cover: ''),
        ],
        details: {'222': _detail('222', _title, 3)},
        sources: {
          '222_v2': const DramaPlaySource(
            url: 'https://cdn.example.com/kl/ep2.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 1,
        expectedEpisodeCount: 3,
      );
      expect(source?.url, 'https://cdn.example.com/kl/ep2.mp4');
    });

    test('多份精确同名：优先总集数与番茄侧一致的详情', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [
          DramaSiteItem(id: '111', title: _title, cover: ''),
          DramaSiteItem(id: '222', title: _title, cover: ''),
        ],
        details: {
          '111': _detail('111', _title, 60),
          '222': _detail('222', _title, 100),
        },
        sources: {
          '222_v1': const DramaPlaySource(
            url: 'https://cdn.example.com/full/ep1.mp4',
          ),
          '111_v1': const DramaPlaySource(
            url: 'https://cdn.example.com/short/ep1.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 0,
        expectedEpisodeCount: 100,
      );
      expect(source?.url, 'https://cdn.example.com/full/ep1.mp4');
    });

    test('目标集超出红果详情给出的集数：回 null，不编造', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [DramaSiteItem(id: '222', title: _title, cover: '')],
        details: {'222': _detail('222', _title, 5)},
        sources: {
          '222_v5': const DramaPlaySource(
            url: 'https://cdn.example.com/kl/ep5.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      // 第 6 集（下标 5）：红果详情只给 5 集。
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 5,
        expectedEpisodeCount: 100,
      );
      expect(source, isNull);
      expect(fake.playCalls, 0);
      // 第 5 集（下标 4）在界内，取得到。
      final inRange = await service.fetchEpisode(
        title: _title,
        episodeIndex: 4,
        expectedEpisodeCount: 100,
      );
      expect(inRange?.url, 'https://cdn.example.com/kl/ep5.mp4');
    });

    test('只拿到 360p 预告片直链当主地址：视为没取到正片，回 null', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [DramaSiteItem(id: '222', title: _title, cover: '')],
        details: {'222': _detail('222', _title, 5)},
        sources: {
          '222_v1': const DramaPlaySource(
            url:
                'https://hongguoduanju.com/video/public/222_v1/360p.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      final source = await service.fetchEpisode(
        title: _title,
        episodeIndex: 0,
        expectedEpisodeCount: 5,
      );
      expect(source, isNull);
    });

    test('搜索/取流抛错都收成 null，不冒泡', () async {
      final searchFail = _FakeHongguoClient(
        searchError: StateError('红果搜索 HTTP 500'),
      );
      final serviceA = HongguoFallbackService(clientFactory: () => searchFail);
      expect(
        await serviceA.fetchEpisode(title: _title, episodeIndex: 0),
        isNull,
      );

      final playFail = _FakeHongguoClient(
        searchResults: const [
          DramaSiteItem(id: '222', title: _title, cover: ''),
        ],
        details: {'222': _detail('222', _title, 5)},
        playError: StateError('红果播放地址获取失败，请稍后重试'),
      );
      final serviceB = HongguoFallbackService(clientFactory: () => playFail);
      expect(
        await serviceB.fetchEpisode(title: _title, episodeIndex: 0),
        isNull,
      );
    });

    test('详情按剧名缓存：逐集兜底只搜索/拉详情一次', () async {
      final fake = _FakeHongguoClient(
        searchResults: const [DramaSiteItem(id: '222', title: _title, cover: '')],
        details: {'222': _detail('222', _title, 5)},
        sources: {
          '222_v1': const DramaPlaySource(
            url: 'https://cdn.example.com/kl/ep1.mp4',
          ),
          '222_v2': const DramaPlaySource(
            url: 'https://cdn.example.com/kl/ep2.mp4',
          ),
        },
      );
      final service = HongguoFallbackService(clientFactory: () => fake);
      await service.fetchEpisode(title: _title, episodeIndex: 0);
      await service.fetchEpisode(title: _title, episodeIndex: 1);
      expect(fake.searchCalls, 1);
      expect(fake.detailCalls, 1);
      expect(fake.playCalls, 2);
    });
  });

  group('shouldAttemptHongguoFallback', () {
    bool decide({
      bool isFanqieChainPage = true,
      bool shortSeries = true,
      bool addressStageFailure = true,
      bool hasDisplayed = false,
      bool alreadyTried = false,
      bool refreshRetried = true,
      bool ladderCanStillAdvance = true,
      bool allowedByFallbackMode = true,
    }) => shouldAttemptHongguoFallback(
      isFanqieChainPage: isFanqieChainPage,
      shortSeries: shortSeries,
      addressStageFailure: addressStageFailure,
      hasDisplayed: hasDisplayed,
      alreadyTried: alreadyTried,
      refreshRetried: refreshRetried,
      ladderCanStillAdvance: ladderCanStillAdvance,
      allowedByFallbackMode: allowedByFallbackMode,
    );

    test('refresh 已试过仍失败：触发兜底', () {
      expect(decide(), isTrue);
    });

    test('refresh 还没试且阶梯还能走：先让阶梯试，不触发', () {
      expect(decide(refreshRetried: false), isFalse);
    });

    test('refresh 没试但阶梯已被档位拦住/走完：直接触发不等', () {
      expect(
        decide(refreshRetried: false, ladderCanStillAdvance: false),
        isTrue,
      );
    });

    test('站点链播放页（有 contentLoader）不触发', () {
      expect(decide(isFanqieChainPage: false), isFalse);
    });

    test('非短剧形态不触发', () {
      expect(decide(shortSeries: false), isFalse);
    });

    test('非取址阶段失败（播放器/解码）不触发', () {
      expect(decide(addressStageFailure: false), isFalse);
    });

    test('已出过画面不触发', () {
      expect(decide(hasDisplayed: true), isFalse);
    });

    test('本集已试过兜底不重复触发', () {
      expect(decide(alreadyTried: true), isFalse);
    });

    test('档位不允许自动处理（关/仅解码类）时不触发', () {
      expect(decide(allowedByFallbackMode: false), isFalse);
    });
  });
}
