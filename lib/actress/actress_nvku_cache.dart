import 'dart:io';

import 'package:flutter/foundation.dart';

import 'actress_adapter_models.dart';
import 'actress_models.dart';

/// 女优库模块进库会话缓存（2026-11-25 进库不重载，照魔蚁
/// nvku-keepalive 批移植；修仙版外层底部导航已是常驻
/// LazyIndexedStack，这里只解决内层 tab 卸载 + 全链路零缓存）。
///
/// 根因：nvku 页 build 用 switch(_tab)，女优列表页切走即卸载、
/// 回来重跑 _bootstrap；页实例一旦因任何原因重建，_boot() 就把
/// 开库/标签/文件夹/封面/分类/作品第一页全量串行重查一遍。
/// 这里把“已查出来的数据”留在进程里，第二次进库直接用缓存、
/// 不再碰数据库与网络；内层再改 IndexedStack 常驻（见
/// actress_nvku_page.dart），切走再回来状态还在。
///
/// 缓存只覆盖“进库重查”的那几份数据，不碰写路径：
/// - 文件夹/封面/标签：key 含库文件指纹（路径 + mtime + 大小），
///   库文件一变（用户在外面换了文件）就自然失效、重查；标签切换
///   时 key 里标签变了，旧 key 不影响新查。
/// - 分类：站点分类按站 id 缓存（会话内不变）；本地/主分类按库
///   文件指纹缓存。
/// - 作品第一页：key = 分类 + 搜索词，5 分钟内再进直接用、不取；
///   过期了先上旧页、后台悄悄刷一遍再换新页（不转圈、不清列表）。
/// - 人物名单第一页（2026-11-26 新增名单槽）：key = 库文件指纹 +
///   筛选全维度（由列表页拼，含已勾选库路径段）；bootstrap 先查
///   槽先上屏，切区回来不再整页重查。App 内的写路径已整套删除
///   （2026-11-26），文件戳只会被外部换库顶变，失效来源只剩
///   外部换库与手动刷新。
///
/// 失效（只在“数据真变了”时清，不在每次进库时清）：
/// - 用户主动刷新（下拉刷新、顶栏刷新钮）→ [clear] 全清再查；
/// - 列表页手动重读/重新绑定 → 列表页 `_clearListCaches` 里调
///   [clear]，一处清就全覆盖。
/// 文件指纹是 mtime + 大小（schema 指纹不认内容变化，不能用它）。
class NvkuEntryCache {
  NvkuEntryCache._();

  /// 作品第一页缓存有效期：5 分钟内再进直接用、不取网络；
  /// 过期了先上旧页、后台悄悄刷。
  static const worksTtl = Duration(minutes: 5);

  /// 作品第一页最多留 8 个 key（分类 + 搜索词组合），超了淘汰
  /// 最久没用的一个；一页只有 30 条 Drama，内存可忽略。
  static const _maxWorksKeys = 8;

  static final _folders =
      <String, ({List<(String, int)> folders, Map<String, String> covers})>{};
  static final _tags =
      <String, ({String key, List<(String, int)> values})>{};
  static final _siteCategories =
      <String, ({List<CatalogCategory> items, bool offline})>{};
  static final _localCategories = <String, List<CatalogCategory>>{};
  static final _mainCategories = <String, List<CatalogCategory>>{};
  static final _works = <String, NvkuWorksEntry>{};
  static final _persons = <String, NvkuPersonsEntry>{};

  /// 人物名单第一页最多留 8 个 key（指纹 + 筛选维度组合），超了
  /// 淘汰最久没用的一个；一页 60 人，内存可忽略。
  static const _maxPersonsKeys = 8;

  /// 库文件指纹（路径 + mtime + 大小）：文件打不开/不存在时回 ''，
  /// 调用方仍按路径分 key，只是不再靠指纹防内容变化。
  static String dbStamp(String dbPath) {
    if (dbPath.isEmpty) return '';
    try {
      final stat = File(dbPath).statSync();
      // statSync 对不存在的文件不抛错（回 type=notFound、size=-1），
      // 这里显式判一下，不然两个不同的缺失路径会撞上同一个 '0|-1'。
      if (stat.type == FileSystemEntityType.notFound) return '';
      return '${stat.modified.millisecondsSinceEpoch}|${stat.size}';
    } catch (_) {
      return '';
    }
  }

  static String _foldersKey(
    String stamp, {
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) => '$stamp|$videoTag|$category|$genericTagKey';

  static ({List<(String, int)> folders, Map<String, String> covers})?
  folders(
    String stamp, {
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
  }) => _folders[_foldersKey(
    stamp,
    videoTag: videoTag,
    category: category,
    genericTagKey: genericTagKey,
  )];

  static void putFolders(
    String stamp, {
    String videoTag = '',
    String category = '',
    String genericTagKey = '',
    required List<(String, int)> folders,
    required Map<String, String> covers,
  }) {
    _folders[_foldersKey(
      stamp,
      videoTag: videoTag,
      category: category,
      genericTagKey: genericTagKey,
    )] = (folders: folders, covers: covers);
  }

  static String _tagsKey(String stamp, {required bool strict}) =>
      '$stamp|${strict ? 'strict' : 'generic'}';

  static ({String key, List<(String, int)> values})? tags(
    String stamp, {
    required bool strict,
  }) => _tags[_tagsKey(stamp, strict: strict)];

  static void putTags(
    String stamp, {
    required bool strict,
    required ({String key, List<(String, int)> values}) value,
  }) {
    _tags[_tagsKey(stamp, strict: strict)] = value;
  }

  static ({List<CatalogCategory> items, bool offline})? siteCategories(
    String sourceId,
  ) => _siteCategories[sourceId];

  static void putSiteCategories(
    String sourceId,
    List<CatalogCategory> items, {
    required bool offline,
  }) {
    _siteCategories[sourceId] = (items: items, offline: offline);
  }

  static List<CatalogCategory>? localCategories(String stamp) =>
      _localCategories[stamp];

  static void putLocalCategories(
    String stamp,
    List<CatalogCategory> items,
  ) {
    _localCategories[stamp] = items;
  }

  static List<CatalogCategory>? mainCategories(String stamp) =>
      _mainCategories[stamp];

  static void putMainCategories(
    String stamp,
    List<CatalogCategory> items,
  ) {
    _mainCategories[stamp] = items;
  }

  static String _worksKey(String category, String query) =>
      '$category|$query';

  /// 作品第一页缓存（未命中回 null；命中但过期也回记录，由调用方
  /// 先上旧页、后台悄悄刷）。
  static NvkuWorksEntry? worksFirstPage(String category, String query) =>
      _works[_worksKey(category, query)];

  static void putWorksFirstPage(
    String category,
    String query, {
    required List<Drama> rows,
    required bool hasMore,
  }) {
    final key = _worksKey(category, query);
    _works.remove(key);
    while (_works.length >= _maxWorksKeys) {
      _works.remove(_works.keys.first);
    }
    _works[key] = NvkuWorksEntry(
      rows: rows,
      hasMore: hasMore,
      savedAt: DateTime.now(),
    );
  }

  /// 人物名单第一页缓存（key 由列表页拼：库文件指纹 + 筛选全
  /// 维度 + 已勾选库路径段）。未命中回 null；命中但过期也回记录，
  /// 由调用方先上屏、TTL 外才后台刷新。
  static NvkuPersonsEntry? personsFirstPage(String key) => _persons[key];

  static void putPersonsFirstPage(
    String key, {
    required List<ActressPerson> persons,
    required bool hasMore,
    required int rawOffset,
  }) {
    _persons.remove(key);
    while (_persons.length >= _maxPersonsKeys) {
      _persons.remove(_persons.keys.first);
    }
    _persons[key] = NvkuPersonsEntry(
      persons: persons,
      hasMore: hasMore,
      rawOffset: rawOffset,
      savedAt: DateTime.now(),
    );
  }

  /// 只清作品第一页缓存（2026-11-29 MissAV 映射纪律）：映射
  /// 指纹变化时旧映射下缓存的第一页作废——里面可能是映射
  /// 没就绪时的空页，不许再端出来冒充新映射结果。
  static void clearWorks() => _works.clear();

  /// 只清名单第一页缓存（同上）：映射变化时名单页缓存的
  /// 第一页一律作废，按新映射重查。
  static void clearPersons() => _persons.clear();

  /// 手动刷新 / 库内容变了时全清，下次进库重查。
  /// 只清缓存，不碰数据库连接与页面状态。
  static void clear() {
    _folders.clear();
    _tags.clear();
    _siteCategories.clear();
    _localCategories.clear();
    _mainCategories.clear();
    _works.clear();
    _persons.clear();
  }

  /// 测试用：清掉会话缓存，免得一个测试的缓存漏到下一个。
  @visibleForTesting
  static void clearForTest() => clear();
}

/// 作品第一页缓存项：行 + 有没有下一页 + 存入时间。
class NvkuWorksEntry {
  const NvkuWorksEntry({
    required this.rows,
    required this.hasMore,
    required this.savedAt,
  });

  final List<Drama> rows;
  final bool hasMore;
  final DateTime savedAt;

  /// 5 分钟内算新鲜：再进直接用、不取网络。
  bool get isFresh =>
      DateTime.now().difference(savedAt) < NvkuEntryCache.worksTtl;
}

/// 人物名单第一页缓存项：第一页人物 + 有没有下一页 + 查库时的
/// 原始偏移（翻页用）+ 滚动偏移（切回来恢复位置用）+ 存入时间。
class NvkuPersonsEntry {
  NvkuPersonsEntry({
    required this.persons,
    required this.hasMore,
    required this.rawOffset,
    required this.savedAt,
  });

  final List<ActressPerson> persons;
  final bool hasMore;
  final int rawOffset;
  final DateTime savedAt;

  /// 切换前存的滚动偏移；恢复时等网格布局完再跳，越界时钳制。
  double scrollOffset = 0;

  /// 与作品第一页同一 TTL：5 分钟内算新鲜。
  bool get isFresh =>
      DateTime.now().difference(savedAt) < NvkuEntryCache.worksTtl;
}
