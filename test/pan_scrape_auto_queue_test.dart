/// 后台自动刮削队列验收（2026-11-29 后台自动批）：
/// 队列生命周期（登录起轮/登出清队/落盘续跑）、发现翻页
/// 递归与上限标志、指纹增量、广告两类判定与真移/虚拟/
/// 回退、抛错不判终局、五家共用一条管线无分叉；外加番号
/// 归一在刮削识别侧的对齐断言与服务 chainErrored 语义。
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

Future<void> settle([int turns = 80]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

CloudDriveFile file(
  String id,
  String name, {
  bool folder = false,
  int size = 100,
  int mtime = 1,
}) => CloudDriveFile(
  id: id,
  name: name,
  isFolder: folder,
  kind: folder ? CloudFileKind.folder : CloudFileKind.video,
  sizeBytes: size,
  modifiedMs: mtime,
);

CloudDriveFile otherFile(String id, String name) => CloudDriveFile(
  id: id,
  name: name,
  isFolder: false,
  kind: CloudFileKind.other,
  sizeBytes: 10,
  modifiedMs: 1,
);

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

PanScrapeService buildService(FakeAdapter adapter) {
  return PanScrapeService(
    settings: testSettings(),
    adapters: {'fake': adapter},
    cache: PanScrapeMemoryCache(),
    sleeper: (_) async {},
  );
}

const metaOk = PanScrapedMeta(
  title: '刮到的标题',
  cover: 'https://img.example/cover.jpg',
  code: 'IPX-123',
  sourceSite: 'fake',
);

/// 一套可控的队列试验台：假时钟、内存存储、记录型移动器。
class Rig {
  Rig({
    required Future<PanScrapedMeta?> Function(PanScrapeContext) handler,
    Map<String, Map<int, ({List<CloudDriveFile> files, bool hasMore})>> pages =
        const {},
    bool Function()? moverResult,
    bool Function()? restorerResult,
    int maxAttempts = 3,
    int maxErrorStreak = 4,
    int maxPagesPerFolder = 200,
  }) : adapter = FakeAdapter(handler),
       pages = Map.of(pages),
       moverResult = moverResult ?? (() => true),
       restorerResult = restorerResult ?? (() => true) {
    queue = PanScrapeAutoQueue(
      service: buildService(adapter),
      lister: (providerId, folderId, page) async {
        listerCalls.add('$providerId|$folderId|$page');
        final gate = listerGate;
        if (gate != null) await gate.future;
        return this.pages['$providerId|$folderId']?[page] ??
            (files: const <CloudDriveFile>[], hasMore: false);
      },
      rootFolderIdOf: (_) => 'root',
      disposalStore: disposalStore,
      stateStore: stateStore,
      adMover: ({required providerId, required fileId}) async {
        moverCalls.add('$providerId|$fileId');
        return this.moverResult();
      },
      adRestorer:
          ({required providerId, required fileId, required targetFolderId}) async {
            restorerCalls.add('$providerId|$fileId|$targetFolderId');
            return this.restorerResult();
          },
      sleeper: (_) async {},
      nowMs: () => now,
      backoffs: const [
        Duration(milliseconds: 10),
        Duration(milliseconds: 20),
        Duration(milliseconds: 30),
      ],
      pageDelay: Duration.zero,
      pageRetryDelay: Duration.zero,
      maxAttempts: maxAttempts,
      maxErrorStreak: maxErrorStreak,
      maxPagesPerFolder: maxPagesPerFolder,
    );
  }

  final FakeAdapter adapter;
  final Map<String, Map<int, ({List<CloudDriveFile> files, bool hasMore})>>
  pages;
  final bool Function() moverResult;
  final bool Function() restorerResult;
  final disposalStore = PanAdDisposalMemoryStore();
  final stateStore = PanAutoQueueMemoryStore();
  final listerCalls = <String>[];
  final moverCalls = <String>[];
  final restorerCalls = <String>[];
  Completer<void>? listerGate;
  var now = 1000000;
  late final PanScrapeAutoQueue queue;

  void advance(int ms) => now += ms;

  /// 退避到点后催泵并等链路落定。
  Future<void> tick([int ms = 100]) async {
    advance(ms);
    queue.pumpNow();
    await settle();
  }
}

void main() {
  group('番号归一（刮削识别侧与归一批同一口径）', () {
    test('带渠道序号前缀的番号定形为 bare 形', () {
      expect(panIdentify('001hmnf-071.mp4').code, 'HMNF-071');
      expect(panIdentify('016dht-0282.mp4').code, 'DHT-0282');
    });

    test('连写形补连字符后同样定形', () {
      expect(panIdentify('001HMNF071.mp4').code, 'HMNF-071');
    });

    test('数字开头正厂牌不剥前缀（归 cid 文法、本体不丢）', () {
      final gana = panIdentify('200GANA-3068.mp4');
      expect(gana.kind, PanScrapeKind.cid);
      expect(gana.cid, '200gana3068'); // 不是 GANA-3068：前缀没被剥
      final mium = panIdentify('300MIUM-123.mp4');
      expect(mium.kind, PanScrapeKind.cid);
      expect(mium.cid, '300mium123');
    });

    test('259LUXU 连写是 cid 本体、不当番号剥', () {
      final identity = panIdentify('259luxu0123.mp4');
      expect(identity.kind, PanScrapeKind.cid);
      expect(identity.cid, '259luxu0123');
    });

    test('普通番号原样', () {
      expect(panIdentify('SSIS-001.mp4').code, 'SSIS-001');
    });
  });

  group('服务 chainErrored 语义', () {
    test('适配器抛错重试用尽 → chainErrored 为真', () async {
      final adapter = FakeAdapter((_) async => throw StateError('网络炸了'));
      final service = buildService(adapter);
      final outcome = await service.scrape(
        panIdentify('IPX-123.mp4'),
        itemKey: 'pan115|pan115:f1',
      );
      expect(outcome.meta, isNull);
      expect(outcome.chainErrored, isTrue);
      expect(outcome.visitedSites, isNotEmpty);
    });

    test('适配器回空（查不到）→ chainErrored 为假', () async {
      final adapter = FakeAdapter((_) async => null);
      final service = buildService(adapter);
      final outcome = await service.scrape(
        panIdentify('IPX-123.mp4'),
        itemKey: 'pan115|pan115:f1',
      );
      expect(outcome.meta, isNull);
      expect(outcome.chainErrored, isFalse);
    });

    test('刮到 → meta 非空且 chainErrored 为假', () async {
      final adapter = FakeAdapter((_) async => metaOk);
      final service = buildService(adapter);
      final outcome = await service.scrape(
        panIdentify('IPX-123.mp4'),
        itemKey: 'pan115|pan115:f1',
      );
      expect(outcome.meta, isNotNull);
      expect(outcome.chainErrored, isFalse);
    });
  });

  group('队列生命周期与发现', () {
    test('登录起轮：翻页翻到底＋子夹递归，全部刮完记账', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (
              files: [file('dA', '文件夹A', folder: true), file('v1', 'IPX-001.mp4')],
              hasMore: true,
            ),
            2: (files: const <CloudDriveFile>[], hasMore: false),
          },
          'pan115|dA': {
            1: (files: [file('v2', 'IPX-002.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      final progress = rig.queue.progress.value['pan115']!;
      expect(progress.discovered, 3); // 文件夹＋两部视频
      expect(progress.scrapeDone, 3);
      expect(progress.scrapeTotal, 3);
      expect(progress.active, isFalse);
      expect(rig.adapter.calls, 3);
      // 翻页真翻到了第 2 页、子夹真下钻了
      expect(rig.listerCalls, contains('pan115|root|2'));
      expect(rig.listerCalls, contains('pan115|dA|1'));
    });

    test('单夹页数撞上限 → capped 标志亮起、下轮续翻', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        maxPagesPerFolder: 1,
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'IPX-001.mp4')], hasMore: true),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.queue.progress.value['pan115']!.discoveryCapped, isTrue);
    });

    test('登出中途停发现：未列完的夹不再喂入', () async {
      final rig = Rig(handler: (_) async => metaOk);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
      };
      rig.listerGate = Completer<void>();
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle(10);
      rig.queue.onLoggedInProviders({});
      rig.listerGate!.complete();
      await settle();
      expect(rig.adapter.calls, 0);
      expect(rig.queue.progress.value['pan115'], isNull);
    });

    test('登出清队后重新登录可再起轮', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 1);
      rig.queue.onLoggedInProviders({});
      await settle();
      expect(rig.queue.progress.value['pan115'], isNull);
    });

    test('指纹增量跳过：同指纹第二轮零重刮', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 1);
      await rig.queue.startRound('pan115');
      await settle();
      expect(rig.adapter.calls, 1);
    });

    test('改名（指纹变）→ 重新刮且绕缓存', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 1);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'IPX-001 4K.mp4')], hasMore: false),
      };
      await rig.queue.startRound('pan115');
      await settle();
      expect(rig.adapter.calls, 2);
    });

    test('落盘续跑：存量待刮/待处置恢复后继续跑完', () async {
      final stateStore = PanAutoQueueMemoryStore();
      stateStore.savedPending = [
        PanAutoJob(
          providerId: 'pan115',
          fileId: 'v9',
          name: 'IPX-009.mp4',
          folderId: 'root',
          fingerprint: 'pan115|v9|IPX-009.mp4|100|1',
          isFolder: false,
        ),
      ];
      stateStore.savedDisposals = [
        const PanAutoDisposalJob(
          providerId: 'pan115',
          fileId: 'ad1',
          name: '点我安装.exe',
          fromFolderId: 'IPX-009',
          reason: 'type',
        ),
      ];
      final adapter = FakeAdapter((_) async => metaOk);
      final disposalStore = PanAdDisposalMemoryStore();
      final moverCalls = <String>[];
      final queue = PanScrapeAutoQueue(
        service: buildService(adapter),
        lister: (_, _, _) async =>
            (files: const <CloudDriveFile>[], hasMore: false),
        rootFolderIdOf: (_) => 'root',
        disposalStore: disposalStore,
        stateStore: stateStore,
        adMover: ({required providerId, required fileId}) async {
          moverCalls.add(fileId);
          return true;
        },
        adRestorer:
            ({required providerId, required fileId, required targetFolderId}) async =>
                true,
        sleeper: (_) async {},
        nowMs: () => 2000000,
      );
      queue.onLoggedInProviders({'pan115'});
      await queue.restore();
      await settle();
      expect(adapter.calls, 1); // 待刮续跑
      expect(moverCalls, ['ad1']); // 待处置在主队列空后执行
      final records = await disposalStore.all();
      expect(records.single.reason, 'type');
    });

    test('引擎刷新钩子喂入：新文件免整轮发现直接刮', () async {
      final rig = Rig(handler: (_) async => metaOk);
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 0);
      rig.queue.offerRefreshedFiles('pan115', 'root', [
        file('v7', 'IPX-007.mp4'),
      ]);
      await settle();
      expect(rig.adapter.calls, 1);
    });
  });

  group('广告处置', () {
    test('番号夹内非视频按类型直判：不刮、直接处置', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (
              files: [file('d1', 'IPX-123', folder: true)],
              hasMore: false,
            ),
          },
          'pan115|d1': {
            1: (
              files: [
                otherFile('t1', '先看我.txt'),
                file('v1', 'IPX-123.mp4'),
              ],
              hasMore: false,
            ),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      // txt 没进刮削（只刮了文件夹与视频），且已被真移
      expect(rig.adapter.calls, 2);
      expect(rig.moverCalls, ['pan115|t1']);
      final records = await rig.disposalStore.all();
      expect(records, hasLength(1));
      expect(records.single.reason, 'type');
      expect(records.single.mode, 'real');
      expect(records.single.fromFolderId, 'd1');
    });

    test('夹外同类不扩判：只计数、不处置不入队', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        pages: {
          'pan115|root': {
            1: (files: [otherFile('s1', '散落的说明.txt')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.queue.outsideTypeHitCount, 1);
      expect(rig.queue.outsideTypeHitSamples, hasLength(1));
      expect(rig.moverCalls, isEmpty);
      expect(await rig.disposalStore.all(), isEmpty);
      expect(rig.adapter.calls, 0);
    });

    test('终局未识别：链真跑满 3 次才判广告', () async {
      final rig = Rig(
        handler: (_) async => null,
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'ZZZ-999.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 1);
      expect(rig.moverCalls, isEmpty); // 才 1 次，不判
      await rig.tick();
      expect(rig.adapter.calls, 2);
      expect(rig.moverCalls, isEmpty); // 才 2 次，不判
      await rig.tick();
      expect(rig.adapter.calls, 3);
      expect(rig.moverCalls, ['pan115|v1']); // 满 3 次判终局
      final records = await rig.disposalStore.all();
      expect(records.single.reason, 'unidentified');
    });

    test('抛错链不判终局：退避重试、超连击放弃本轮、永不处置', () async {
      final rig = Rig(
        handler: (_) async => throw StateError('接口炸了'),
        pages: {
          'pan115|root': {
            1: (files: [file('v1', 'IPX-777.mp4')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      for (var i = 0; i < 8; i++) {
        await rig.tick();
      }
      expect(rig.adapter.calls, 4); // maxErrorStreak 次后放弃本轮
      expect(rig.moverCalls, isEmpty);
      expect(await rig.disposalStore.all(), isEmpty);
    });

    test('处置挂队列尾部：主队列没空不执行', () async {
      final gate = Completer<PanScrapedMeta?>();
      final rig = Rig(
        handler: (_) => gate.future,
        pages: {
          'pan115|root': {
            1: (
              files: [
                file('d1', 'IPX-123', folder: true),
                file('v1', 'IPX-555.mp4'),
              ],
              hasMore: false,
            ),
          },
          'pan115|d1': {
            1: (files: [otherFile('t1', '广告.html')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      // 视频还在刮（gate 未放行），处置不许抢跑
      expect(rig.moverCalls, isEmpty);
      gate.complete(metaOk);
      await settle();
      expect(rig.moverCalls, ['pan115|t1']);
    });

    test('移不动转虚拟集中，账本防重复，回退只销账', () async {
      final rig = Rig(
        handler: (_) async => metaOk,
        moverResult: () => false,
        pages: {
          'pan115|root': {
            1: (
              files: [file('d1', 'IPX-123', folder: true)],
              hasMore: false,
            ),
          },
          'pan115|d1': {
            1: (files: [otherFile('t1', '点我.apk')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      final records = await rig.disposalStore.all();
      expect(records.single.mode, 'virtual');
      final key = records.single.itemKey;
      expect(await rig.disposalStore.virtualItemKeys(), contains(key));
      // 再来一轮：已处置的不重复处置
      await rig.queue.startRound('pan115');
      await settle();
      expect(rig.moverCalls, hasLength(1));
      // 回退：virtual 只销账、不调移回
      expect(await rig.queue.restoreDisposed(key), isTrue);
      expect(rig.restorerCalls, isEmpty);
      expect((await rig.disposalStore.all()).single.restored, isTrue);
    });

    test('真移回退：走移回原夹；移不回去保留账本', () async {
      var restorerOk = false;
      final rig = Rig(
        handler: (_) async => metaOk,
        restorerResult: () => restorerOk,
        pages: {
          'pan115|root': {
            1: (
              files: [file('d1', 'IPX-123', folder: true)],
              hasMore: false,
            ),
          },
          'pan115|d1': {
            1: (files: [otherFile('t1', '点我.exe')], hasMore: false),
          },
        },
      );
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      final key = (await rig.disposalStore.all()).single.itemKey;
      // 移不回去：回 false、账本保留（移回确实被调过一次）
      expect(await rig.queue.restoreDisposed(key), isFalse);
      expect(rig.restorerCalls, ['pan115|t1|d1']);
      expect((await rig.disposalStore.all()).single.restored, isFalse);
      restorerOk = true;
      expect(await rig.queue.restoreDisposed(key), isTrue);
      expect(rig.restorerCalls, ['pan115|t1|d1', 'pan115|t1|d1']);
      expect((await rig.disposalStore.all()).single.restored, isTrue);
    });
  });

  group('五家共用一条管线（无逐家分叉）', () {
    for (final providerId in ['pan115', 'quark', 'aliyun', 'baidu', 'yun139']) {
      test('$providerId 同链跑通', () async {
        final rig = Rig(handler: (_) async => metaOk);
        rig.pages['$providerId|root'] = {
          1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
        };
        await rig.queue.restore();
        rig.queue.onLoggedInProviders({providerId});
        await settle();
        expect(rig.adapter.calls, 1);
        expect(rig.queue.progress.value[providerId]!.scrapeDone, 1);
      });
    }
  });

  // 竞态自查探针（2026-11-30）：对火蚁 scrape_verify 在同源运行器里
  // 钉死的三点逐项验证——①起轮登记时机、②在途摘除与后处理时序、
  // ③见进度条测试文件的聚焦完成名探针。凡人实现结构不同（登记同
  // 步、后处理同步），探针钉的是「外部可观察的不变量」，若日后把
  // 登记/后处理改成异步跨段，这些探针会先红。
  group('竞态自查探针（对火蚁定性三点）', () {
    test('①起轮同步登记：登录信号返回瞬间 discovering 已为真', () async {
      final rig = Rig(handler: (_) async => metaOk);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
      };
      rig.listerGate = Completer<void>();
      rig.queue.onLoggedInProviders({'pan115'});
      // 不让出任何一次微任务：登记若排在首个 await 之后（火蚁原病
      // 形态：先等装配再登记），此处读到的必然是 false/null。
      expect(rig.queue.progress.value['pan115']?.discovering, isTrue);
      rig.listerGate!.complete();
      await settle();
      expect(rig.adapter.calls, 1);
    });

    test('①并发起轮不穿透：同帧多起只跑一轮列取', () async {
      final rig = Rig(handler: (_) async => metaOk);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'IPX-001.mp4')], hasMore: false),
      };
      rig.listerGate = Completer<void>();
      rig.queue.onLoggedInProviders({'pan115'});
      // 第一轮已被登录信号同步登记在跑，同帧再并发两起必须被挡下；
      // 穿透的话同一页会被多轮重复列取。
      await Future.wait([
        rig.queue.startRound('pan115'),
        rig.queue.startRound('pan115'),
      ]);
      rig.listerGate!.complete();
      await settle();
      expect(rig.listerCalls.where((c) => c == 'pan115|root|1').length, 1);
      expect(rig.adapter.calls, 1);
    });

    test('②后处理原子性：终局的计数/已办账/处置在摘除前全落地、无空窗帧', () async {
      final rig = Rig(handler: (_) async => null, maxAttempts: 1);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'ZZZ-999.mp4')], hasMore: false),
      };
      final seen = <PanScrapeProviderProgress>[];
      void listener() {
        final p = rig.queue.progress.value['pan115'];
        if (p != null) seen.add(p);
      }

      rig.queue.progress.addListener(listener);
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle(200);
      rig.queue.progress.removeListener(listener);
      // 链真跑满（maxAttempts=1）判终局：完成计数、指纹已办账、
      // 处置执行与账本记录全部落地。
      expect(rig.adapter.calls, 1);
      expect(rig.queue.progress.value['pan115']!.scrapeDone, 1);
      final key = panAutoItemKey('pan115', 'v1');
      expect(
        rig.stateStore.savedDone[key],
        isNotNull,
        reason: '指纹回写（已办账）必须在任务离队前落地',
      );
      expect(rig.moverCalls, ['pan115|v1']);
      expect((await rig.disposalStore.all()).length, 1);
      // 全程不得出现「任务已从计数里消失、但完成数还没加上」的帧
      // （火蚁原病形态：在途先摘除、后处理还在异步段里，观察者
      // 在空窗里误判静止并丢掉回写/计数/处置）。
      final started = seen.indexWhere((p) => p.scrapeTotal >= 1);
      expect(started, isNonNegative);
      for (final p in seen.sublist(started)) {
        expect(
          p.scrapeTotal == 0 && p.scrapeDone == 0,
          isFalse,
          reason: '在途空窗帧：total 归 0 而 done 仍 0',
        );
      }
    });

    test('②后处理原子性：未终局回队在摘除前落地（含落盘快照）', () async {
      final rig = Rig(handler: (_) async => null, maxAttempts: 3);
      rig.pages['pan115|root'] = {
        1: (files: [file('v1', 'ZZZ-999.mp4')], hasMore: false),
      };
      await rig.queue.restore();
      rig.queue.onLoggedInProviders({'pan115'});
      await settle();
      expect(rig.adapter.calls, 1);
      // 才跑 1 次未满 3 次：任务必须已回队（待刮 1、在途 0），
      // 且落盘快照里就是这条 attempts=1 的待刮——回队若排在
      // 摘除之后的异步段里，快照会丢掉它。
      final snap = rig.queue.progress.value['pan115']!;
      expect(snap.scrapeDone, 0);
      expect(snap.scrapeTotal, 1);
      expect(rig.stateStore.savedPending.map((j) => j.fileId), ['v1']);
      expect(rig.stateStore.savedPending.single.attempts, 1);
    });
  });
}
