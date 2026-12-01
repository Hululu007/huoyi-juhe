/// 刮削重做批验收（2026-12-01 用户令，火蚁同口径同步）：
/// 分类证据制（无证据不许默认电视剧）、容器/分类夹不
/// 生成作品、自拍一等分型、国产成人不落电视剧/未识别、
/// 豆瓣认领门槛、代次清扫三类作废与正路保留、队列容
/// 器拦截与手动清理重刮、红线（全程零网盘文件操作）。
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapters_impl.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_archive.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';
import 'package:fqapp/cloud_drive/pan_scrape_sweep.dart';

Future<void> settle([int turns = 200]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

PanScrapedMeta meta({
  String title = '标题',
  String cover = 'https://img.example/c.jpg',
  String releaseDate = '',
  String sourceSite = '',
  int tmdbId = 0,
  String mediaType = '',
  String code = '',
}) => PanScrapedMeta(
  title: title,
  cover: cover,
  releaseDate: releaseDate,
  sourceSite: sourceSite,
  tmdbId: tmdbId,
  mediaType: mediaType,
  code: code,
);

void main() {
  group('分类证据制：无证据不许默认电视剧/电影', () {
    test('裸尾数集号（弱猜测）不再单独标电视剧', () {
      // 「海底总动员 2」：解析靠尾数猜出「第 2 集」，旧
      // 口径据此标电视剧；新口径无证据归未识别。
      final m = meta(title: '海底总动员2', sourceSite: 'douban');
      expect(panClassify(panIdentify('海底总动员 2.mkv'), m), 'unidentified');
    });

    test('强集数形态仍是电视剧证据', () {
      final m = meta();
      expect(panClassify(panIdentify('某剧 第05集.mp4'), m), 'tv');
      expect(panClassify(panIdentify('某剧 S01E05.mp4'), m), 'tv');
      expect(panClassify(panIdentify('某剧 EP05.mp4'), m), 'tv');
    });

    test('站点直给媒体类型是站点识别证据', () {
      final tvMeta = meta(mediaType: 'tv', sourceSite: 'tmdb');
      expect(panClassify(panIdentify('随便什么.mkv'), tvMeta), 'tv');
      final movieMeta = meta(mediaType: 'movie', sourceSite: 'tmdb');
      expect(panClassify(panIdentify('随便什么.mkv'), movieMeta), 'movie');
    });

    test('只有剧名（豆瓣松散命中）不再默认电影', () {
      final m = meta(title: '某片', sourceSite: 'douban');
      expect(panClassify(panIdentify('某片.mkv'), m), 'unidentified');
    });

    test('TMDB 编号仍是电影证据（旧记录兼容）', () {
      final m = meta(tmdbId: 42, sourceSite: 'tmdb');
      expect(panClassify(panIdentify('某片.mkv'), m), 'movie');
    });
  });

  group('自拍分型与国产成人', () {
    test('自拍证据 → 国产分型＋自拍标记 → 分类自拍', () {
      final identity = panIdentify('国产自拍 小王日常.mp4');
      expect(identity.kind, PanScrapeKind.domestic);
      expect(identity.selfShot, isTrue);
      expect(panClassify(identity, meta()), 'self_shot');
    });

    test('厂牌＋自拍 → 自拍（更具体者优先）', () {
      final identity = panIdentify('糖心 自拍日常.mp4');
      expect(identity.selfShot, isTrue);
      expect(panClassify(identity, meta()), 'self_shot');
    });

    test('国产成人无番号 → 国产成人，不落电视剧/未识别', () {
      final identity = panIdentify('麻豆传媒 新作故事.mp4');
      expect(identity.kind, PanScrapeKind.domestic);
      expect(panClassify(identity, meta()), 'domestic_adult');
    });

    test('无番号国产的稳定钥匙按标题分，不共用空钥匙', () {
      final a = panIdentify('麻豆传媒 甲.mp4');
      final b = panIdentify('麻豆传媒 乙.mp4');
      expect(a.stableKey, startsWith('dom:'));
      expect(a.stableKey, isNot(b.stableKey));
    });
  });

  group('容器/分类夹名判定', () {
    test('分类词与拼合分类词都是容器名', () {
      for (final name in ['全部', '高清有码', '电视剧', '国产成人', '全部 2024', '动画']) {
        expect(panIsContainerFolderName(name), isTrue, reason: name);
      }
    });

    test('正经作品名不误伤', () {
      for (final name in ['庆余年', '高清有码的故事', 'SSIS-001', '我的收藏', '国产剧']) {
        expect(panIsContainerFolderName(name), isFalse, reason: name);
      }
    });
  });

  group('豆瓣认领门槛', () {
    PanScrapeContext ctxFor(String name, String body) => PanScrapeContext(
      identity: panIdentify(name),
      settings: PanScrapeDefaults.settings,
      deps: PanScrapeDeps(httpGet: (url, {headers}) async => body),
    );

    test('首条建议标题对不上 → 不认领（堵容器夹编造）', () async {
      final body = jsonEncode([
        {'title': '庆余年', 'year': '2019', 'img': 'https://x/1.jpg'},
      ]);
      final result = await PanDoubanAdapter().fetch(ctxFor('高清有码', body));
      expect(result, isNull);
    });

    test('标题对得上才认领，年份对上优先', () async {
      final body = jsonEncode([
        {'title': '流浪地球2', 'year': '2023', 'img': 'https://x/2.jpg'},
        {'title': '流浪地球', 'year': '2019', 'img': 'https://x/1.jpg'},
      ]);
      final result = await PanDoubanAdapter().fetch(
        ctxFor('流浪地球 2019.mkv', body),
      );
      expect(result, isNotNull);
      expect(result!.title, '流浪地球');
      expect(result.releaseDate, '2019');
    });
  });

  group('代次清扫', () {
    Future<void> seed(
      PanScrapeMemoryCache cache,
      String itemKey,
      String identityKey,
      PanScrapedMeta? m, {
      String fileName = '',
    }) async {
      await cache.put(itemKey, identityKey, m, fileName: fileName);
      final record = await cache.byItem(itemKey);
      // put 盖当代代次；清扫验的是旧代次记录，拨回 0 代。
      await cache.replaceRecord(
        itemKey,
        record!.withMetaAndGen(m, 0),
      );
    }

    test('三类作废命中、正路成人全保留、负记录保留', () async {
      final cache = PanScrapeMemoryCache();
      // 正路成人（番号＋站点）：有码/FC2/素人 cid/国产
      // 厂牌/自拍/无番号国产——全保留。
      await seed(cache, 'p|p:f1', 'code:SSIS-001', meta(code: 'SSIS-001'),
          fileName: 'SSIS-001 x.mp4');
      await seed(cache, 'p|p:f2', 'code:FC2-PPV-123456', meta(),
          fileName: 'FC2-PPV-123456.mp4');
      await seed(cache, 'p|p:f3', 'cid:259luxu0123', meta(),
          fileName: '259luxu0123.mp4');
      await seed(cache, 'p|p:f4', 'code:XK-9527', meta(),
          fileName: '星空传媒 XK-9527 故事.mp4');
      await seed(cache, 'p|p:f5', 'dom:国产自拍小王', meta(),
          fileName: '国产自拍 小王.mp4');
      await seed(cache, 'p|p:f6', 'dom:麻豆传媒新作', meta(),
          fileName: '麻豆传媒 新作.mp4');
      // 作废①：弱猜测电视剧（豆瓣松散命中、无站点证据）。
      await seed(cache, 'p|p:w1', 'film:海底总动员||',
          meta(title: '海底总动员2', releaseDate: '2016', sourceSite: 'douban'),
          fileName: '海底总动员 2.mkv');
      // 作废②：容器夹伪作品（还编了 2020 年份）。
      await seed(cache, 'p|p:c1', 'film:高清有码|2020|',
          meta(title: '无关剧集', releaseDate: '2020', sourceSite: 'douban'),
          fileName: '高清有码');
      // 作废③：分类站得住（强集数形态）但年份是文件名
      // 瞎猜同值、无站点佐证 → 只清年份、记录保留。
      await seed(cache, 'p|p:y1', 'film:庆余年|2019|',
          meta(title: '庆余年', releaseDate: '2019', sourceSite: 'douban'),
          fileName: '庆余年 第05集 2019.mkv');
      // 作废①附带：无名可审的影视正记录。
      await seed(cache, 'p|p:u1', 'film:某某||', meta());
      // 负记录：保留。
      await seed(cache, 'p|p:n1', 'code:ABF-123', null,
          fileName: 'ABF-123.mp4');
      // 站点证据在手的影视记录：保留（年份是站点给的，
      // 与文件名同值也不清）。
      await seed(cache, 'p|p:s1', 'film:流浪地球|2019|',
          meta(title: '流浪地球', releaseDate: '2019', tmdbId: 9,
              mediaType: 'movie', sourceSite: 'tmdb'),
          fileName: '流浪地球 2019.mkv');

      final invalidated = <String>[];
      final report = await panSweepScrapeRecords(
        cache: cache,
        onInvalidated: invalidated.add,
      );

      expect(report.invalidatedNoEvidence, 1);
      expect(report.containerDeleted, 1);
      expect(report.invalidatedUnauditable, 1);
      expect(report.yearCleared, 1);
      expect(report.negativesKept, 1);
      expect(report.kept, 7); // 6 条成人正路＋1 条站点证据影视
      expect(invalidated, containsAll(['p|p:w1', 'p|p:c1', 'p|p:u1']));
      expect(invalidated, isNot(contains('p|p:f1')));
      expect(invalidated, isNot(contains('p|p:f5')));

      // 作废的删干净；保留的盖新代次；清年份的只清字段。
      expect(await cache.byItem('p|p:w1'), isNull);
      expect(await cache.byItem('p|p:c1'), isNull);
      expect(await cache.byItem('p|p:u1'), isNull);
      final keptCoded = await cache.byItem('p|p:f1');
      expect(keptCoded, isNotNull);
      expect(keptCoded!.gen, panScrapeRulesGeneration);
      final yearCleared = await cache.byItem('p|p:y1');
      expect(yearCleared, isNotNull);
      expect(yearCleared!.meta!.releaseDate, '');
      expect(yearCleared.meta!.title, '庆余年');
      expect(yearCleared.gen, panScrapeRulesGeneration);
      final siteKept = await cache.byItem('p|p:s1');
      expect(siteKept!.meta!.releaseDate, '2019');
    });

    test('当代记录自动清扫跳过；强制清扫重审仍站得住', () async {
      final cache = PanScrapeMemoryCache();
      await cache.put('p|p:w1', 'film:海底总动员||',
          meta(title: '海底总动员2', sourceSite: 'douban'),
          fileName: '海底总动员 2.mkv');
      // put 已盖当代代次：自动口径跳过。
      final auto = await panSweepScrapeRecords(cache: cache);
      expect(auto.alreadyCurrent, 1);
      expect(await cache.byItem('p|p:w1'), isNotNull);
      // 手动强制：重审后作废。
      final forced = await panSweepScrapeRecords(cache: cache, force: true);
      expect(forced.invalidatedNoEvidence, 1);
      expect(await cache.byItem('p|p:w1'), isNull);
    });
  });

  group('队列：容器拦截与清理重刮', () {
    late PanScrapeMemoryCache cache;
    late FakeAdapter adapter;
    late PanScrapeAutoQueue queue;
    late PanAdDisposalMemoryStore disposalStore;
    late PanAutoQueueMemoryStore stateStore;
    final moverCalls = <String>[];
    final restorerCalls = <String>[];
    final scrapedNames = <String>[];
    var now = 1000000;

    CloudDriveFile file(String id, String name, {bool folder = false}) =>
        CloudDriveFile(
          id: id,
          name: name,
          isFolder: folder,
          kind: folder ? CloudFileKind.folder : CloudFileKind.video,
          sizeBytes: 100,
          modifiedMs: 1,
        );

    PanScrapeAutoQueue buildQueue(
      Map<String, Map<int, ({List<CloudDriveFile> files, bool hasMore})>>
      pages,
    ) {
      adapter = FakeAdapter((ctx) async {
        scrapedNames.add(ctx.identity.rawName);
        return const PanScrapedMeta(
          title: '刮到的标题',
          cover: 'https://img.example/c.jpg',
          mediaType: 'movie',
          sourceSite: 'fake',
        );
      });
      final settings = testSettings();
      final service = PanScrapeService(
        settings: settings,
        adapters: {'fake': adapter},
        cache: cache,
        sleeper: (_) async {},
      );
      return PanScrapeAutoQueue(
        service: service,
        lister: (providerId, folderId, page) async =>
            pages['$providerId|$folderId']?[page] ??
            (files: const <CloudDriveFile>[], hasMore: false),
        rootFolderIdOf: (_) => 'root',
        disposalStore: disposalStore,
        stateStore: stateStore,
        adMover: ({required providerId, required fileId}) async {
          moverCalls.add('$providerId|$fileId');
          return true;
        },
        adRestorer: (
            {required providerId,
            required fileId,
            required targetFolderId}) async {
          restorerCalls.add('$providerId|$fileId');
          return true;
        },
        sleeper: (_) async {},
        nowMs: () => now,
        pageDelay: Duration.zero,
        pageRetryDelay: Duration.zero,
        pageRestDuration: Duration.zero,
      );
    }

    setUp(() {
      cache = PanScrapeMemoryCache();
      disposalStore = PanAdDisposalMemoryStore();
      stateStore = PanAutoQueueMemoryStore();
      moverCalls.clear();
      restorerCalls.clear();
      scrapedNames.clear();
    });

    test('分类夹（名字判定）不入刮队、夹内文件照常刮', () async {
      queue = buildQueue({
        'pan115|root': {
          1: (
            files: [
              file('fq', '全部', folder: true),
              file('v1', 'SSIS-001 a.mp4'),
            ],
            hasMore: false,
          ),
        },
        'pan115|fq': {
          1: (files: [file('v2', 'IPX-123 b.mp4')], hasMore: false),
        },
      });
      await queue.restore();
      queue.onLoggedInProviders({'pan115'});
      await settle();

      expect(scrapedNames, isNot(contains('全部')));
      expect(await cache.byItem(panAutoItemKey('pan115', 'fq')), isNull);
      expect(await cache.byItem(panAutoItemKey('pan115', 'v1')), isNotNull);
      expect(await cache.byItem(panAutoItemKey('pan115', 'v2')), isNotNull);
      // 红线：全程没有任何网盘文件移动/回退。
      expect(moverCalls, isEmpty);
      expect(restorerCalls, isEmpty);
    });

    test('只有子夹没视频的文件夹（内容判定）记录被删', () async {
      queue = buildQueue({
        'pan115|root': {
          1: (files: [file('fc', '我的收藏', folder: true)], hasMore: false),
        },
        'pan115|fc': {
          1: (files: [file('sub', '子夹', folder: true)], hasMore: false),
        },
        'pan115|sub': {
          1: (files: [file('v9', 'ABF-123 c.mp4')], hasMore: false),
        },
      });
      await queue.restore();
      queue.onLoggedInProviders({'pan115'});
      await settle();

      // 「我的收藏」按名刮过一次，但列全确认是容器后
      // 记录被删；子夹里的视频照常有记录。
      expect(await cache.byItem(panAutoItemKey('pan115', 'fc')), isNull);
      expect(await cache.byItem(panAutoItemKey('pan115', 'v9')), isNotNull);
      expect(moverCalls, isEmpty);
      expect(restorerCalls, isEmpty);
    });

    test('启动自动清扫＋失效回队列重刮（新规矩），全程不动文件', () async {
      final weakKey = panAutoItemKey('pan115', 'w1');
      final weakFile = file('w1', '海底总动员 2.mkv');
      await cache.put(
        weakKey,
        'film:海底总动员||',
        meta(title: '海底总动员2', sourceSite: 'douban'),
        fileName: '海底总动员 2.mkv',
      );
      final seeded = await cache.byItem(weakKey);
      await cache.replaceRecord(weakKey, seeded!.withMetaAndGen(seeded.meta, 0));
      await stateStore.save(
        pending: const [],
        disposals: const [],
        organizes: const [],
        done: {weakKey: panAutoFingerprint('pan115', weakFile)},
      );
      queue = buildQueue({
        'pan115|root': {
          1: (files: [weakFile], hasMore: false),
        },
      });
      await queue.restore();
      // 启动清扫已把弱猜测记录作废。
      expect(queue.lastSweepReport, isNotNull);
      expect(queue.lastSweepReport!.invalidatedNoEvidence, 1);
      expect(await cache.byItem(weakKey), isNull);

      queue.onLoggedInProviders({'pan115'});
      await settle();
      // 指纹被清 → 重新入队 → 按新规重刮落新记录。
      final rescraped = await cache.byItem(weakKey);
      expect(rescraped, isNotNull);
      expect(rescraped!.gen, panScrapeRulesGeneration);
      expect(rescraped.meta!.mediaType, 'movie');

      // 手动再清一轮：新记录站得住，零作废。
      final report = await queue.purgeMisjudgedAndRescrape();
      expect(report.invalidated, 0);
      await settle();
      expect(await cache.byItem(weakKey), isNotNull);

      // 红线：清理/重刮全程没有移动/回退任何网盘文件，
      // 也没有产生广告处置。
      expect(moverCalls, isEmpty);
      expect(restorerCalls, isEmpty);
      expect(await disposalStore.all(), isEmpty);
    });
  });
}

/// 假适配器（与既有刮削测试同形）：记录调用、回固定元
/// 数据。
class FakeAdapter extends PanScrapeAdapter {
  FakeAdapter(this.handler);

  final Future<PanScrapedMeta?> Function(PanScrapeContext ctx) handler;
  var calls = 0;

  @override
  PanScrapeSiteSpec get spec => const PanScrapeSiteSpec(
    id: 'fake',
    name: '假站',
    kinds: {
      PanScrapeKind.coded,
      PanScrapeKind.uncensored,
      PanScrapeKind.fc2,
      PanScrapeKind.cid,
      PanScrapeKind.film,
      PanScrapeKind.domestic,
    },
    fields: {'title', 'cover'},
    method: 'api',
  );

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) {
    calls++;
    return handler(ctx);
  }
}

PanScrapeSettings testSettings() {
  final d = PanScrapeDefaults.settings;
  return PanScrapeSettings(
    autoScrape: d.autoScrape,
    adultChainEnabled: d.adultChainEnabled,
    chains: const {
      'coded': ['fake'],
      'uncensored': ['fake'],
      'fc2': ['fake'],
      'cid': ['fake'],
      'film': ['fake'],
      'domestic': ['fake'],
    },
    enabledSites: const {'fake'},
    fieldPriority: d.fieldPriority,
    siteRate: const {
      'fake': (minInterval: Duration.zero, maxRetries: 0),
    },
    successNeedsCoverAndTitle: d.successNeedsCoverAndTitle,
    preferHdCover: d.preferHdCover,
    preferVerticalPoster: d.preferVerticalPoster,
    cacheTtl: d.cacheTtl,
    negativeCacheTtl: d.negativeCacheTtl,
    maxCacheEntries: d.maxCacheEntries,
    concurrency: d.concurrency,
    perPageCap: d.perPageCap,
    tmdbLanguage: d.tmdbLanguage,
    javdbCookie: d.javdbCookie,
    javdbImageCdnRewrite: d.javdbImageCdnRewrite,
    enabledCategories: d.enabledCategories,
    archiveViewEnabled: d.archiveViewEnabled,
    realMoveEnabled: d.realMoveEnabled,
  );
}
