// 网盘刮削记录「认住」修复批（2026-12-04，用户报「已
// 刮削进媒体库的条目过段时间打开又被自动重新刮削」）：
// 正记录不再按龄过期、判定改认源文件指纹、首载单飞不
// 冲存量、容量淘汰负记录优先、记录损坏有标记＋备份＋
// 不静默。本文件逐项钉死新口径。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/cloud_drive/pan_scrape_adapter.dart';
import 'package:fqapp/cloud_drive/pan_scrape_cache.dart';
import 'package:fqapp/cloud_drive/pan_scrape_identify.dart';
import 'package:fqapp/cloud_drive/pan_scrape_models.dart';
import 'package:fqapp/cloud_drive/pan_scrape_service.dart';
import 'package:fqapp/cloud_drive/pan_scrape_settings.dart';

class _FakeAdapter extends PanScrapeAdapter {
  _FakeAdapter(this._id, this._handler);
  final String _id;
  final Future<PanScrapedMeta?> Function(PanScrapeContext ctx) _handler;
  int calls = 0;

  @override
  PanScrapeSiteSpec get spec => panScrapeSiteSpecs[_id]!;

  @override
  Future<PanScrapedMeta?> fetch(PanScrapeContext ctx) {
    calls++;
    return _handler(ctx);
  }
}

PanScrapedMeta _meta() => PanScrapedMeta(
  title: '真标题',
  cover: 'https://img/cover.jpg',
  poster: 'https://img/cover.jpg',
  sourceSite: 'local',
);

PanScrapeService _service({
  required Map<String, PanScrapeAdapter> adapters,
  required PanScrapeCache cache,
  int Function()? nowMs,
}) {
  return PanScrapeService(
    settings: PanScrapeDefaults.settings,
    adapters: adapters,
    cache: cache,
    sleeper: (_) async {},
    nowMs: nowMs,
  );
}

_FakeAdapter _okAdapter() =>
    _FakeAdapter('local', (_) async => _meta());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('正记录认住：跨重启＋超时不重刮', () {
    test('落盘记录换新缓存/服务实例、时钟推 90 天，仍命中不打站', () async {
      SharedPreferences.setMockInitialValues({});
      var now = 1700000000000;
      final adapter = _okAdapter();
      final cacheA = PanScrapePrefsCache(nowMs: () => now);
      final serviceA = _service(
        adapters: {'local': adapter},
        cache: cacheA,
        nowMs: () => now,
      );
      final id = panIdentify('SSIS-001 x.mkv');
      final first = await serviceA.scrape(id, itemKey: 'pan115|pan115:f1');
      expect(first.fromCache, isFalse);
      expect(adapter.calls, 1);

      // 模拟重启：全新缓存实例（同一份落盘数据）＋全新服务。
      now += const Duration(days: 90).inMilliseconds;
      final cacheB = PanScrapePrefsCache(nowMs: () => now);
      final serviceB = _service(
        adapters: {'local': adapter},
        cache: cacheB,
        nowMs: () => now,
      );
      final second = await serviceB.scrape(id, itemKey: 'pan115|pan115:f1');
      expect(second.fromCache, isTrue);
      expect(second.meta?.title, '真标题');
      expect(adapter.calls, 1, reason: '正记录不许按龄过期重刮');
    });

    test('首载单飞：加载未完时并发写不冲存量记录', () async {
      // 存量先落盘两条。
      SharedPreferences.setMockInitialValues({});
      final seed = PanScrapePrefsCache();
      await seed.put('k-old-1', 'code:AAA-001', _meta());
      await seed.put('k-old-2', 'code:AAA-002', _meta());

      // 新实例首载与一笔新写并发：写必须等加载完成，
      // 落盘后三条都在（旧实现空表先行会把存量冲掉）。
      final cache = PanScrapePrefsCache();
      final writing = cache.put('k-new', 'code:AAA-003', _meta());
      final reading = cache.allRecords();
      await Future.wait([writing, reading]);
      final all = await cache.allRecords();
      expect(all.keys, containsAll(['k-old-1', 'k-old-2', 'k-new']));

      // 再换新实例读落盘：三条都还在。
      final reread = await PanScrapePrefsCache().allRecords();
      expect(reread.keys, containsAll(['k-old-1', 'k-old-2', 'k-new']));
    });
  });

  group('指纹判定：源文件真变才放行重刮', () {
    test('指纹相同认住、大小变/时间变重刮、未知不误杀', () async {
      final adapter = _okAdapter();
      final cache = PanScrapeMemoryCache();
      final service = _service(adapters: {'local': adapter}, cache: cache);
      final id = panIdentify('SSIS-001 x.mkv');

      await service.scrape(
        id,
        itemKey: 'k1',
        fileSizeBytes: 100,
        fileModifiedMs: 1000,
      );
      expect(adapter.calls, 1);
      final stored = await cache.byItem('k1');
      expect(stored?.sizeBytes, 100);
      expect(stored?.modifiedMs, 1000);

      final same = await service.scrape(
        id,
        itemKey: 'k1',
        fileSizeBytes: 100,
        fileModifiedMs: 1000,
      );
      expect(same.fromCache, isTrue);
      expect(adapter.calls, 1);

      final sizeChanged = await service.scrape(
        id,
        itemKey: 'k1',
        fileSizeBytes: 200,
        fileModifiedMs: 1000,
      );
      expect(sizeChanged.fromCache, isFalse);
      expect(adapter.calls, 2);

      final mtimeChanged = await service.scrape(
        id,
        itemKey: 'k1',
        fileSizeBytes: 200,
        fileModifiedMs: 2000,
      );
      expect(mtimeChanged.fromCache, isFalse);
      expect(adapter.calls, 3);

      // 调用方拿不到指纹（页面路径）：一律认住。
      final unknown = await service.scrape(id, itemKey: 'k1');
      expect(unknown.fromCache, isTrue);
      expect(adapter.calls, 3);
    });

    test('记录没存指纹（老记录）时，给出指纹也不误杀', () async {
      final adapter = _okAdapter();
      final cache = PanScrapeMemoryCache();
      final service = _service(adapters: {'local': adapter}, cache: cache);
      final id = panIdentify('SSIS-001 x.mkv');
      await service.scrape(id, itemKey: 'k1'); // 无指纹落账
      final withFp = await service.scrape(
        id,
        itemKey: 'k1',
        fileSizeBytes: 555,
        fileModifiedMs: 777,
      );
      expect(withFp.fromCache, isTrue);
      expect(adapter.calls, 1);
    });
  });

  group('容量安全阀：负记录先淘汰、正记录保住', () {
    test('超限时最旧负记录先走，正记录不被挤掉', () async {
      SharedPreferences.setMockInitialValues({});
      var now = 1000;
      final cache = PanScrapePrefsCache(maxEntries: 3, nowMs: () => now);
      await cache.put('neg-old', 'code:NEG-001', null);
      now += 10;
      await cache.put('pos-1', 'code:POS-001', _meta());
      now += 10;
      await cache.put('pos-2', 'code:POS-002', _meta());
      now += 10;
      // 第 4 条触发淘汰：该走最旧的负记录，正记录全留。
      await cache.put('pos-3', 'code:POS-003', _meta());
      final all = await cache.allRecords();
      expect(all.keys, containsAll(['pos-1', 'pos-2', 'pos-3']));
      expect(all.containsKey('neg-old'), isFalse);
      // 身份索引与记录同步：被淘汰的负记录钥匙也清掉。
      expect(await cache.byIdentity('code:NEG-001'), isNull);
      expect(await cache.byIdentity('code:POS-001'), isNotNull);
    });

    test('正记录内：未归档先于已归档被淘汰', () async {
      SharedPreferences.setMockInitialValues({});
      var now = 1000;
      final cache = PanScrapePrefsCache(maxEntries: 3, nowMs: () => now);
      await cache.put('pos-archived', 'code:POS-101', _meta());
      await cache.markArchived('pos-archived', 'movie');
      now += 10;
      await cache.put('pos-plain', 'code:POS-102', _meta());
      now += 10;
      await cache.put('pos-new', 'code:POS-103', _meta());
      now += 10;
      // 第 4 条触发淘汰：无负记录时先走未归档的最旧
      // 正记录（pos-plain），已归档的哪怕更老也保住。
      await cache.put('pos-newer', 'code:POS-104', _meta());
      final all = await cache.allRecords();
      expect(all.containsKey('pos-plain'), isFalse);
      expect(
        all.keys,
        containsAll(['pos-archived', 'pos-new', 'pos-newer']),
      );
    });
  });

  group('容量上限：0＝不限（四端定版「设置无限」对齐）', () {
    test('出厂默认即 0：设置默认与缓存默认双钉', () {
      expect(PanScrapeDefaults.settings.maxCacheEntries, 0);
      expect(PanScrapePrefsCache().maxEntries, 0);
    });

    test('上限 0 时灌入大批记录（正/负/已归档混灌）零淘汰', () async {
      SharedPreferences.setMockInitialValues({});
      var now = 1000;
      // 默认构造（maxEntries 出厂 0）与显式 0 同口径各验一遍。
      for (final cache in [
        PanScrapePrefsCache(nowMs: () => now),
        PanScrapePrefsCache(maxEntries: 0, nowMs: () => now),
      ]) {
        for (var i = 0; i < 120; i++) {
          now += 10;
          // 偶数位放负记录、奇数位放正记录，混灌 120 条。
          await cache.put('k$i', 'code:BULK-$i', i.isEven ? null : _meta());
        }
        await cache.markArchived('k1', 'movie');
        final all = await cache.allRecords();
        expect(all.length, 120, reason: '上限 0 不许按条数丢任何记录');
        expect(await cache.byIdentity('code:BULK-0'), isNotNull);
        expect(await cache.byIdentity('code:BULK-119'), isNotNull);
        SharedPreferences.setMockInitialValues({});
      }
    });
  });

  group('记录损坏：备份＋标记，不静默整表归零', () {
    test('整表坏串：loadError 立标记、坏串进备份键、新记录照常累积', () async {
      SharedPreferences.setMockInitialValues({
        PanScrapePrefsCache.storageKey: 'this is not json {{{',
      });
      final cache = PanScrapePrefsCache();
      final all = await cache.allRecords();
      expect(all, isEmpty);
      expect(cache.loadError, isNotNull);

      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString(PanScrapePrefsCache.corruptBackupKey),
        'this is not json {{{',
        reason: '坏串必须原样备份留证',
      );

      // 损坏不挡使用：新刮记录照常落账读回。
      await cache.put('k1', 'code:AAA-001', _meta());
      expect((await cache.byItem('k1'))?.meta?.title, '真标题');
    });

    test('个别记录损坏：好记录保留、损坏计数进标记', () async {
      SharedPreferences.setMockInitialValues({
        PanScrapePrefsCache.storageKey:
            '{"items":{"good":{"at":1,"idk":"code:AAA-001","meta":null},'
            '"bad":42}}',
      });
      final cache = PanScrapePrefsCache();
      final all = await cache.allRecords();
      expect(all.keys, ['good']);
      expect(cache.loadError, contains('1'));
    });

    test('读得干净时 loadError 为 null', () async {
      SharedPreferences.setMockInitialValues({});
      final cache = PanScrapePrefsCache();
      await cache.put('k1', 'code:AAA-001', _meta());
      final fresh = PanScrapePrefsCache();
      await fresh.allRecords();
      expect(fresh.loadError, isNull);
    });
  });
}
