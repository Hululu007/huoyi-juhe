/// 网盘页顶部细进度条验收（2026-11-29 后台自动批）：
/// 无任务不出现、发现/刮削两阶段文案与真计数、跑完闪现
/// 「刮削完成」后自动收起。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/cloud_drive/cloud_drive_types.dart';
import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_ad_disposal.dart';
import 'package:fqapp/cloud_drive/pan_scrape_auto_queue.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_progress_bar.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this.handler);
  final Future<PanScrapedMeta?> Function(PanScrapeContext) handler;

  @override
  PanScrapeSiteSpec get spec => const PanScrapeSiteSpec(
    id: 'fake',
    name: '假站',
    kinds: {PanScrapeKind.coded, PanScrapeKind.film},
    fields: {'title', 'cover'},
    method: 'api',
  );

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) => handler(ctx);
}

PanScrapeAutoQueue _queue({
  required Completer<void> listerGate,
  required Completer<PanScrapedMeta?> scrapeGate,
}) {
  final d = PanScrapeDefaults.settings;
  final settings = PanScrapeSettings(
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
  return PanScrapeAutoQueue(
    service: PanScrapeService(
      settings: settings,
      adapters: {'fake': _FakeAdapter((_) => scrapeGate.future)},
      cache: PanScrapeMemoryCache(),
      sleeper: (_) async {},
    ),
    lister: (_, _, page) async {
      await listerGate.future;
      return (
        files: const [
          CloudDriveFile(
            id: 'v1',
            name: 'IPX-001.mp4',
            isFolder: false,
            kind: CloudFileKind.video,
            sizeBytes: 100,
            modifiedMs: 1,
          ),
        ],
        hasMore: false,
      );
    },
    rootFolderIdOf: (_) => 'root',
    disposalStore: PanAdDisposalMemoryStore(),
    stateStore: PanAutoQueueMemoryStore(),
    adMover: ({required providerId, required fileId}) async => true,
    adRestorer:
        ({required providerId, required fileId, required targetFolderId}) async =>
            true,
    sleeper: (_) async {},
    nowMs: () => 3000000,
    pageDelay: Duration.zero,
    pageRetryDelay: Duration.zero,
  );
}

void main() {
  testWidgets('无任务不出现；发现→刮削→完成闪现→自动收起', (tester) async {
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    final queue = _queue(listerGate: listerGate, scrapeGate: scrapeGate);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: ''),
        ),
      ),
    );
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);

    // 登录起发现轮：列取被门卡住 → 发现阶段文案
    queue.onLoggedInProviders({'pan115'});
    await tester.pump();
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsOneWidget);
    expect(find.textContaining('正在翻页查找'), findsOneWidget);

    // 列取放行、刮削被门卡住 → 刮削阶段文案与计数
    listerGate.complete();
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.textContaining('正在刮削'), findsOneWidget);
    expect(find.text('0/1'), findsOneWidget);

    // 刮完 → 完成闪现
    scrapeGate.complete(
      const PanScrapedMeta(
        title: '标题',
        cover: 'https://img.example/c.jpg',
        sourceSite: 'fake',
      ),
    );
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    });
    await tester.pump();
    expect(find.textContaining('刮削完成'), findsOneWidget);
    expect(find.text('1/1'), findsOneWidget);

    // 3 秒后自动收起
    await tester.pump(const Duration(seconds: 4));
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);
  });

  testWidgets('聚焦某家时只报那家', (tester) async {
    final listerGate = Completer<void>();
    final scrapeGate = Completer<PanScrapedMeta?>();
    final queue = _queue(listerGate: listerGate, scrapeGate: scrapeGate);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PanScrapeProgressBar(queue: queue, focusProviderId: 'quark'),
        ),
      ),
    );
    queue.onLoggedInProviders({'pan115'});
    await tester.pump();
    // 活动在 pan115，聚焦 quark → 不显示
    expect(find.byKey(const ValueKey('pan-scrape-progress-bar')), findsNothing);
    listerGate.complete();
    scrapeGate.complete(null);
  });
}
