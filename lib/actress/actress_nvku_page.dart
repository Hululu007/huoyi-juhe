import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_adapter_models.dart';
import 'actress_adapter_player.dart';
import 'actress_database.dart';
import 'actress_film_library.dart';
import 'actress_list_page.dart';
import 'actress_neon.dart';
import 'actress_nvku_cache.dart';
import 'actress_tag_sheet.dart';
import 'actress_type_folders.dart';
import 'whos_fallback.dart';
import 'whos_local_library.dart';

/// 女优库（2026-11-21 用户令：模块区域 UI 改用 nvku 那套网页的样式，
/// 在线站与本地数据库同一套分类与标签索引）。
///
/// 版式照 nvku-8m2c 的网页来：深色底 + 顶栏品牌/条数徽标 + 搜索框 +
/// 底部四个页签（首页 / 分类 / 女优 / 收藏）。数据两条腿：
/// - 在线：nvku 内置源（32 万条、有码/无码/4K/其它），分类与条数取自
///   站点自己的 meta；
/// - 本地：用户本地 whos 库 + 用户视频库（MYTV/db），分类/厂牌标签与
///   数据库同一口径，在线取不到内容时自动降级到本地，不留白屏。
/// 「女优」页签就是原来的女优库列表页（本地库名册 + 站点筛选 +
/// 同步/现爬都在那边），这里只换外壳，不重做数据层。
class ActressNvkuPage extends StatefulWidget {
  const ActressNvkuPage({
    super.key,
    required this.repository,
    required this.store,
    this.database,
    this.showTitle = true,
    this.filmService,
  });

  final AppRepository repository;
  final LocalStore store;
  final ActressDatabase? database;
  final bool showTitle;

  /// 影视库服务（文件夹/标签读库用）：不传时页内自己建一个
  /// （绑 MYTV/db 的库）；测试可注入假服务，不碰真库。
  final FilmLibraryService? filmService;

  @override
  State<ActressNvkuPage> createState() => _ActressNvkuPageState();
}

// nvku 网页配色（style.css 的 :root）：霓虹化后正文/卡面/线条
// 走 Neon 常量，只剩品牌粉 _pk 还用在加载圈上。
const _pk = Color(0xFFFF2F6D);

const _favKey = 'actress_nvku_fav';

/// 分类名去尾数：“有码 · 251867”→“有码”；没尾数原样返回。
/// 尾数不是数字时也原样返回（名字里本来就带“ · ”的不误伤）。
String cleanNvkuCategoryName(String name) {
  final index = name.lastIndexOf(' · ');
  if (index <= 0) return name.trim();
  final tail = name.substring(index + 3).trim();
  if (tail.isEmpty || int.tryParse(tail) == null) return name.trim();
  return name.substring(0, index).trim();
}

/// 选中分类 → 视频主分类名（供本地兜底按主分类筛库）：
/// 站点分类 c0/c1… 的名字就是主分类名（去尾数后），主分类标签
/// main:xxx 直接取冒号后的名字；最新/排行/厂牌不过滤（回空）。
String nvkuVideoCategoryFor(
  String category,
  List<CatalogCategory> siteCategories,
) {
  if (category.startsWith('main:')) {
    return category.substring('main:'.length).trim();
  }
  if (category == 'new' ||
      category == 'rank' ||
      category.startsWith('brand:')) {
    return '';
  }
  for (final site in siteCategories) {
    if (site.id != category) continue;
    return cleanNvkuCategoryName(site.name);
  }
  return '';
}

/// 只在本地库里有意义的分类 id（排行榜 / 主分类 / 厂牌）：
/// 在线 nvku 站源没有这些分类，蜘蛛收到未知 tid 会静默回落到
/// “最新上架”分片（nvku.py `_cat_index`），导致点分类出的却是
/// 首页最新——分类与首页看起来颠倒。这类分类不走在线，直接走本地库。
bool nvkuCategoryIsLocalOnly(String category) =>
    category == 'rank' ||
    category.startsWith('main:') ||
    category.startsWith('brand:');

/// 全部可点标签：站点分类打头，本地分类（最新/排行/厂牌）随后，
/// 库里主分类补在最后——站点已有的主分类（同名）不重复摆，
/// 站被挡时主分类标签照样全在。
List<CatalogCategory> nvkuAllCategories(
  List<CatalogCategory> siteCategories,
  List<CatalogCategory> localCategories,
  List<CatalogCategory> mainCategories,
) {
  final covered = <String>{
    for (final site in siteCategories) cleanNvkuCategoryName(site.name),
  };
  return [
    ...siteCategories,
    ...localCategories.where(
      (row) => !siteCategories.any((site) => site.id == row.id),
    ),
    ...mainCategories.where(
      (row) => !covered.contains(cleanNvkuCategoryName(row.name)),
    ),
  ];
}

class _ActressNvkuPageState extends State<ActressNvkuPage> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  var _tab = 0;
  var _query = '';

  var _siteCategories = <CatalogCategory>[];
  var _localCategories = <CatalogCategory>[];
  var _mainCategories = <CatalogCategory>[];
  var _category = 'new';
  var _works = <Drama>[];
  var _page = 1;
  var _hasMore = true;
  var _loading = false;
  var _loadingMore = false;
  var _offline = false;
  var _favorites = <_FavItem>[];
  var _generation = 0;

  /// 影视库服务（文件夹/标签读库）：注入的直接用，没注入的页内建
  /// 一个（绑 MYTV/db 的库）；[_ownsFilmService] 为真时退出关掉。
  FilmLibraryService? _filmService;
  var _ownsFilmService = false;

  /// 顶部库名标题（2026-11-24 文件夹视图）：当前读的是哪个库的
  /// 文件名（例如“女优库.db”），只当标题/标识，不做分类；没绑上
  /// 库、或库打不开时为空，顶栏回落显示“女优库”。
  var _dbTitle = '';

  /// 库文件指纹（NvkuEntryCache.dbStamp）：文件夹/标签/分类缓存的
  /// key 成分，开库后记；库文件一变缓存自然失效。开库失败时为空，
  /// 缓存只按路径分。
  var _dbStamp = '';

  /// 女优 tab 是否已打开过：IndexedStack 懒加载门控，第一次点到
  /// 才建列表页，不提前跑它的开库流程；建好后常驻，切走不卸载。
  var _actressTabVisited = false;

  /// 类型文件夹（2026-11-24 文件夹视图）：videos.type_name 分组
  /// 计数，从多到少；[_foldersLoaded] 为真且列表为空 = 这个库没有
  /// type_name 维度，页里如实显示“暂无文件夹”，不编。
  var _folders = <(String, int)>[];
  var _foldersLoading = false;
  var _foldersLoaded = false;

  /// 类型文件夹封面（2026-11-24 文件夹卡片用封面）：类型名 →
  /// 该类型视频列表第一条视频的 pic_url；没封面的类型值为空，
  /// 卡片回落文件夹图标。随文件夹一起重算（换标签时第一条
  /// 带标签的视频可能变，封面跟着变）。
  var _folderCovers = <String, String>{};

  /// 当前打开的文件夹（类型名）：null = 文件夹网格；非空 = 该类型
  /// 的视频列表（在分类 tab 里看）。点文件夹从首页进来时先切到
  /// 分类 tab 再开（见 [_openFolder]）。
  String? _openFolderName;
  var _folderWorks = <FilmLibraryEntry>[];
  var _folderTotal = -1; // -1 = 还没数过
  var _folderLoading = false;
  var _folderLoadingMore = false;
  var _folderHasMore = false;

  /// 文件夹加载失败文案（空 = 没失败）：取数抛错时摆出来 + 重试，
  /// 不让转圈永久转下去（之前这里没接住抛错，_folderLoading 永久
  /// 为真、页上只有一个转圈）。翻页失败另记 [_folderLoadMoreFailed]，
  /// 底脚摆重试，不堵已出的列表。
  var _folderError = '';
  var _folderLoadMoreFailed = false;
  var _folderGeneration = 0;
  static const _folderPageSize = 30;
  final _folderScroll = ScrollController();

  /// 标签筛选（2026-11-24，与列表页同一套）：[_videoTag] 是当前
  /// 选中的标签（空 = 全部）；[_tagKey] 是通用结构下传给服务的
  /// filters 键（[FilmLibraryService.tags] 回的 key）；[_tags]
  /// 是弹窗里列的全部标签（带作品数）。
  var _videoTag = '';
  var _tagKey = '';
  var _tags = <(String, int)>[];

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _folderScroll.addListener(_onFolderScroll);
    _filmService = widget.filmService;
    _ownsFilmService = _filmService == null;
    _filmService ??= FilmLibraryService(
      database: widget.database ?? SqfliteActressDatabase.instance,
    );
    unawaited(_boot());
  }

  @override
  void dispose() {
    _scroll.dispose();
    _folderScroll.dispose();
    _search.dispose();
    final service = _filmService;
    _filmService = null;
    if (_ownsFilmService && service != null) {
      unawaited(service.close());
    }
    super.dispose();
  }

  Future<void> _boot({bool refresh = false}) async {
    // 手动刷新（下拉刷新、顶栏刷新钮）才清会话缓存、重查全部；
    // 平常进库走缓存（见 [NvkuEntryCache]），第二次进不再全量重查。
    if (refresh) NvkuEntryCache.clear();
    // 作品首屏先行（2026-11-29 对齐火蚁成法）：此前首屏作品串行排在
    // 收藏、影视库开库、分类取数之后——分类首入要走蜘蛛取分类（真机
    // 上慢），作品请求迟迟发不出，这段时间列表停在空态，看着像没
    // 加载，非要点分类胶囊（直接调 _loadWorks）才出。作品取数（站点
    // 目录＋本地兜底）不依赖那三步：默认分类恒为 new（分类到达后只在
    // 选中分类失效时回落 new）、收藏只是星标补强、影视库是文件夹/
    // 库名/标签的另一路。进页面先发作品，其余随后补齐，不挡列表。
    // 切库/导入完成回首页走的也是本方法（refresh），同理。
    await _loadWorks(reset: true);
    await _loadFavorites();
    // 影视库随后开（文件夹/库名标题/标签要用）；库打不开时这里直接
    // 回空，不挡已出的作品列表。
    await _loadFilmLibrary();
    await _loadCategories();
  }

  void _onFolderScroll() {
    if (!_folderScroll.hasClients) return;
    if (_folderScroll.position.pixels >=
        _folderScroll.position.maxScrollExtent - 600) {
      unawaited(_loadFolderWorks());
    }
  }

  /// 打开影视库服务并取标签列表、类型文件夹（2026-11-24
  /// 文件夹视图）：库打不开（没绑库/文件不存在）时文件夹留空，
  /// 不抛错、不挡后面的作品加载。
  Future<void> _loadFilmLibrary() async {
    final service = _filmService;
    if (service == null) return;
    final result = await service.open();
    // 开库后记下库文件指纹：文件夹/标签/分类缓存的 key 成分，库文件
    // 一变（同步写库、用户换文件）缓存就自然失效、重查。
    _dbStamp = NvkuEntryCache.dbStamp(result.dbPath);
    if (!mounted) return;
    if (result.error == null && result.displayPath.isNotEmpty) {
      final name = result.displayPath.split('/').last.trim();
      if (name.isNotEmpty) setState(() => _dbTitle = name);
    }
    await _loadTags();
    await _loadFolders();
  }

  /// 标签列表：服务 open 之后调；严格结构读 video_tag 表，通用
  /// 结构走 tagFacet。key 一起记下来，文件夹与视频列表筛选时传回。
  /// 进库不重载：命中会话缓存直接用，不再跑 video_tag 全表聚合。
  Future<void> _loadTags() async {
    final service = _filmService;
    if (service == null) return;
    final cached = NvkuEntryCache.tags(_dbStamp, strict: service.isStrict);
    if (cached != null) {
      if (!mounted) return;
      setState(() {
        _tagKey = cached.key;
        _tags = cached.values;
      });
      return;
    }
    final tags = await service.tags();
    NvkuEntryCache.putTags(
      _dbStamp,
      strict: service.isStrict,
      value: tags,
    );
    if (!mounted) return;
    setState(() {
      _tagKey = tags.key;
      _tags = tags.values;
    });
  }

  /// 类型文件夹：按 videos.type_name 分组计数；选了标签时计数只算
  /// 带该标签的作品（与标签筛选 AND），反过来标签筛出的结果也就
  /// 按 type_name 分得出文件夹（同一份计数）。封面随后按同一口径
  /// 取（typeFolderCovers，第一条视频的 pic_url）；封面是装饰，
  /// 取不到也不挡文件夹网格（那几张卡回落文件夹图标）。
  /// 进库不重载：文件夹与封面按同一份 key 一起缓存，命中直接用，
  /// 不再跑全表 GROUP BY 与取封面查询。
  Future<void> _loadFolders() async {
    final service = _filmService;
    if (service == null) return;
    final cached = NvkuEntryCache.folders(
      _dbStamp,
      videoTag: _videoTag,
      genericTagKey: _tagKey,
    );
    if (cached != null) {
      if (!mounted) return;
      setState(() {
        _folders = cached.folders;
        _folderCovers = cached.covers;
        _foldersLoading = false;
        _foldersLoaded = true;
      });
      return;
    }
    setState(() => _foldersLoading = true);
    final folders = await service.typeFolders(
      videoTag: _videoTag,
      genericTagKey: _tagKey,
    );
    var covers = const <String, String>{};
    try {
      covers = await service.typeFolderCovers(
        typeNames: [for (final f in folders) f.$1],
        videoTag: _videoTag,
        genericTagKey: _tagKey,
      );
    } catch (_) {
      covers = const <String, String>{};
    }
    NvkuEntryCache.putFolders(
      _dbStamp,
      videoTag: _videoTag,
      genericTagKey: _tagKey,
      folders: folders,
      covers: covers,
    );
    if (!mounted) return;
    setState(() {
      _folders = folders;
      _folderCovers = covers;
      _foldersLoading = false;
      _foldersLoaded = true;
    });
  }

  /// 点文件夹：切到分类 tab，在那里看该类型的视频列表。
  Future<void> _openFolder(String name) async {
    setState(() => _tab = 1);
    if (_openFolderName == name) return;
    setState(() => _openFolderName = name);
    await _loadFolderWorks(reset: true);
  }

  /// 退回文件夹网格（“全部类型”）：清掉已开文件夹与它的视频列表。
  void _closeFolder() {
    setState(() {
      _openFolderName = null;
      _folderWorks = [];
      _folderTotal = -1;
      _folderHasMore = false;
    });
  }

  /// 文件夹里的视频分页：类型名 + 标签两筛（与文件夹计数同一口径）；
  /// 点卡开 FilmDetailPage 直接播，不绕站点取流。
  /// 取数抛错要接住：之前没接，_folderLoading 永久为真、页上只有一个
  /// 转圈（群交淫乱文件夹一直转就是这个形态）；现在失败摆文案 + 重试。
  /// 总数是全表 COUNT，比取页慢得多，先摆出第一页再补总数，不让它
  /// 挡住列表（冷库上 COUNT(DISTINCT) 还要临时 B 树，见 countFilms）。
  /// 2026-11-25 群报二次进入卡死根因：翻页标志 [_folderLoadingMore]
  /// 只在翻页成功/失败时清——翻页进行中切文件夹、代际顶掉后提前
  /// return 时不清，reset 开头也不清，新文件夹滑到底的翻页会被守卫
  /// 直接挡掉，底下转圈永久转、必须重启。修法：reset 开头就清掉
  /// 翻页标志；取数加 15 秒超时，挂住的查询也走失败分支不永久转圈；
  /// 总数与列表拆开 try，总数失败不把已出的列表换成失败页。
  static const _folderLoadTimeout = Duration(seconds: 15);

  Future<void> _loadFolderWorks({bool reset = false}) async {
    final service = _filmService;
    final folder = _openFolderName;
    if (service == null || folder == null) return;
    if (reset) {
      final generation = ++_folderGeneration;
      setState(() {
        _folderLoading = true;
        _folderWorks = [];
        _folderTotal = -1;
        _folderHasMore = false;
        _folderError = '';
        _folderLoadMoreFailed = false;
        // 上一个文件夹没跑完的翻页到这里必须清掉：它要是还真，
        // 新文件夹滑到底的翻页会被守卫直接挡掉（2026-11-25 群报根因）。
        _folderLoadingMore = false;
      });
      List<FilmLibraryEntry> rows;
      try {
        rows = await service
            .listFilms(
              typeName: folder,
              videoTag: _videoTag,
              genericTagKey: _tagKey,
              offset: 0,
              limit: _folderPageSize,
            )
            .timeout(_folderLoadTimeout);
      } catch (_) {
        if (!mounted || generation != _folderGeneration) return;
        setState(() {
          _folderLoading = false;
          _folderError = '这个类型暂时取不到作品，点下面重试';
        });
        return;
      }
      if (!mounted || generation != _folderGeneration) return;
      setState(() {
        _folderWorks = rows;
        _folderLoading = false;
        _folderHasMore = rows.length >= _folderPageSize;
      });
      // 总数是装饰：取不到/超时都不挡已出的列表，只让标题一直
      // 显示“加载中…”；之前总数和列表包在一个 try 里，总数一抛
      // 错整页变失败页（已出的列表也被换掉）。
      try {
        final total = await service
            .countFilms(
              typeName: folder,
              videoTag: _videoTag,
              genericTagKey: _tagKey,
            )
            .timeout(_folderLoadTimeout);
        if (!mounted || generation != _folderGeneration) return;
        setState(() => _folderTotal = total);
      } catch (_) {
        // 总数拿不到不报错、不清列表。
      }
      return;
    }
    if (_folderLoadingMore || !_folderHasMore || _folderLoading) return;
    final generation = _folderGeneration;
    setState(() {
      _folderLoadingMore = true;
      _folderLoadMoreFailed = false;
    });
    try {
      final rows = await service
          .listFilms(
            typeName: folder,
            videoTag: _videoTag,
            genericTagKey: _tagKey,
            offset: _folderWorks.length,
            limit: _folderPageSize,
          )
          .timeout(_folderLoadTimeout);
      if (!mounted || generation != _folderGeneration) return;
      setState(() {
        _folderWorks = [..._folderWorks, ...rows];
        _folderLoadingMore = false;
        _folderHasMore = rows.length >= _folderPageSize;
      });
    } catch (_) {
      if (!mounted || generation != _folderGeneration) return;
      setState(() {
        _folderLoadingMore = false;
        _folderLoadMoreFailed = true;
      });
    }
  }

  Future<void> _openFolderFilm(FilmLibraryEntry entry) async {
    final service = _filmService;
    if (service == null) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => FilmDetailPage(
          entry: entry,
          database: widget.database ?? SqfliteActressDatabase.instance,
          repository: widget.repository,
          store: widget.store,
          service: service,
        ),
      ),
    );
  }

  /// 文件夹卡片墙播放键：与详情页海报/“正片”行同一条链（见
  /// [playFilmEntry]），点键直接播，不进详情；卡片主体仍进详情。
  Future<void> _playFolderFilm(FilmLibraryEntry entry) async {
    final service = _filmService;
    if (service == null || !entry.playable) return;
    await playFilmEntry(
      context,
      entry: entry,
      service: service,
      repository: widget.repository,
      store: widget.store,
    );
  }

  /// 标签底部弹窗（2026-11-24，与列表页同一只弹窗）：标签列表由
  /// 服务查好；没标签时弹窗如实显示“暂无标签”。点标签后文件夹
  /// 计数与已开文件夹的视频列表一起按新标签重算。
  Future<void> _openTagSheet() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      builder: (sheetContext) => SizedBox(
        height: MediaQuery.of(context).size.height * 0.75,
        child: ActressTagSheet(
          tags: _tags,
          selected: _videoTag,
          onSelected: (name) => Navigator.of(sheetContext).pop(name),
        ),
      ),
    );
    if (picked == null) return;
    await _setVideoTag(picked);
  }

  Future<void> _setVideoTag(String tag) async {
    if (_videoTag == tag) return;
    setState(() => _videoTag = tag);
    await _loadFolders();
    if (_openFolderName != null) await _loadFolderWorks(reset: true);
  }

  /// 标签入口行：没选时只显示“标签”，选了显示“标签：<名>”高亮 +
  /// “清除”一键清掉；与列表页同一套样式（霓虹药丸钮）。
  Widget _buildTagRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
      child: Row(
        children: [
          ActressNeonPill(
            key: const ValueKey('nvku-tag-open'),
            label: _videoTag.isEmpty ? '标签' : '标签：$_videoTag',
            selected: _videoTag.isNotEmpty,
            onTap: _openTagSheet,
          ),
          if (_videoTag.isNotEmpty) ...[
            const SizedBox(width: 8),
            ActressNeonPill(
              key: const ValueKey('nvku-tag-clear'),
              label: '清除',
              selected: false,
              compact: true,
              onTap: () => unawaited(_setVideoTag('')),
            ),
          ],
        ],
      ),
    );
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    // IndexedStack 下首页 ListView 与分类页 GridView 同时挂在树里、
    // 共用 _scroll：_scroll.position 要求恰好挂一个位置，两个都挂
    // 着时直接取会抛错；改走 positions，任一位置触底都翻页。
    final nearBottom = _scroll.positions.any(
      (position) =>
          position.pixels >= position.maxScrollExtent - 600,
    );
    if (nearBottom) {
      unawaited(_loadWorks());
    }
  }

  Future<void> _loadCategories() async {
    // 进库不重载：三份分类都在会话缓存里（站点按站 id、本地/主分类
    // 按库文件指纹），命中直接用，不走网络、不跑 GROUP BY。
    final siteCached = NvkuEntryCache.siteCategories(nvkuSourceId);
    final localCached = NvkuEntryCache.localCategories(_dbStamp);
    final mainCached = NvkuEntryCache.mainCategories(_dbStamp);
    if (siteCached != null && localCached != null && mainCached != null) {
      if (!mounted) return;
      _applyCategories(
        site: siteCached.items,
        local: localCached,
        mains: mainCached,
        offline: siteCached.offline,
      );
      return;
    }
    // 本地先行（2026-11-29 纪律修，照火蚁五条根因①②的定案）：
    // 原先串行先等在线 who's 目录才算本地分类——真机上在线
    // 慢/挂时本地分类迟到、当前页不刷；且库没加载成
    // （loaded=false）时算出的空 local/mains 被无条件写进
    // 会话缓存、整场翻不回。现在：本地分类与库主分类先算
    // 先落页，在线目录挪到最后，只喂站点分类行与离线标记。
    final library = WhosLocalLibrary.shared;
    final loaded = await library.ensureLoaded();
    final local = loaded
        ? await whosLocalCategoriesAsync(library)
        : const <CatalogCategory>[];
    // 库里视频主分类（有码/无码/国产/4K…）：站点分类取不到时（站被挡）
    // 也能摆出全部主分类标签；站点已有的主分类不重复摆。
    final mains = loaded
        ? await library.mainCategoriesAsync()
        : const <({String name, int count})>[];
    final mainCats = [
      for (final row in mains)
        CatalogCategory('main:${row.name}', '${row.name} · ${row.count}'),
    ];
    // ② 库没加载成时 local/mains 是“还没算出来”不是“没有”，
    // 不写缓存——下次进页/重载还有机会算对。
    if (loaded) {
      NvkuEntryCache.putLocalCategories(_dbStamp, local);
      NvkuEntryCache.putMainCategories(_dbStamp, mainCats);
    }
    if (!mounted) return;
    _applyCategories(
      site: siteCached?.items ?? const [],
      local: local,
      mains: mainCats,
      offline: siteCached?.offline ?? false,
    );
    // 在线 who's 目录最后取。
    var online = const <CatalogCategory>[];
    var offline = false;
    var fetchFailed = false;
    try {
      online = await widget.repository.categories(nvkuSourceId);
    } catch (_) {
      offline = true;
      fetchFailed = true;
    }
    // ② 在线失败/取空不写站点分类缓存：空结果入缓存整场
    // 就是空分类行；成功且非空才缓存。
    if (!fetchFailed && online.isNotEmpty) {
      NvkuEntryCache.putSiteCategories(
        nvkuSourceId,
        online,
        offline: false,
      );
    }
    if (!mounted) return;
    _applyCategories(
      site: online,
      local: local,
      mains: mainCats,
      offline: offline || online.isEmpty,
    );
  }

  /// 三份分类落到状态里（取数与缓存共用同一份落点，别各写一份）：
  /// 选中分类不在新分类里时回落到“最新”，不留一个指不到的分类。
  void _applyCategories({
    required List<CatalogCategory> site,
    required List<CatalogCategory> local,
    required List<CatalogCategory> mains,
    required bool offline,
  }) {
    setState(() {
      _siteCategories = site;
      _localCategories = local;
      _mainCategories = mains;
      _offline = offline;
      if (_category.isEmpty ||
          ![
            'new',
            ...site.map((c) => c.id),
            ...local.map((c) => c.id),
            ...mains.map((c) => c.id),
          ].contains(_category)) {
        _category = 'new';
      }
    });
  }

  /// 作品分页：在线优先，站挂了/取不到就换本地库（分类 id 在两边的
  /// 命名一致：new / rank / brand:xxx，站点分类是 c0/c1/c2/c7）。
  Future<void> _loadWorks({bool reset = false}) async {
    if (reset) {
      final generation = ++_generation;
      // 进库不重载：5 分钟内的第一页缓存直接上、不取网络；过期了
      // 先上旧页、后台悄悄刷一遍再换新页（不转圈、不清列表）。
      final cached = NvkuEntryCache.worksFirstPage(_category, _query);
      if (cached != null) {
        setState(() {
          _works = cached.rows;
          _page = 2;
          _hasMore = cached.hasMore;
          _loading = false;
          // 同 _loadFolderWorks 的翻页标志卡死：切分类/搜索时上一次
          // 没跑完的翻页要是还真，滑到底再也翻不了页（2026-11-25
          // 群报文件夹同款根因），reset 开头就清掉。
          _loadingMore = false;
        });
        if (cached.isFresh) return;
        final rows = await _fetchPage(1);
        if (!mounted || generation != _generation) return;
        NvkuEntryCache.putWorksFirstPage(
          _category,
          _query,
          rows: rows,
          hasMore: rows.length >= _pageSize,
        );
        setState(() {
          _works = rows;
          _hasMore = rows.length >= _pageSize;
        });
        return;
      }
      setState(() {
        _loading = true;
        _works = [];
        _page = 1;
        _hasMore = true;
        // 同上：reset 开头清掉上一次没跑完的翻页标志。
        _loadingMore = false;
      });
      final rows = await _fetchPage(1);
      if (!mounted || generation != _generation) return;
      NvkuEntryCache.putWorksFirstPage(
        _category,
        _query,
        rows: rows,
        hasMore: rows.length >= _pageSize,
      );
      setState(() {
        _works = rows;
        _page = 2;
        _hasMore = rows.length >= _pageSize;
        _loading = false;
      });
      return;
    }
    if (_loadingMore || !_hasMore || _loading) return;
    final generation = _generation;
    setState(() => _loadingMore = true);
    final rows = await _fetchPage(_page);
    if (!mounted || generation != _generation) return;
    setState(() {
      _works = [..._works, ...rows];
      _page += 1;
      _hasMore = rows.length >= _pageSize;
      _loadingMore = false;
    });
  }

  static const _pageSize = 30;

  Future<List<Drama>> _fetchPage(int page) async {
    // 本地专属分类（排行榜/主分类/厂牌）不走在线：站源没有这些分类，
    // 蜘蛛会静默回落到“最新”分片，点分类出的却是首页最新。搜词时保持
    // 原样（搜索本来就是全站搜，不认分类）。
    if (!(_query.isEmpty && nvkuCategoryIsLocalOnly(_category))) {
      try {
        final result = await widget.repository.catalog(
          nvkuSourceId,
          page: page,
          query: _query,
          category: _category,
        );
        if (result.items.isNotEmpty) return result.items;
        if (_query.isNotEmpty || page > 1) return result.items;
      } catch (_) {
        if (mounted && !_offline) setState(() => _offline = true);
      }
    }
    // 本地兜底：站被挡/取不到时用本地 whos 库与视频库顶上，分类照旧可用。
    final library = WhosLocalLibrary.shared;
    if (!await library.ensureLoaded()) return const [];
    final rows = await library.pageAsync(
      category: _localCategoryFor(_category),
      videoCategory: _videoCategoryFor(_category),
      query: _query,
      page: page,
      pageSize: _pageSize,
    );
    return [
      for (final work in rows) whosLocalToDrama(work, source: nvkuSourceId),
    ];
  }

  /// 站点分类 → 本地库分类：站点分类（c0/c1/c2/c7）库里没有对应
  /// 维度，落回「最新」；其余 new/rank/brand: 两边同名直接用。
  String _localCategoryFor(String category) {
    if (category.startsWith('brand:') ||
        category == 'rank' ||
        category == 'new') {
      return category;
    }
    return 'new';
  }

  /// 选中分类 → 视频主分类名（供本地兜底按主分类筛库）：
  /// 站点分类 c0/c1… 的名字就是主分类名（“有码 · 251867”去尾数），
  /// 主分类标签 main:xxx 直接取冒号后的名字；最新/排行/厂牌不过滤。
  String _videoCategoryFor(String category) =>
      nvkuVideoCategoryFor(category, _siteCategories);

  /// 分类名去尾数：“有码 · 251867”→“有码”；没尾数原样返回。
  static String _cleanCategoryName(String name) =>
      cleanNvkuCategoryName(name);

  /// 全部可点标签（首页与分类页共用）：站点分类打头，本地分类
  /// （最新/排行/厂牌）随后，库里主分类补在最后——站点已有的
  /// 主分类（同名）不重复摆，站被挡时主分类标签照样全在。
  List<CatalogCategory> _allCategories() => nvkuAllCategories(
    _siteCategories,
    _localCategories,
    _mainCategories,
  );

  Future<void> _loadFavorites() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_favKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final list = (jsonDecode(raw) as List)
          .whereType<Map>()
          .map((row) => _FavItem.fromJson(Map<String, dynamic>.from(row)))
          .toList();
      if (!mounted) return;
      setState(() => _favorites = list);
    } catch (_) {
      // 坏数据不影响页面。
    }
  }

  Future<void> _toggleFavorite(Drama drama) async {
    final hit = _favorites.indexWhere((row) => row.id == drama.id);
    final next = List<_FavItem>.of(_favorites);
    if (hit >= 0) {
      next.removeAt(hit);
    } else {
      next.insert(
        0,
        _FavItem(
          id: drama.id,
          source: drama.source,
          title: drama.title,
          cover: drama.cover,
          code: drama.tags.isNotEmpty ? drama.tags.first : '',
        ),
      );
    }
    setState(() => _favorites = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _favKey,
      jsonEncode([for (final row in next) row.toJson()]),
    );
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(hit >= 0 ? '已取消收藏' : '已收藏')));
  }

  bool _isFavorite(String id) => _favorites.any((row) => row.id == id);

  Future<void> _play(Drama drama) async {
    try {
      final detail = await widget.repository.detail(drama);
      if (!mounted) return;
      if (detail.episodes.isEmpty) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('这条暂时没有可播地址')));
        return;
      }
      await pushPlayer<void>(
        context,
        detail: detail,
        initialIndex: 0,
        repository: widget.repository,
        store: widget.store,
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('这条暂时取不到播放地址')));
    }
  }

  void _submitSearch(String value) {
    final next = value.trim();
    // 女优页签（2026-11-21）：这条搜索框由演员列表页接管（同一个
    // controller，列表自己 debounce 搜索），这里不再拿它搜作品，
    // 免得把「首页」那套作品列表也一起刷一遍。
    if (_tab == 2) {
      setState(() {});
      return;
    }
    if (next == _query) return;
    setState(() => _query = next);
    unawaited(_loadWorks(reset: true));
  }

  void _pickCategory(String id) {
    if (_category == id) return;
    setState(() => _category = id);
    unawaited(_loadWorks(reset: true));
  }

  /// 影片库入口（2026-11-22：主树此前没有通往 FilmLibraryPage 的
  /// 入口——列表页右上角的按钮 2026-11-21 按用户令删掉了；活树是靠
  /// 底部五页签胶囊栏进，本页保留四页签不接五页签，入口改放在
  /// 顶栏搜索框旁的霓虹药丸钮上，独立/内嵌两种模式都看得见。
  /// 排行榜入口不动：女优页签内嵌工具栏里的奖杯钮（列表页
  /// _toolbarActions 的 open-actress-ranking）。
  void _openFilmLibrary() {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => FilmLibraryPage(
          database: widget.database ?? SqfliteActressDatabase.instance,
          repository: widget.repository,
          store: widget.store,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Neon.bg,
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _topBar(),
            Expanded(
              // 进库不重载（内层）：四个页签用 IndexedStack 常驻，切走
              // 再回来状态还在——女优列表页不再每次重跑 _bootstrap，
              // 首页/分类的滚动位置也保住。女优 tab 第一次点到时才建
              // （_actressTabVisited），不提前跑它的开库流程。
              child: IndexedStack(
                index: _tab,
                children: [
                  _homeTab(),
                  _categoryTab(),
                  _actressTabVisited
                      ? _actressTab()
                      : const SizedBox.shrink(),
                  _favoriteTab(),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: _bottomTabs(),
    );
  }

  /// 底部四页签切换：点到女优 tab 时记下已访问（下次起常驻）。
  void _selectTab(int index) {
    setState(() {
      if (index == 2) _actressTabVisited = true;
      _tab = index;
    });
  }

  /// 顶栏（2026-11-22 霓虹化：照活树改版走霓虹配色——深紫底 +
  /// 紫底边，与 actressNeonAppBar 同一套色；不改成真 AppBar，
  /// 搜索框本来就嵌在顶栏里、showTitle=false 内嵌时宿主已有
  /// 自己的顶栏，再套一层 AppBar 会叠两条栏）。
  Widget _topBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 9),
      decoration: BoxDecoration(
        color: Neon.bg,
        border: Border(
          bottom: BorderSide(color: Neon.violet.withValues(alpha: .55)),
        ),
      ),
      child: Column(
        children: [
          // 2026-11-22 用户令（顶栏合并全部在顶部）：这一页嵌在片库顶栏
          // 里时（showTitle=false），外层已经有品牌条了，这里不能再出
          // 一条“女优库 + 本地库 + 刷新”，只留搜索框，避免两条顶栏。
          if (widget.showTitle) ...[
            Row(
            children: [
              Flexible(
                child: Text(
                  // 2026-11-24 文件夹视图：顶栏标题显示当前数据库名
                  // （例如“女优库.db”），只当标题/标识、说明现在读
                  // 的是哪个库；库名不做分类（老令不变）。没绑上库时
                  // 回落显示“女优库”。
                  _dbTitle.isEmpty ? '女优库' : _dbTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Neon.text,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                    letterSpacing: .5,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: Neon.surface,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _offline ? '本地库' : '在线 + 本地',
                  style: const TextStyle(
                    color: Neon.textDim,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '刷新',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.refresh_rounded, color: Neon.textDim, size: 20),
                onPressed: () => unawaited(_boot(refresh: true)),
              ),
            ],
          ),
            const SizedBox(height: 8),
          ],
          // 2026-11-24 文件夹视图：内嵌进片库顶栏时（showTitle=false）
          // 宿主已有自己的顶栏，这里不另出标题行；但当前库名还是要让
          // 用户在顶部一眼看到（说明现在读的是哪个库），只给一行小字
          // 标识，不恢复被禁的那条“女优库 + 本地库 + 刷新”标题行。
          if (!widget.showTitle && _dbTitle.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  const Icon(
                    Icons.folder_rounded,
                    size: 13,
                    color: Neon.textDim,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      '当前库：$_dbTitle',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Neon.textDim,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('nvku-search'),
                  controller: _search,
                  onSubmitted: _submitSearch,
                  textInputAction: TextInputAction.search,
                  style: const TextStyle(color: Neon.text, fontSize: 15),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: _tab == 2 ? '搜女优名 / 番号' : '搜番号 / 片名 / 女优',
                    hintStyle: const TextStyle(color: Neon.textDim, fontSize: 14),
                    prefixIcon: const Icon(Icons.search, color: Neon.textDim, size: 20),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.close, color: Neon.textDim, size: 18),
                            onPressed: () {
                              _search.clear();
                              if (_tab == 2) {
                                setState(() {});
                              } else {
                                _submitSearch('');
                              }
                            },
                          ),
                    filled: true,
                    fillColor: Neon.surface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(
                        color: Neon.violet.withValues(alpha: .55),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide(color: Neon.cyan),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ActressNeonPill(
                key: const ValueKey('nvku-open-film-library'),
                label: '影片库',
                selected: false,
                compact: true,
                onTap: _openFilmLibrary,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 底部四页签（2026-11-22：保留主树首页 / 分类 / 女优 / 收藏
  /// 四页签，不换成活树的五页签胶囊栏；只做霓虹样式适配——深紫底
  /// + 紫顶边，选中态走霓虹青、未选中走次字色）。
  Widget _bottomTabs() {
    const items = [
      (Icons.grid_view_rounded, '首页'),
      (Icons.category_outlined, '分类'),
      (Icons.face_retouching_natural, '女优'),
      (Icons.star_border_rounded, '收藏'),
    ];
    return Container(
      decoration: BoxDecoration(
        color: Neon.bg.withValues(alpha: .95),
        border: Border(
          top: BorderSide(color: Neon.violet.withValues(alpha: .5)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++)
              Expanded(
                child: InkWell(
                  onTap: () => _selectTab(i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 9),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          items[i].$1,
                          size: 21,
                          color: _tab == i ? Neon.cyan : Neon.textDim,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          items[i].$2,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: _tab == i
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: _tab == i ? Neon.cyan : Neon.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String title, String note) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(2, 16, 2, 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(
            title,
            style: const TextStyle(
              color: Neon.text,
              fontSize: 15,
              fontWeight: FontWeight.w700,
            ),
          ),
          const Spacer(),
          Text(note, style: const TextStyle(color: Neon.textDim, fontSize: 12)),
        ],
      ),
    );
  }

  /// 文件夹区右上角的说明：类型数 + 总部数；还没查出来时如实写
  /// 加载中，库里没有 type_name 维度时如实写没有文件夹。
  String _foldersSummary() {
    if (!_foldersLoaded) return '加载中…';
    if (_folders.isEmpty) return '这个库没有类型文件夹';
    final total = _folders.fold<int>(0, (sum, f) => sum + f.$2);
    return '${_folders.length} 个类型 · 共 $total 部';
  }

  Widget _homeTab() {
    final cats = _allCategories();
    return RefreshIndicator(
      color: _pk,
      backgroundColor: Neon.surface,
      onRefresh: () => _boot(refresh: true),
      child: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          // 2026-11-24 文件夹视图：首页最顶是类型文件夹网格（一级
          // 分类，照百合截图），点文件夹切到分类 tab 看该类型视频；
          // 下面才是原来的分类胶囊 + 最新上架作品。搜的时候文件夹
          // 先藏起来（文件夹计数不认搜索词，搜的是作品）。
          if (_query.isEmpty) ...[
            _sectionTitle('类型文件夹', _foldersSummary()),
            _buildTagRow(),
            if (_foldersLoading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: CircularProgressIndicator(color: _pk),
                ),
              )
            else if (_folders.isEmpty && _foldersLoaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text(
                  '暂无文件夹：这个数据库没有 type_name 分类',
                  style: TextStyle(color: Neon.textDim),
                ),
              )
            else
              ActressTypeFolderGrid(
                folders: _folders,
                covers: _folderCovers,
                onOpen: (name) => unawaited(_openFolder(name)),
              ),
          ],
          // 2026-11-22 用户令「分类不是卡片」：分类改成一条横向胶囊
          // 标签，置顶放在作品前面（原来是排在作品下面的两列卡片
          // 网格，既占地方又不像分类）。
          if (cats.isNotEmpty && _query.isEmpty)
            _categoryChips(
              cats,
              padding: const EdgeInsets.fromLTRB(0, 8, 0, 4),
            ),
          _sectionTitle(
            _query.isEmpty ? _currentCategoryLabel() : '搜索结果',
            _query.isEmpty ? '按发行日期' : _query,
          ),
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 40),
              child: Center(child: CircularProgressIndicator(color: _pk)),
            )
          else if (_works.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 40),
              child: Center(
                child: Text(
                  _query.isEmpty ? '暂时取不到作品' : '没有找到“$_query”',
                  style: const TextStyle(color: Neon.textDim),
                ),
              ),
            )
          else
            _workGrid(_works, height: null),
          if (_loadingMore)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(child: CircularProgressIndicator(color: _pk)),
            ),
        ],
      ),
    );
  }

  /// 当前选中分类的展示名：最新上架是“最新上架”，其余取标签的干净名
  /// （站点分类去尾数、主分类标签取冒号后、厂牌取展示名）。
  String _currentCategoryLabel() {
    if (_category == 'new') return '最新上架';
    if (_category.startsWith('main:')) {
      return _category.substring('main:'.length).trim();
    }
    for (final cat in _allCategories()) {
      if (cat.id == _category) return _cleanCategoryName(cat.name);
    }
    return '最新上架';
  }

  /// 分类胶囊条（首页与分类页共用）：横向滚动的一排霓虹药丸钮，
  /// 选中项用紫→青渐变 + 辉光，不占版面、不像卡片。
  /// （2026-11-22 照活树改版：ChoiceChip 换成 ActressNeonPill；
  /// 横向 ListView 里药丸钮会被拉满 46 高，外面套 Center 定高。）
  Widget _categoryChips(
    List<CatalogCategory> cats, {
    EdgeInsets padding = const EdgeInsets.fromLTRB(12, 8, 12, 6),
  }) {
    return SizedBox(
      height: 46,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: padding,
        itemCount: cats.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final cat = cats[index];
          final on = _category == cat.id;
          return Center(
            child: ActressNeonPill(
              key: ValueKey('nvku-chip-${cat.id}'),
              label: cat.name,
              selected: on,
              onTap: () => _pickCategory(cat.id),
            ),
          );
        },
      ),
    );
  }

  Widget _categoryTab() {
    // 2026-11-24 文件夹视图：从首页点文件夹进来时，分类 tab 显示
    // 该类型的视频列表（“‹ 全部类型”退回）；修仙版分类页原来的
    // 站点分类 + 作品网格原样保留，没开文件夹时照旧显示。
    // 搜的时候显示搜索结果（原来的作品网格），文件夹计数不认搜索词。
    final open = _openFolderName;
    if (open != null && _query.isEmpty) {
      return Column(
        children: [
          _buildTagRow(),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            child: Row(
              children: [
                ActressNeonPill(
                  key: const ValueKey('folder-back-all'),
                  label: '‹ 全部类型',
                  selected: false,
                  onTap: _closeFolder,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    _folderTotal < 0
                        ? '$open · 加载中…'
                        : '$open · 共$_folderTotal条',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Neon.text,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _folderLoading
                ? const Center(
                    child: CircularProgressIndicator(color: _pk),
                  )
                : _folderError.isNotEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _folderError,
                          style: const TextStyle(color: Neon.textDim),
                        ),
                        const SizedBox(height: 12),
                        TextButton(
                          key: const ValueKey('folder-retry'),
                          onPressed: () =>
                              unawaited(_loadFolderWorks(reset: true)),
                          child: const Text('点我重试'),
                        ),
                      ],
                    ),
                  )
                : _folderWorks.isEmpty
                ? const Center(
                    child: Text(
                      '这个类型里没有符合条件的作品',
                      style: TextStyle(color: Neon.textDim),
                    ),
                  )
                : GridView.builder(
                    controller: _folderScroll,
                    padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                    itemCount:
                        _folderWorks.length + (_folderHasMore ? 1 : 0),
                    gridDelegate:
                        const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 130,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 10,
                          childAspectRatio: 0.56,
                        ),
                    itemBuilder: (context, index) {
                      if (index >= _folderWorks.length) {
                        if (_folderLoadMoreFailed) {
                          return Center(
                            child: TextButton(
                              key: const ValueKey('folder-load-more-retry'),
                              onPressed: () =>
                                  unawaited(_loadFolderWorks()),
                              child: const Text('加载失败，点我重试'),
                            ),
                          );
                        }
                        return const Center(
                          child: CircularProgressIndicator(color: _pk),
                        );
                      }
                      final entry = _folderWorks[index];
                      return ActressFolderVideoCard(
                        entry: entry,
                        onTap: () => unawaited(_openFolderFilm(entry)),
                        onPlay: entry.playable
                            ? () => unawaited(_playFolderFilm(entry))
                            : null,
                      );
                    },
                  ),
          ),
        ],
      );
    }
    final cats = _allCategories();
    return Column(
      children: [
        if (cats.isNotEmpty) _categoryChips(cats),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator(color: _pk))
              : _works.isEmpty
              ? Center(
                  child: Text(
                    _query.isEmpty ? '这个分类暂时取不到作品' : '没有找到“$_query”',
                    style: const TextStyle(color: Neon.textDim),
                  ),
                )
              : GridView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(12, 6, 12, 24),
                  itemCount: _works.length + (_hasMore ? 1 : 0),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 130,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 10,
                    childAspectRatio: 0.56,
                  ),
                  itemBuilder: (context, index) {
                    if (index >= _works.length) {
                      return const Center(
                        child: CircularProgressIndicator(color: _pk),
                      );
                    }
                    return _workCard(_works[index]);
                  },
                ),
        ),
      ],
    );
  }

  Widget _workGrid(List<Drama> works, {double? height}) {
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: works.length,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 130,
        mainAxisSpacing: 12,
        crossAxisSpacing: 10,
        childAspectRatio: 0.56,
      ),
      itemBuilder: (context, index) => _workCard(works[index]),
    );
  }

  Widget _workCard(Drama drama) {
    final code = drama.tags.isNotEmpty ? drama.tags.first : '';
    final fav = _isFavorite(drama.id);
    return InkWell(
      key: ValueKey('nvku-work-${drama.id}'),
      onTap: () => unawaited(_play(drama)),
      borderRadius: BorderRadius.circular(10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              decoration: actressNeonCardDecoration(radius: 10),
              clipBehavior: Clip.antiAlias,
              child: Stack(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      color: Neon.surface,
                      width: double.infinity,
                      height: double.infinity,
                      child: drama.cover.isEmpty
                          ? Center(
                              child: Text(
                                code.isEmpty ? 'NV' : code,
                                style: const TextStyle(
                                  color: Neon.textDim,
                                  fontSize: 12,
                                ),
                              ),
                            )
                          : Image.network(
                              drama.cover,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) =>
                                  const SizedBox.shrink(),
                            ),
                    ),
                  ),
                  // 首页卡片本来点主体就直接播（不进详情），这里只补一个
                  // 可见的播放键样子，不改点按行为。
                  const Center(child: PosterPlayBadge(size: 48)),
                  Positioned(
                    right: 2,
                    top: 2,
                    child: GestureDetector(
                      onTap: () => unawaited(_toggleFavorite(drama)),
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: const BoxDecoration(
                          color: Color(0xCC000000),
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          fav ? Icons.star : Icons.star_border,
                          size: 15,
                          color: fav ? Neon.pink : Neon.textDim,
                        ),
                      ),
                    ),
                  ),
                  if (drama.onlineDate.isNotEmpty)
                    Positioned(
                      left: 4,
                      bottom: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xB3000000),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          drama.onlineDate,
                          style: const TextStyle(
                            color: Neon.text,
                            fontSize: 10,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            drama.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Neon.text,
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }

  Widget _actressTab() {
    return ActressListPage(
      key: const ValueKey('nvku-actress-list'),
      repository: widget.repository,
      store: widget.store,
      database: widget.database,
      showTitle: false,
      // 2026-11-21 用户令：女优页签里不许再冒第二个搜索框——搜索只用
      // 顶栏那一条，本页监听同一个输入框（搜索框置顶、不随列表滚）。
      externalSearch: _search,
    );
  }

  Widget _favoriteTab() {
    if (_favorites.isEmpty) {
      return const Center(
        child: Text(
          '还没有收藏，点卡片右上角的星',
          style: TextStyle(color: Neon.textDim),
        ),
      );
    }
    return GridView.builder(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
      itemCount: _favorites.length,
      gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: 130,
        mainAxisSpacing: 12,
        crossAxisSpacing: 10,
        childAspectRatio: 0.56,
      ),
      itemBuilder: (context, index) {
        final row = _favorites[index];
        return _workCard(
          Drama(
            id: row.id,
            source: row.source,
            sourceId: row.id,
            title: row.title,
            cover: row.cover,
            tags: [if (row.code.isNotEmpty) row.code],
          ),
        );
      },
    );
  }
}

/// 收藏项：只留卡片和播放要用的字段（不存整条 Drama）。
class _FavItem {
  const _FavItem({
    required this.id,
    required this.source,
    required this.title,
    this.cover = '',
    this.code = '',
  });

  final String id;
  final String source;
  final String title;
  final String cover;
  final String code;

  Map<String, dynamic> toJson() => {
    'id': id,
    'source': source,
    'title': title,
    'cover': cover,
    'code': code,
  };

  factory _FavItem.fromJson(Map<String, dynamic> json) => _FavItem(
    id: json['id'] as String? ?? '',
    source: json['source'] as String? ?? '',
    title: json['title'] as String? ?? '',
    cover: json['cover'] as String? ?? '',
    code: json['code'] as String? ?? '',
  );
}
