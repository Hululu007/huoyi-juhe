import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/drama_playback.dart';
import 'package:fqapp/services/drama_site_content.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/drama_site_play.dart';
import 'package:fqapp/services/site_health_tracking_client.dart';
import 'package:fqapp/services/source_registry.dart';

class _FakeClient extends DramaSiteContentClient {
  @override
  Future<List<DramaSiteCategory>> categories() async => const [];

  @override
  Future<DramaSiteCatalogPage> catalog(String categoryId, int page) async =>
      const DramaSiteCatalogPage(items: [], hasMore: false);

  @override
  Future<DramaSiteDetail> detail(String seriesId) async =>
      const DramaSiteDetail(id: '', title: '', cover: '', episodes: []);

  @override
  Future<DramaPlaySource> playSource(DramaSiteEpisode episode) async =>
      const DramaPlaySource(url: 'https://x.com/a.mp4');
}

SourceEntry _entry(SourceKind kind, String contentType) {
  return SourceEntry(
    id: 'test-$contentType',
    name: '测试站',
    kind: kind,
    address: '',
    detail: '',
    extra: {'contentType': contentType},
    enabled: true,
  );
}

void main() {
  group('readingKindForSite 阅读类型判定', () {
    test('核心小说站：客户端认核心表', () {
      expect(
        readingKindForSite(
          '1000novel',
          null,
          client: CoreReadingContentClient(siteId: '1000novel'),
        ),
        'novel',
      );
    });

    test('核心漫画站：健康包装层剥掉后仍认得出', () {
      expect(
        readingKindForSite(
          'kuaikan',
          null,
          client: SiteHealthTrackingClient(
            siteId: 'kuaikan',
            inner: CoreReadingContentClient(siteId: 'kuaikan'),
          ),
        ),
        'comic',
      );
    });

    test('hongguo 撞 id：解析出视频客户端时不误判听书', () {
      expect(
        readingKindForSite('hongguo', null, client: HongguoContentClient()),
        isNull,
      );
    });

    test('登记行按声明类型：legado 听书、py 小说、js 漫画', () {
      expect(
        readingKindForSite(
          'legado-x',
          _entry(SourceKind.legadoImport, 'audio'),
          client: _FakeClient(),
        ),
        'audio',
      );
      expect(
        readingKindForSite(
          'py-x',
          _entry(SourceKind.pyImport, 'novel'),
          client: _FakeClient(),
        ),
        'novel',
      );
      expect(
        readingKindForSite(
          'js-x',
          _entry(SourceKind.jsImport, 'comic'),
          client: _FakeClient(),
        ),
        'comic',
      );
    });

    test('登记行声明 video/mixed/music 时不是阅读站', () {
      for (final type in ['video', 'mixed', 'music']) {
        expect(
          readingKindForSite(
            'x-$type',
            _entry(SourceKind.pyImport, type),
            client: _FakeClient(),
          ),
          isNull,
        );
      }
    });

    test('无登记行且非核心客户端、无客户端时回 null', () {
      expect(readingKindForSite('unknown', null, client: _FakeClient()), isNull);
      expect(readingKindForSite('1000novel', null), isNull);
    });
  });
}
