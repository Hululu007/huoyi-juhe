// 刮削分类口径批（2026-12-02，与火蚁侧定版一致）：
// 1) 源站分类原样带回（各适配器）→ 合并 → 判定逐字落；
// 2) 源站没给才本地补缺，本地推断不覆盖不改写源站词；
// 3) TMDB 例外（用户 08:01 更正）：TMDB 本站 genres 不
//    进分类判定，只有 TMDB 命中时走本地补缺；TVMaze 自
//    家 genres 仍作数；
// 4) 落盘门与启用集解耦：源站开放词表不被预置 13 词吞
//    掉（启用集只管真实移动）；
// 5) 墙面按源站分类名分组。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/actress_javdb_api.dart';
import 'package:fqapp/actress/actress_json_fallback.dart';
import 'package:fqapp/cloud_drive/pan_media_wall.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapters_impl.dart';
import 'package:fqapp/cloud_drive/pan_scrape_archive.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';
import 'package:fqapp/tmdb/tmdb_metadata.dart';

PanScrapeContext _ctx(
  String name, {
  PanScrapeDeps? deps,
  PanScrapeSettings? settings,
}) => PanScrapeContext(
  identity: panIdentify(name),
  settings: settings ?? PanScrapeDefaults.settings,
  deps: deps ?? PanScrapeDeps(),
);

List<int> _pngBytes(int width, int height) => [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52,
  (width >> 24) & 0xFF, (width >> 16) & 0xFF,
  (width >> 8) & 0xFF, width & 0xFF,
  (height >> 24) & 0xFF, (height >> 16) & 0xFF,
  (height >> 8) & 0xFF, height & 0xFF,
];

void main() {
  group('判定层 panSiteCategoryOf：源站优先逐字落', () {
    test('成人：JavDB 类别标签首项逐字作分类', () {
      const meta = PanScrapedMeta(
        genres: ['巨乳', '中文字幕'],
        fieldSources: {'genres': 'javdb'},
      );
      expect(panSiteCategoryOf(meta), '巨乳');
    });

    test('源站词不被本地词表改写：Documentary 逐字落', () {
      const meta = PanScrapedMeta(
        genres: ['Documentary'],
        fieldSources: {'genres': 'tvmaze'},
      );
      expect(panSiteCategoryOf(meta), 'Documentary');
    });

    test('空白首项跳过取下一项', () {
      const meta = PanScrapedMeta(
        genres: ['  ', '剧情'],
        fieldSources: {'genres': 'javdb'},
      );
      expect(panSiteCategoryOf(meta), '剧情');
    });

    test('源站没给 genres → 空（本地补缺）', () {
      expect(panSiteCategoryOf(const PanScrapedMeta()), '');
      expect(panSiteCategoryOf(null), '');
    });

    test('panClassify 本地补缺不受 genres 影响（判定分工不变）', () {
      final film = panIdentify('某剧 S01E01.mkv');
      const meta = PanScrapedMeta(mediaType: 'tv', genres: ['动作']);
      expect(panClassify(film, meta), 'tv');
      final coded = panIdentify('SSIS-001 x.mkv');
      const adultMeta = PanScrapedMeta(genres: ['巨乳']);
      expect(panClassify(coded, adultMeta), 'coded');
    });
  });

  group('TMDB 例外（用户 08:01 更正：TMDB 不作分类来源）', () {
    test('只有 TMDB 命中且带 genres → 不取它的 genres', () {
      const meta = PanScrapedMeta(
        genres: ['动作', '剧情'],
        tmdbId: 12345,
        mediaType: 'movie',
        fieldSources: {'genres': 'tmdb'},
      );
      expect(panSiteCategoryOf(meta), '');
    });

    test('TVMaze 经 tmdb 适配器进来（tmdbId==0）→ 自家 genres 仍作数', () {
      const meta = PanScrapedMeta(
        genres: ['Drama', 'Crime'],
        tmdbId: 0,
        mediaType: 'tv',
        fieldSources: {'genres': 'tmdb'},
      );
      expect(panSiteCategoryOf(meta), 'Drama');
    });

    test('合并层：只有 TMDB 给 genres 时出处记 tmdb、判定层跳过', () {
      final merged = PanScrapeMerger.merge({
        'tmdb': const PanScrapedMeta(
          title: '某片',
          cover: 'https://c/1.jpg',
          genres: ['动作', '剧情'],
          tmdbId: 777,
          mediaType: 'movie',
        ),
      }, PanScrapeDefaults.settings);
      expect(merged.genres, ['动作', '剧情']);
      expect(merged.fieldSources['genres'], 'tmdb');
      expect(panSiteCategoryOf(merged), '');
    });

    test('服务级：只有 TMDB 命中 → siteCategory 空、分类走本地补缺', () async {
      final service = PanScrapeService(
        settings: PanScrapeDefaults.settings,
        adapters: {
          'tmdb': _FakeAdapter(
            'tmdb',
            (_) async => const PanScrapedMeta(
              title: '流浪地球',
              cover: 'https://c/1.jpg',
              poster: 'https://c/1.jpg',
              genres: ['动作', '科幻'],
              tmdbId: 535167,
              mediaType: 'movie',
              sourceSite: 'tmdb',
            ),
          ),
        },
        cache: PanScrapeMemoryCache(),
        sleeper: (_) async {},
      );
      final outcome = await service.scrape(
        panIdentify('流浪地球 2019.mp4'),
        itemKey: 'pan115|tmdb-only',
      );
      expect(outcome.complete, isTrue);
      expect(outcome.siteCategory, '');
      expect(outcome.categoryId, 'movie');
    });
  });

  group('合并器：genres 整组按优先级取、出处留痕', () {
    test('JavDB 与 TMDB 都给时取 JavDB 整组（不混搭）', () {
      final merged = PanScrapeMerger.merge({
        'tmdb': const PanScrapedMeta(genres: ['剧情'], tmdbId: 9),
        'javdb': const PanScrapedMeta(genres: ['巨乳', '中文字幕']),
      }, PanScrapeDefaults.settings);
      expect(merged.genres, ['巨乳', '中文字幕']);
      expect(merged.fieldSources['genres'], 'javdb');
      expect(panSiteCategoryOf(merged), '巨乳');
    });
  });

  group('模型 JSON：genres 往返与旧档兼容', () {
    test('toJson/fromJson 往返不丢 genres', () {
      const meta = PanScrapedMeta(title: 't', genres: ['巨乳', '単体作品']);
      final back = PanScrapedMeta.fromJson(meta.toJson());
      expect(back.genres, ['巨乳', '単体作品']);
    });

    test('旧记录 JSON 无 genres 键 → 空表', () {
      final back = PanScrapedMeta.fromJson({'title': 't'});
      expect(back.genres, isEmpty);
    });
  });

  group('TMDB 模型：genres 字段补齐（数据留存，判定不用）', () {
    test('withDetail 解析详情回包 genres[].name', () {
      const base = TmdbMetadata(tmdbId: 1, mediaType: 'movie', title: 'x');
      final detailed = base.withDetail({
        'genres': [
          {'id': 28, 'name': '动作'},
          {'id': 18, 'name': '剧情'},
        ],
      });
      expect(detailed.genres, ['动作', '剧情']);
    });

    test('详情没给 genres 时保留已有；withEpisodes 透传；JSON 往返', () {
      const base = TmdbMetadata(
        tmdbId: 1,
        mediaType: 'tv',
        title: 'x',
        genres: ['Drama'],
      );
      expect(base.withDetail({}).genres, ['Drama']);
      expect(base.withEpisodes(const []).genres, ['Drama']);
      final back = TmdbMetadata.fromJson(base.toJson());
      expect(back.genres, ['Drama']);
    });
  });

  group('适配器带回源站分类（夹具）', () {
    test('本地库：行内 typeName 原样带回', () async {
      final deps = PanScrapeDeps(
        localLookup: (_) async => [
          ActressJsonEntry(
            site: 'whos',
            vodId: 'SSIS-001',
            vodName: '真标题',
            vodPic: 'https://c/1.jpg',
            vodActor: '',
            vodDirector: '',
            vodRemarks: '',
            vodPubdate: '',
            vodArea: '',
            vodYear: '',
            vodContent: '',
            vodPlayFrom: '',
            vodPlayUrl: '',
            typeName: '日韩',
            vodCode: 'SSIS-001',
            vodActressPic: '',
          ),
        ],
      );
      final meta = await PanLocalAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['日韩']);
    });

    test('JavDB：详情 tags（类别→标签名）原样带回', () async {
      final client = JavdbApiClient(
        fetch: (url) async {
          if (url.contains('api/v2/search')) {
            return jsonEncode({
              'success': 1,
              'data': {
                'movies': [
                  {
                    'id': 'm1',
                    'number': 'SSIS-001',
                    'title': '真标题',
                    'cover_url': 'https://pics.javdb.com/c1.jpg',
                  },
                ],
              },
            });
          }
          if (url.contains('api/v4/movies/m1')) {
            return jsonEncode({
              'success': 1,
              'data': {
                'movie': {
                  'actors': [],
                  'tags': [
                    {'name': '巨乳'},
                    {'name': '中文字幕'},
                  ],
                },
              },
            });
          }
          return jsonEncode({'success': 1, 'data': {}});
        },
      );
      final meta = await PanJavdbAdapter(
        client: client,
      ).fetch(_ctx('SSIS-001 x.mkv'));
      expect(meta, isNotNull);
      expect(meta!.genres, ['巨乳', '中文字幕']);
    });

    test('R18.dev：categories 名单带回', () async {
      final deps = PanScrapeDeps(
        httpGet: (url, {headers}) async => jsonEncode({
          'data': {
            'title': '真标题',
            'images': {'jacket_image_url': 'https://c/1.jpg'},
            'actresses': [],
            'categories': [
              {'name': '巨乳'},
              {'name': '中出'},
            ],
          },
        }),
      );
      final meta = await PanR18DevAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['巨乳', '中出']);
    });

    test('JavBus：详情页「類別」栏带回', () async {
      final deps = PanScrapeDeps(
        httpGet: (url, {headers}) async => '''
<html><body>
<h3>SSIS-001 真标题</h3>
<a class="bigImage" href="#"><img src="https://c/1.jpg"></a>
<p><span class="header">類別:</span>
<a href="https://www.javbus.com/genre/1">巨乳</a>
<a href="https://www.javbus.com/genre/2">中文字幕</a></p>
<p><span class="header">發行日期:</span> 2024-01-01</p>
</body></html>''',
      );
      final meta = await PanJavbusAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['巨乳', '中文字幕']);
    });

    test('JavLibrary：video_genres 区带回', () async {
      final deps = PanScrapeDeps(
        httpGet: (url, {headers}) async => '''
<html><body>
<div id="video_title"><h3>SSIS-001 真标题</h3></div>
<img id="video_jacket_img" src="https://c/1.jpg">
<table><tr><td id="video_genres"><span class="genre">
<a href="vl_genre.php?g=1">巨乳</a></span>
<span class="genre"><a href="vl_genre.php?g=2">単体作品</a></span>
</td></tr></table>
</body></html>''',
      );
      final meta = await PanJavlibraryAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['巨乳', '単体作品']);
    });

    test('DMM：图命中后详情页「ジャンル」栏尽力带回', () async {
      final deps = PanScrapeDeps(
        httpBytes: (url) async => url.endsWith('pl.jpg')
            ? _pngBytes(2184, 1469)
            : _pngBytes(100, 140),
        httpGet: (url, {headers}) async => '''
<html><body><table><tr>
<td>ジャンル：</td>
<td><a href="/genre/1">巨乳</a> <a href="/genre/2">単体作品</a></td>
</tr></table></body></html>''',
      );
      final meta = await PanDmmAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['巨乳', '単体作品']);
    });

    test('DMM：详情页不可达时图面结果不丢、分类留空', () async {
      final deps = PanScrapeDeps(
        httpBytes: (url) async => url.endsWith('pl.jpg')
            ? _pngBytes(2184, 1469)
            : _pngBytes(100, 140),
        httpGet: (url, {headers}) async => throw StateError('blocked'),
      );
      final meta = await PanDmmAdapter().fetch(
        _ctx('SSIS-001 x.mkv', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.cover, isNotEmpty);
      expect(meta.genres, isEmpty);
    });

    test('TMDB 适配器：模型 genres 映射进 PanScrapedMeta（留存）', () async {
      final deps = PanScrapeDeps(
        tmdbFetch: ({required title, year, typeHint}) async =>
            const TmdbMetadata(
              tmdbId: 42,
              mediaType: 'movie',
              title: '流浪地球',
              year: '2019',
              genres: ['动作', '科幻'],
            ),
      );
      final meta = await PanTmdbAdapter().fetch(
        _ctx('流浪地球 2019.mp4', deps: deps),
      );
      expect(meta, isNotNull);
      expect(meta!.genres, ['动作', '科幻']);
      expect(meta.tmdbId, 42);
    });
  });

  group('服务级：源站分类落进 Outcome', () {
    test('JavDB 命中带标签 → siteCategory 逐字、categoryId 仍本地分型', () async {
      final service = PanScrapeService(
        settings: PanScrapeDefaults.settings,
        adapters: {
          'javdb': _FakeAdapter(
            'javdb',
            (_) async => const PanScrapedMeta(
              title: '真标题',
              cover: 'https://c/1.jpg',
              poster: 'https://c/1.jpg',
              genres: ['巨乳', '中文字幕'],
              code: 'SSIS-001',
              sourceSite: 'javdb',
            ),
          ),
        },
        cache: PanScrapeMemoryCache(),
        sleeper: (_) async {},
      );
      final outcome = await service.scrape(
        panIdentify('SSIS-001 x.mkv'),
        itemKey: 'pan115|javdb-hit',
      );
      expect(outcome.siteCategory, '巨乳');
      expect(outcome.categoryId, 'coded');
      expect(outcome.meta!.fieldSources['genres'], 'javdb');
    });
  });

  group('落盘门：源站开放词表不被启用集吞（启用集只管真实移动）', () {
    test('源站分类不在预置 13 词里，记录分类照常成立、不冒充文件夹名', () {
      final identity = panIdentify('SSIS-001 x.mkv');
      const meta = PanScrapedMeta(
        title: '真标题',
        cover: 'https://c/1.jpg',
        genres: ['巨乳'],
        fieldSources: {'genres': 'javdb'},
      );
      expect(panSiteCategoryOf(meta), '巨乳');
      final plan = panArchivePlanFor(
        identity: identity,
        meta: meta,
        complete: true,
        enabledCategories: PanScrapeDefaults.defaultEnabledCategories,
      );
      // 本地分类与文件夹口径不变：文件夹仍是定稿名，
      // 源站词只管记录分类展示/分组，不自动成真实文件夹。
      expect(plan.categoryId, 'coded');
      expect(plan.folderName, '有码');
      expect(plan.movable, isTrue);
    });

    test('本地分类未启用 → 只挡真实移动（movable=false）', () {
      final identity = panIdentify('SSIS-001 x.mkv');
      const meta = PanScrapedMeta(
        title: '真标题',
        cover: 'https://c/1.jpg',
        genres: ['巨乳'],
        fieldSources: {'genres': 'javdb'},
      );
      final plan = panArchivePlanFor(
        identity: identity,
        meta: meta,
        complete: true,
        enabledCategories: const {},
      );
      expect(plan.categoryId, 'coded');
      expect(plan.movable, isFalse);
    });
  });

  group('墙面：按源站分类名分组', () {
    PanScrapeCacheRecord rec(int at, String idk, PanScrapedMeta? meta) =>
        PanScrapeCacheRecord(atMs: at, identityKey: idk, meta: meta);

    test('有源站分类按源站名成组（本地组在前、源站组按条数降序）', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|a': rec(
            300,
            'code:AAA-001',
            const PanScrapedMeta(
              title: '甲',
              cover: 'https://c/a.jpg',
              code: 'AAA-001',
              genres: ['巨乳'],
              fieldSources: {'genres': 'javdb'},
            ),
          ),
          'pan115|b': rec(
            200,
            'code:BBB-002',
            const PanScrapedMeta(
              title: '乙',
              cover: 'https://c/b.jpg',
              code: 'BBB-002',
              genres: ['巨乳'],
              fieldSources: {'genres': 'javdb'},
            ),
          ),
          'pan115|c': rec(
            100,
            'code:CCC-003',
            const PanScrapedMeta(
              title: '丙',
              cover: 'https://c/c.jpg',
              code: 'CCC-003',
            ),
          ),
          'pan115|d': rec(
            400,
            'film:ding|2024|',
            const PanScrapedMeta(
              title: '丁',
              cover: 'https://c/d.jpg',
              mediaType: 'movie',
              genres: ['动作'],
              fieldSources: {'genres': 'r18dev'},
            ),
          ),
        },
        providerScope: {'pan115'},
      );
      expect(
        [for (final g in data.groups) g.id],
        ['coded', 'site:巨乳', 'site:动作'],
      );
      expect(data.groups[0].entries.single.itemId, 'c');
      expect(data.groups[1].entries.length, 2);
      expect(data.groups[1].label, '巨乳');
      expect(data.groups[2].entries.single.siteCategory, '动作');
    });

    test('TMDB 来源的 genres 不成源站组（回本地组）', () {
      final data = buildPanMediaWall(
        records: {
          'pan115|a': rec(
            100,
            'film:liu|2019|',
            const PanScrapedMeta(
              title: '流浪地球',
              cover: 'https://c/a.jpg',
              mediaType: 'movie',
              tmdbId: 535167,
              genres: ['动作', '科幻'],
              fieldSources: {'genres': 'tmdb'},
            ),
          ),
        },
        providerScope: {'pan115'},
      );
      expect([for (final g in data.groups) g.id], ['movie']);
    });

    test('panWallCategoryLabel：site: 前缀逐字回名', () {
      expect(panWallCategoryLabel('site:巨乳'), '巨乳');
      expect(panWallCategoryLabel('coded'), '有码');
      expect(panWallCategoryLabel(panMediaWallOtherGroupId), '其他');
    });
  });
}

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this._id, this._handler);
  final String _id;
  final Future<PanScrapedMeta?> Function(PanScrapeContext ctx) _handler;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs[_id]!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) => _handler(ctx);
}
