import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/episode_source_cache.dart';
import 'package:fqapp/services/playback_issue.dart';

EpisodeVariant _variant(String name, String url, [int height = 0]) =>
    EpisodeVariant(name: name, url: url, keyHex: '', height: height);

void main() {
  group('variantAfterFailure（换备路目标选择）', () {
    test('官方式：主地址在 variants 表里，按名走 fallbackVariant 的降档序', () {
      final tiers = [
        _variant('1080P', 'https://cdn.invalid/1080.m3u8', 1080),
        _variant('720P', 'https://cdn.invalid/720.m3u8', 720),
        _variant('480P', 'https://cdn.invalid/480.m3u8', 480),
      ];
      // 1080P 失败 → 先试更低的第一条不同地址（720P）。
      expect(
        variantAfterFailure(tiers, '1080P', 'https://cdn.invalid/1080.m3u8')
            ?.name,
        '720P',
      );
      // 最低档失败 → 回头试更高档。
      expect(
        variantAfterFailure(tiers, '480P', 'https://cdn.invalid/480.m3u8')
            ?.name,
        '720P',
      );
    });

    test('站源式：主地址不在 variants 表里（表里只有备选线路），按址挑第一条不同地址', () {
      // 红果/引擎站的 DramaPlaySource 形态：url 是主地址，variants 是
      // 备选线路，主地址不入表。旧路径 _currentVariantName 按 url 反查
      // 恒为 null，换线路步退化成原地址重播；修复后按址命中备选。
      final alternates = [
        _variant('线路2', 'https://cdn.invalid/backup1.m3u8'),
        _variant('线路3', 'https://cdn.invalid/backup2.m3u8'),
      ];
      final target = variantAfterFailure(
        alternates,
        'https://cdn.invalid/main.m3u8',
        'https://cdn.invalid/main.m3u8',
      );
      expect(target?.name, '线路2');
    });

    test('备选与主地址同址（别名流）时跳过，选下一条不同地址', () {
      final alternates = [
        _variant('别名', 'https://cdn.invalid/main.m3u8'),
        _variant('线路2', 'https://cdn.invalid/backup.m3u8'),
      ];
      expect(
        variantAfterFailure(
          alternates,
          'https://cdn.invalid/main.m3u8',
          'https://cdn.invalid/main.m3u8',
        )?.name,
        '线路2',
      );
    });

    test('没有别的流可换时返回 null（单流、空表、全同址）', () {
      expect(variantAfterFailure(const [], 'x', 'https://a.invalid/1'), isNull);
      expect(
        variantAfterFailure(
          [_variant('only', 'https://a.invalid/1')],
          'only',
          'https://a.invalid/1',
        ),
        isNull,
      );
      expect(
        variantAfterFailure(
          [_variant('别名', 'https://a.invalid/1')],
          'https://a.invalid/1',
          'https://a.invalid/1',
        ),
        isNull,
      );
    });
  });

  group('DramaPlaySourceCache 失败逐出后重新解析', () {
    test('invalidate 后 resolve 重新跑 loader，不再秒回旧地址', () async {
      var now = Duration.zero;
      var calls = 0;
      final cache = DramaPlaySourceCache.forTest(now: () => now);
      Future<DramaPlaySource> loader() async {
        calls++;
        return DramaPlaySource(
          url: 'https://cdn.invalid/ep1/attempt$calls.m3u8',
        );
      }

      final first = await cache.resolve(
        siteId: 'hongguo',
        seriesId: 's1',
        videoId: 'e1',
        loader: loader,
      );
      final replay = await cache.resolve(
        siteId: 'hongguo',
        seriesId: 's1',
        videoId: 'e1',
        loader: loader,
      );
      // 未逐出：命中缓存，同一条地址，loader 只跑一次
      // （这正是旧行为里重试拿死地址重播的机制）。
      expect(calls, 1);
      expect(replay.url, first.url);

      cache.invalidate(siteId: 'hongguo', seriesId: 's1', videoId: 'e1');
      final refreshed = await cache.resolve(
        siteId: 'hongguo',
        seriesId: 's1',
        videoId: 'e1',
        loader: loader,
      );
      expect(calls, 2);
      expect(refreshed.url, 'https://cdn.invalid/ep1/attempt2.m3u8');
    });
  });

  group('PlaybackIssue 缺源与整链失效的区分', () {
    test('番茄后端「本集暂无可播放的源」判 missing，不被 500 吞成 service', () {
      final issue = PlaybackIssue.fromError(
        const ApiException('本集暂无可播放的源', statusCode: 500),
      );
      expect(issue, PlaybackIssue.missing);
    });

    test('番茄后端「视频取流失败」判 service（整链失效）', () {
      final issue = PlaybackIssue.fromError(
        const ApiException('视频取流失败，请稍后重试', statusCode: 500),
      );
      expect(issue, PlaybackIssue.service);
    });

    test('番茄后端「该视频暂不支持播放」判 decoding', () {
      final issue = PlaybackIssue.fromError(
        const ApiException('该视频暂不支持播放', statusCode: 500),
      );
      expect(issue, PlaybackIssue.decoding);
    });

    test('播放器侧 HTTP 404 仍判 unavailable（地址失效）', () {
      final issue = PlaybackIssue.fromError(
        const ApiException('HTTP 404', statusCode: 404),
      );
      expect(issue, PlaybackIssue.unavailable);
    });
  });
}
