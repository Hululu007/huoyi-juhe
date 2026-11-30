// 进库缓存本体测试（2026-11-25 批，2026-11-30 整搬续办
// 收口）：缓存本体单测——指纹、TTL、8 key 上限、clear。
// 原页面级四例（第二次进库不重查/刷新/State 保活/滚到
// 底）断言凡人旧 nvku 页首页数据流，整搬换代后退役，
// 理由见 main 内注记；现行落盘缓存口径由
// actress_list_cache_test 覆盖。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_models.dart';
import 'package:fqapp/actress/actress_nvku_cache.dart';


void main() {
  group('NvkuEntryCache 本体', () {
    test('dbStamp：不存在的文件回缺失哨兵', () {
      // 移植版哨兵形态：空路径回空串，缺失文件回
      // '0|-1|0'（长度 0、mtime -1、wal 0 的拼串）——同为
      // 稳定缺失标记，文件出现后戳必变（凡人基点回空串，
      // 形态随实现换代，语义不变）。
      expect(NvkuEntryCache.dbStamp(''), '');
      expect(
        NvkuEntryCache.dbStamp('/no/such/file/女优库.db'),
        '0|-1|0',
      );
    });

    test('文件夹/标签/分类/作品：存取 + clear 全清', () {
      NvkuEntryCache.clearForTest();
      const stamp = '123|456';
      NvkuEntryCache.putFolders(
        stamp,
        folders: const [('成人影片', 3)],
        covers: const {'成人影片': 'https://example.test/a.jpg'},
      );
      NvkuEntryCache.putTags(
        stamp,
        strict: true,
        value: (key: 'video_tag.tag_name', values: const [('中文字幕', 3)]),
      );
      NvkuEntryCache.putSiteCategories(
        'nvku',
        const [CatalogCategory('c0', '有码 · 100')],
        offline: false,
      );
      NvkuEntryCache.putLocalCategories(
        stamp,
        const [CatalogCategory('new', '最新作品 · 6')],
      );
      NvkuEntryCache.putMainCategories(
        stamp,
        const [CatalogCategory('main:有码', '有码 · 100')],
      );
      const drama = Drama(id: 'nvku:1', source: 'nvku', title: '测试短剧');
      NvkuEntryCache.putWorksFirstPage(
        'new',
        '',
        rows: const [drama],
        hasMore: true,
      );
      expect(NvkuEntryCache.folders(stamp)?.folders, [('成人影片', 3)]);
      expect(NvkuEntryCache.tags(stamp, strict: true)?.key,
          'video_tag.tag_name');
      expect(NvkuEntryCache.siteCategories('nvku')?.items.length, 1);
      expect(NvkuEntryCache.localCategories(stamp)?.length, 1);
      expect(NvkuEntryCache.mainCategories(stamp)?.length, 1);
      final works = NvkuEntryCache.worksFirstPage('new', '');
      expect(works?.rows.length, 1);
      expect(works?.isFresh, isTrue);
      expect(works?.hasMore, isTrue);

      NvkuEntryCache.clear();
      expect(NvkuEntryCache.folders(stamp), isNull);
      expect(NvkuEntryCache.tags(stamp, strict: true), isNull);
      expect(NvkuEntryCache.siteCategories('nvku'), isNull);
      expect(NvkuEntryCache.localCategories(stamp), isNull);
      expect(NvkuEntryCache.mainCategories(stamp), isNull);
      expect(NvkuEntryCache.worksFirstPage('new', ''), isNull);
    });

    test('作品第一页 TTL：5 分钟内新鲜、过期不新鲜', () {
      final fresh = NvkuWorksEntry(
        rows: const [],
        hasMore: false,
        savedAt: DateTime.now(),
      );
      expect(fresh.isFresh, isTrue);
      final stale = NvkuWorksEntry(
        rows: const [],
        hasMore: false,
        savedAt: DateTime.now().subtract(const Duration(minutes: 6)),
      );
      expect(stale.isFresh, isFalse);
    });

    test('作品第一页最多 8 个 key，超了淘汰最老的', () {
      NvkuEntryCache.clearForTest();
      for (var i = 0; i < 9; i++) {
        NvkuEntryCache.putWorksFirstPage(
          'cat$i',
          '',
          rows: const [],
          hasMore: false,
        );
      }
      expect(NvkuEntryCache.worksFirstPage('cat0', ''), isNull);
      expect(NvkuEntryCache.worksFirstPage('cat8', ''), isNotNull);
    });
  });

  // 退役（2026-11-30 整搬续办）：「ActressNvkuPage 进库
  // 缓存」组四例（第二次进库不再全量重查／顶栏刷新钮／
  // 女优 tab State 保活／首页滚到底）断言凡人旧 nvku 页
  // 的首页数据流——文件夹卡（typeFolders）、标签
  // （tags）、封面与仓库首屏目录。整搬的火蚁 nvku 页首
  // 页已换代：本地库作品主流＋MissAV 分类行＋在线尾段，
  // 类型文件夹视图 2026-11-26 已随「分类」页签撤下、
  // 页内不再调 tags/typeFolders/仓库首屏——四例的被测
  // 形态不复存在。「进库不重查」的现行口径（落盘缓存
  // 命中不重拉、scope 失效、刷新强刷）由
  // actress_list_cache_test 覆盖，本文件保留缓存本体组
  // （TTL/淘汰/dbStamp/名单合并口径）。
}
