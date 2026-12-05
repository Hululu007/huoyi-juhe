import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../actress/actress_db_market.dart';
import '../actress/actress_db_package.dart';
import 'apk_plugin_repo.dart';
import 'apk_plugin_stations.dart';
import 'core_market.dart';
import 'ds_app_installer.dart';
import 'ds_resource_packs.dart';
import 'module_install.dart';
import 'source_file_intake.dart';
import 'source_registry.dart';

/// 三端统一市场 · 凡人侧 store（2026-12-04 用户定版「三端通用
/// 一个市场」，写法对齐鸿蒙番茄原装 PluginMarketStore）：
///
/// - 索引只有一个来源（fanren-apk-plugins/index.json），缓存
///   落 SharedPreferences，断网/失败回退上次缓存；
/// - 条目一律可见：plugins / DS 格式条目 / cores 三段全建模，
///   装不装由条目自带的把关结论（usable + 中文原因）明示，
///   解析层不静默丢条目（cores 被跳条目带跳过账进列表）；
/// - 安装分发顺序钉死：把关先拒 → 下载 → 校验 → 按形态落
///   本树已有的消费端（站点包→装载器、数据库包→女优库导入
///   任务、DS apk→系统安装器、DS 资源包→落盘店、核心→核心
///   导入链），不另起第二套运行时；
/// - 已装账不在本 store 另立一本：站点包看装载器账、数据库
///   看导入库激活记录、核心看核心槽登记、资源包看资源店账
///   （界面层聚合，与统一规格「已装账一本」在语义上等价、
///   形态差异已在规格里登记）。
///
/// 模板与本实现的形态差异（统一规格对表项）：模板把已装账
/// 记在市场自己的一本 prefs 账里；凡人各形态的账本来就在
/// 各消费端、且带版本/激活语义，市场再抄一本会双账打架，
/// 故凡人侧聚合不另记。

/// 安装进度回调：0..1 + 阶段文案（模板同款签名）。
typedef MarketProgress = void Function(double value, String label);

/// 市场安装结果（界面据此给中文文案，不露技术原文）。
class MarketInstallOutcome {
  const MarketInstallOutcome({
    required this.ok,
    required this.message,
    this.routedToDbJob = false,
  });

  final bool ok;
  final String message;

  /// 本次安装转交给了女优库导入任务（市场数据库包/本地数据
  /// 库包文件）：界面据此打开导入进度窗续看。
  final bool routedToDbJob;
}

/// 市场条目的安装分发路（把关与点装共用同一判定）。
enum MarketEntryRoute {
  /// fxp1 站点包（含女优库索引数据包）：下载→装载器落盘。
  stationPackage,

  /// 女优库数据库包：下载→导入任务→统一导入分发。
  dbPackage,

  /// 模块包（如演员库模块）：下载→校验→模块安装器解包
  /// 登记（module_install.dart），不走站点包装载器。
  modulePackage,

  /// DS 独立应用：下载→系统安装器。
  dsApp,

  /// DS 游戏资源包：下载→解压落盘。
  dsPack,

  /// 核心：下载→核心导入链（三道门在导入器里）。
  core,

  /// 不可装：只出中文原因。
  blocked,
}

/// 统一市场条目（plugins/DS/cores 三段同模）。
class MarketEntry {
  const MarketEntry({
    required this.key,
    required this.name,
    required this.version,
    required this.categoryLabel,
    required this.route,
    required this.usable,
    this.blockReason = '',
    this.size = 0,
    this.stations = 0,
    this.repoEntry,
    this.dsEntry,
    this.coreEntry,
  });

  /// 列表内唯一键（带段前缀，防三段 id 撞车）。
  final String key;
  final String name;
  final String version;

  /// 呈现分类（分类条据此出）：条目自带 category 优先，缺省
  /// 按段归类（站点包/数据/数据库/DS 应用/运行时组件/核心库）。
  final String categoryLabel;

  final MarketEntryRoute route;

  /// 能不能点装（红绿点与点装拒因共用这一判定）。
  final bool usable;

  /// 不可装的中文原因（usable 时为空串）。
  final String blockReason;

  final int size;
  final int stations;

  final ApkRepoEntry? repoEntry;
  final DsMarketEntry? dsEntry;
  final CoreRepoEntry? coreEntry;

  bool get isDb => route == MarketEntryRoute.dbPackage;
}

/// 把一份索引建成统一条目表（纯函数）：三段全列——含红点
/// 条目（模块/海阔/格式不对/缺校验/DS 不支持形态/env 组件/
/// 平台不对的核心/cores 被跳条目），把关结论逐条带原因。
List<MarketEntry> buildMarketEntries(
  ApkRepoIndex index, {
  List<CoreRepoSkip> coreSkips = const [],
  String? hostPlatform,
}) {
  final host = hostPlatform ?? currentCorePlatformId();
  final entries = <MarketEntry>[];
  for (final entry in index.entries) {
    final isDb = entry.pluginId == ActressDbPackage.packageId;
    final isModule = entry.pluginId.contains('.module.');
    final reason = fanrenBlockReasonOf(entry);
    entries.add(
      MarketEntry(
        key: 'pkg:${entry.pluginId}',
        name: entry.name,
        version: entry.version,
        // 模块条目的索引分类是原始值「app」（不在分类序
        // 里）：归到「模块」正经类目，不单独露一个 app 页签。
        categoryLabel: isModule
            ? '模块'
            : entry.category.isNotEmpty
            ? entry.category
            : (isDb ? '数据库' : '站点包'),
        route: reason.isNotEmpty
            ? MarketEntryRoute.blocked
            : isDb
            ? MarketEntryRoute.dbPackage
            : isModule
            ? MarketEntryRoute.modulePackage
            : MarketEntryRoute.stationPackage,
        usable: reason.isEmpty,
        blockReason: reason,
        size: entry.size,
        stations: entry.stations,
        repoEntry: entry,
      ),
    );
  }
  for (final entry in visibleDsMarketEntries(index.dsEntries)) {
    entries.add(
      MarketEntry(
        key: 'ds:${entry.id}',
        name: entry.name,
        version: entry.version,
        categoryLabel: entry.blockReason.contains('运行时组件')
            ? '运行时组件'
            : 'DS 应用',
        route: !entry.usable
            ? MarketEntryRoute.blocked
            : entry.isGamePack
            ? MarketEntryRoute.dsPack
            : MarketEntryRoute.dsApp,
        usable: entry.usable,
        blockReason: entry.blockReason,
        size: entry.size,
        dsEntry: entry,
      ),
    );
  }
  for (final entry in index.cores) {
    final platformOk = entry.platform == host;
    entries.add(
      MarketEntry(
        key: 'core:${entry.id}',
        name: entry.name,
        version: entry.version,
        categoryLabel: '核心库',
        route: platformOk ? MarketEntryRoute.core : MarketEntryRoute.blocked,
        usable: platformOk,
        blockReason: platformOk
            ? ''
            : '这是 ${entry.platform} 平台的核心，本机是 $host，装不了',
        size: entry.size,
        coreEntry: entry,
      ),
    );
  }
  for (final skip in coreSkips) {
    entries.add(
      MarketEntry(
        key: 'core-skip:${skip.id}:${skip.reason}',
        name: skip.name.isNotEmpty
            ? skip.name
            : (skip.id.isNotEmpty ? skip.id : '未命名核心'),
        version: '',
        categoryLabel: '核心库',
        route: MarketEntryRoute.blocked,
        usable: false,
        blockReason: skip.reason,
      ),
    );
  }
  return entries;
}

/// 市场分类条顺序（模板同款：固定序在前、其余按出现序补）。
const List<String> kMarketCategoryOrder = [
  '全部插件',
  '站点包',
  '影视',
  '短剧',
  '听书',
  '小说',
  '漫画',
  '数据',
  '数据库',
  '模块',
  'DS 应用',
  '运行时组件',
  '核心库',
];

/// 由条目表推分类条（只按真实出现的分类出，含不可装条目的
/// 分类——分类条从全部条目出，不从可装子集出）。
List<String> marketCategoriesOf(List<MarketEntry> entries) {
  final present = <String>{'全部插件'};
  for (final entry in entries) {
    if (entry.categoryLabel.isNotEmpty) present.add(entry.categoryLabel);
  }
  final ordered = <String>[
    for (final name in kMarketCategoryOrder)
      if (present.contains(name)) name,
    for (final name in present)
      if (!kMarketCategoryOrder.contains(name)) name,
  ];
  return ordered;
}

/// 市场数据层（模板同款：单例 + 缓存索引 + 安装分发）。
class PluginMarketStore {
  PluginMarketStore({
    ApkPluginRepo? repo,
    ApkPluginStations? stations,
    DsAppInstaller? dsInstaller,
    DsResourcePackStore? resourceStore,
    CoreMarketInstaller? coreInstaller,
    Future<bool> Function(ApkRepoEntry entry)? dbStarter,
    Future<bool> Function(File file, String displayName)? dbLocalStarter,
  }) : _repo = repo ?? ApkPluginRepo(),
       _stations = stations ?? ApkPluginStations.instance,
       _dsInstaller = dsInstaller ?? DsAppInstaller.instance,
       _resourceStore = resourceStore ?? DsResourcePackStore.instance,
       _coreInstaller = coreInstaller ?? CoreMarketInstaller(),
       _dbStarter = dbStarter,
       _dbLocalStarter = dbLocalStarter;

  static final PluginMarketStore instance = PluginMarketStore();

  static const String _cacheKey = 'fanren_market_index_cache_v1';

  final ApkPluginRepo _repo;
  final ApkPluginStations _stations;
  final DsAppInstaller _dsInstaller;
  final DsResourcePackStore _resourceStore;
  final CoreMarketInstaller _coreInstaller;
  final Future<bool> Function(ApkRepoEntry entry)? _dbStarter;
  final Future<bool> Function(File file, String displayName)? _dbLocalStarter;

  ApkRepoIndex? _index;
  List<CoreRepoSkip> _coreSkips = const [];
  bool _loading = false;

  ApkRepoIndex? get index => _index;
  List<CoreRepoSkip> get coreSkips => _coreSkips;
  bool get loading => _loading;

  Future<SharedPreferences> get _prefs => SharedPreferences.getInstance();

  /// 模块装/卸成功后刷新演员库门控（2026-12-05）：门控 load
  /// 带缓存、RootShell 只在启动时读一次，不刷新的话会话内装完
  /// 底栏不出「演员库」页签、卸完也不收。刷新失败不回滚装机
  /// 结果——入口下次启动自会按已装账出现。
  Future<void> _refreshActressGate() async {
    try {
      await ActressModuleGate.instance.load(force: true);
    } catch (_) {}
  }

  /// 读索引：缓存优先（不 refresh 时先出缓存、界面立刻可用），
  /// refresh 走网络；网络失败回退缓存（模板同款口径）。
  Future<ApkRepoIndex> loadIndex({bool refresh = false}) async {
    if (_loading && _index != null) return _index!;
    _loading = true;
    try {
      final prefs = await _prefs;
      if (!refresh) {
        final cached = prefs.getString(_cacheKey);
        if (cached != null && cached.isNotEmpty) {
          final parsed = _parseIndexText(cached);
          if (parsed != null) {
            _index = parsed;
            return parsed;
          }
        }
      }
      try {
        final text = await _repo.fetchIndexText();
        final parsed = _parseIndexText(text);
        if (parsed != null) {
          _index = parsed;
          await prefs.setString(_cacheKey, text);
          return parsed;
        }
      } catch (_) {
        // 网络失败回退缓存（下面统一处理）。
      }
      final cached = prefs.getString(_cacheKey);
      if (cached != null && cached.isNotEmpty) {
        final parsed = _parseIndexText(cached);
        if (parsed != null) {
          _index = parsed;
          return parsed;
        }
      }
      if (_index != null) return _index!;
      throw const FormatException('仓库加载失败，请稍后重试');
    } finally {
      _loading = false;
    }
  }

  ApkRepoIndex? _parseIndexText(String text) {
    try {
      final parsed = parseApkRepoIndex(text, indexUrl: _repo.indexUrl);
      try {
        final decoded = jsonDecode(text);
        _coreSkips =
            parseCoreRepoEntriesDetailed(
              decoded is Map ? decoded['cores'] : null,
              indexUrl: _repo.indexUrl,
            ).skips;
      } catch (_) {
        _coreSkips = const [];
      }
      return parsed;
    } catch (_) {
      return null;
    }
  }

  /// 安装一个条目：把关先拒 → 按形态分发到本树消费端。
  Future<MarketInstallOutcome> install(
    MarketEntry entry, {
    MarketProgress? onProgress,
  }) async {
    if (!entry.usable || entry.route == MarketEntryRoute.blocked) {
      return MarketInstallOutcome(
        ok: false,
        message: entry.blockReason.isNotEmpty
            ? entry.blockReason
            : '这个插件本机装不了',
      );
    }
    try {
      switch (entry.route) {
        case MarketEntryRoute.dbPackage:
          onProgress?.call(0.05, '正在准备数据库下载…');
          final starter =
              _dbStarter ??
              ((e) => ActressDbMarketImport.start(entry: e));
          await starter(entry.repoEntry!);
          return const MarketInstallOutcome(
            ok: true,
            message: '已转后台导入：进度在演员库「数据库管理」页实时可见，导完直接能用',
            routedToDbJob: true,
          );
        case MarketEntryRoute.stationPackage:
          onProgress?.call(0.05, '正在连接插件源…');
          final install = await _repo.installFromRepo(
            entry.repoEntry!,
            onProgress: (progress) {
              final order = [
                ApkInstallPhase.reading,
                ApkInstallPhase.verifying,
                ApkInstallPhase.unpacking,
                ApkInstallPhase.registering,
              ];
              final idx = order.indexOf(progress.phase);
              onProgress?.call(
                idx < 0 ? 0.95 : (idx + 1) / (order.length + 1),
                progress.detail ?? progress.label,
              );
            },
          );
          onProgress?.call(1, '安装完成');
          return MarketInstallOutcome(
            ok: true,
            message: apkPluginInstallSummaryOf(install),
          );
        case MarketEntryRoute.modulePackage:
          onProgress?.call(0.05, '正在连接插件源…');
          final tempFile = await _repo.downloadToTempFile(entry.repoEntry!);
          try {
            onProgress?.call(0.6, '正在安装模块…');
            final result = await FxpModuleInstaller.installFromFile(tempFile);
            onProgress?.call(1, '安装完成');
            await _refreshActressGate();
            return MarketInstallOutcome(
              ok: true,
              message: result.sources > 0
                  ? '模块「${entry.name}」已安装，${result.sources} 个源已接入，演员库里能直接用'
                  : '模块「${entry.name}」已安装',
            );
          } finally {
            final tempDir = tempFile.parent;
            if (await tempDir.exists()) await tempDir.delete(recursive: true);
          }
        case MarketEntryRoute.dsApp:
          onProgress?.call(0.3, '正在下载…');
          final failure = await _dsInstaller.downloadAndLaunchInstall(
            entry.dsEntry!,
          );
          if (failure != null) {
            return MarketInstallOutcome(ok: false, message: failure.message);
          }
          return MarketInstallOutcome(
            ok: true,
            message: '已打开系统安装器，请按提示完成「${entry.name}」的安装',
          );
        case MarketEntryRoute.dsPack:
          onProgress?.call(0.3, '正在下载…');
          await _resourceStore.install(entry.dsEntry!);
          return MarketInstallOutcome(ok: true, message: '「${entry.name}」已安装');
        case MarketEntryRoute.core:
          onProgress?.call(0.2, '正在校验核心…');
          await _coreInstaller.install(entry.coreEntry!);
          onProgress?.call(1, '安装完成');
          return MarketInstallOutcome(
            ok: true,
            message: '核心「${entry.name}」已导入，重启 App 后生效',
          );
        case MarketEntryRoute.blocked:
          return MarketInstallOutcome(ok: false, message: entry.blockReason);
      }
    } on FormatException catch (error) {
      return MarketInstallOutcome(ok: false, message: error.message);
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '安装失败，请稍后重试');
    }
  }

  /// 卸载一个条目（按形态回各自的账）：站点包走装载器卸载
  /// （含已卸载记录，静默更新口径不变）；资源包走资源店；
  /// 数据库/核心不在市场卸载——给出去处文案。
  Future<MarketInstallOutcome> uninstall(MarketEntry entry) async {
    try {
      switch (entry.route) {
        case MarketEntryRoute.stationPackage:
          await _stations.uninstall(entry.repoEntry!.pluginId);
          return MarketInstallOutcome(ok: true, message: '已卸载「${entry.name}」');
        case MarketEntryRoute.modulePackage:
          final removed = await FxpModuleInstaller.uninstall(
            entry.repoEntry!.pluginId,
          );
          if (removed < 0) {
            return const MarketInstallOutcome(ok: false, message: '这个模块还没装过');
          }
          await _refreshActressGate();
          return MarketInstallOutcome(ok: true, message: '已卸载「${entry.name}」');
        case MarketEntryRoute.dsPack:
          await _resourceStore.uninstall(entry.dsEntry!.id);
          return MarketInstallOutcome(ok: true, message: '已卸载「${entry.name}」');
        case MarketEntryRoute.dbPackage:
          return const MarketInstallOutcome(
            ok: false,
            message: '数据库的删除在女优库的数据库管理页里办',
          );
        case MarketEntryRoute.core:
          return const MarketInstallOutcome(
            ok: false,
            message: '核心的恢复内置在设置页「核心库」里办',
          );
        case MarketEntryRoute.dsApp:
          return const MarketInstallOutcome(
            ok: false,
            message: '独立应用请在系统设置里卸载',
          );
        case MarketEntryRoute.blocked:
          return MarketInstallOutcome(ok: false, message: entry.blockReason);
      }
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '卸载失败，请稍后重试');
    }
  }

  /// 从链接/文本装插件（市场右上角「+」，模板同款语义）：
  /// - http(s) 链接先当插件源（订阅）加；不是源再按远程插件
  ///   包下载，按包头分发（数据库包→导入任务，其余→装载器）；
  /// - 其它文本按 .idjplugin 包直接装。
  Future<MarketInstallOutcome> installFromText(String raw) async {
    final text = raw.trim();
    if (text.isEmpty) {
      return const MarketInstallOutcome(ok: false, message: '内容为空');
    }
    final registry = SourceRegistry.instance;
    await registry.load();
    final store = registry.idjStore;
    if (text.startsWith('http://') || text.startsWith('https://')) {
      try {
        final subscription = await store.addSubscription(text);
        return MarketInstallOutcome(
          ok: true,
          message: '已添加插件源「${subscription.displayName}」',
        );
      } catch (_) {
        // 不是订阅列表：按远程插件包再试一次。
      }
      File? tempFile;
      try {
        final response = await http
            .get(Uri.parse(text))
            .timeout(const Duration(seconds: 120));
        if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
          return const MarketInstallOutcome(
            ok: false,
            message: '这个链接装不上，检查后再试',
          );
        }
        final tempDir = await Directory.systemTemp.createTemp(
          'market_link_pkg',
        );
        tempFile = File('${tempDir.path}/package.exe');
        await tempFile.writeAsBytes(response.bodyBytes, flush: true);
        return await installFromLocalFile(tempFile, deleteAfter: true);
      } catch (_) {
        return const MarketInstallOutcome(
          ok: false,
          message: '这个链接装不上，检查后再试',
        );
      }
    }
    try {
      final plugin = await store.installBundleText(text);
      return MarketInstallOutcome(ok: true, message: '已安装插件「${plugin.entry.name}」');
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '这段内容不是插件包');
    }
  }

  /// 本地插件包文件分发（链接直装与向导分流共用）：按包头
  /// pluginId 分——数据库包转导入任务，其余走装载器同一链。
  Future<MarketInstallOutcome> installFromLocalFile(
    File file, {
    bool deleteAfter = false,
  }) async {
    try {
      ApkPackagePeek? peek;
      try {
        peek = await _stations.peekPackageHeader(file);
      } catch (_) {
        peek = null;
      }
      if (peek != null && peek.pluginId == ActressDbPackage.packageId) {
        final starter =
            _dbLocalStarter ??
            ((f, name) => ActressDbMarketImport.startFromLocalFile(
              file: f,
              displayName: name,
            ));
        await starter(file, peek.name);
        return MarketInstallOutcome(
          ok: true,
          message: '数据库开始导入，进度在导入窗里看',
          routedToDbJob: true,
        );
      }
      if (peek != null && peek.pluginId.contains('.module.')) {
        // 本地模块包（链接直装/投放向导同路）：走模块安装器
        // 自解析，不进站点包装载器（它对 module 载荷只会拒装）。
        final result = await FxpModuleInstaller.installFromFile(file);
        await _refreshActressGate();
        return MarketInstallOutcome(
          ok: true,
          message: result.sources > 0
              ? '模块已安装，${result.sources} 个源已接入，演员库里能直接用'
              : '模块已安装',
        );
      }
      final install = await _stations.installFromFile(file);
      return MarketInstallOutcome(ok: true, message: apkPluginInstallSummaryOf(install));
    } on FormatException catch (error) {
      return MarketInstallOutcome(ok: false, message: error.message);
    } catch (_) {
      return const MarketInstallOutcome(ok: false, message: '安装失败，请稍后重试');
    } finally {
      if (deleteAfter) {
        try {
          if (await file.exists()) await file.delete();
          final dir = file.parent;
          if (await dir.exists()) await dir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }
}

/// 安装结果的人话汇总（与 plugin_zone_view 的同名逻辑同口径，
/// store 层自带一份避免反向依赖界面文件）。
String apkPluginInstallSummaryOf(ApkPluginInstall install) {
  final buffer = StringBuffer('已安装「${install.manifest.name}」');
  if (install.entries.isNotEmpty) {
    buffer.write('（${install.entries.length} 个站）');
  }
  for (final result in install.idjResults) {
    if (result.ok) {
      buffer.write('；JS 插件已一并装入');
    } else {
      buffer.write('；JS 插件没能装上：${result.error ?? '请稍后重试'}');
    }
  }
  return buffer.toString();
}
