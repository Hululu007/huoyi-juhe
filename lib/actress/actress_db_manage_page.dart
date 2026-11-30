import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as path;

import '../content_registry.dart';
import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import '../station_library.dart';
import 'actress_db_export.dart';
import 'actress_db_info.dart';
import 'actress_db_kind.dart';
import 'actress_db_meta.dart';
import 'actress_magnet_library.dart';
import 'actress_mytv_bind.dart';
import 'actress_sql_import.dart';
import 'actress_sql_import_controller.dart';
import 'mounted_library.dart';
import 'mounted_library_page.dart';

/// 原生设备通道：导出另存走系统保存框 + 原生流式拷贝
/// （saveFileToUserLocation，MainActivity 实现）。通道不存在
/// （老包/非安卓）时调用抛 MissingPluginException，调用方走
/// file_picker 字节保存兜底。
const _deviceChannel = MethodChannel('moyi/device');

/// 数据库管理页（2026-11-25 用户令：「能导入就要能删除数据库，
/// 要添加一个数据库管理」）。
///
/// 只管演员库内部工作库这一个文件：看信息（作品/女优/地址数、
/// 文件大小、最近导入来源）、导入 .sql、表格导入更新、导出
/// （五种格式选）、备份恢复/删除、删除数据库。
///
/// 与后台任务的协调（同控制器口径）：任一任务在跑时，删除/
/// 恢复/开新任务一律先拦下提示，不许导入写一半和删除打架
/// ——选「拦下」而不是自动取消：删库是不可逆动作，让用户先
/// 自己取消导入或等导完，再回来删，口径更稳。
class ActressDbManagePage extends StatefulWidget {
  const ActressDbManagePage({
    super.key,
    required this.dbPath,
    required this.closeDatabase,
    required this.reloadDatabase,
    this.controller,
    this.infoLoader,
    this.metaLoader,
    this.deleteFiles,
    this.restoreBackupFile,
    this.deleteBackupFile,
    this.clearMeta,
    this.pickSqlFile,
    this.pickTableFile,
    this.magnetStoreOpener,
    this.stationStatusLoader,
    this.stationMetaLoader,
    this.stationBuiltinLoader,
    this.stationImportFromPath,
    this.stationDeleter,
    this.stationRestorer,
    this.dbKindDetector,
    this.repository,
    this.store,
    this.mountStore,
    this.mountScanLoader,
    this.mountFilePicker,
  });

  /// 内部工作库路径。
  final String dbPath;

  /// 关当前库连接（删库/恢复/换库前调，列表页提供）。
  final Future<void> Function() closeDatabase;

  /// 重读列表（库文件变了之后调，列表页提供）。
  final Future<void> Function() reloadDatabase;

  // 以下为可注入接缝（测试用假实现，生产走默认）。
  final ActressDbTaskController? controller;
  final Future<ActressDbInfo> Function(String dbPath)? infoLoader;
  final Future<ActressDbImportMeta?> Function()? metaLoader;
  final Future<void> Function(String dbPath)? deleteFiles;
  final Future<void> Function(String dbPath)? restoreBackupFile;
  final Future<void> Function(String dbPath)? deleteBackupFile;
  final Future<void> Function()? clearMeta;
  final Future<String?> Function()? pickSqlFile;
  final Future<String?> Function()? pickTableFile;
  final Future<MagnetLibraryStore> Function(String dbPath)?
  magnetStoreOpener;

  // 站点库区接缝（测试用假实现，生产走 StationLibrary 默认）。
  final Future<({bool imported, int itemCount, bool backupExists})>
  Function()?
  stationStatusLoader;
  final Future<StationLibraryImportMeta?> Function()? stationMetaLoader;
  // 当前站点数据是不是包内打底（取消激活后的默认态）：管区里
  // 「已随包内置」与「已导入」的呈现区分，生产读 StationLibrary。
  final Future<bool> Function()? stationBuiltinLoader;
  final Future<StationLibraryImportResult> Function(String path)?
  stationImportFromPath;
  final Future<void> Function()? stationDeleter;
  final Future<StationLibraryImportResult> Function()? stationRestorer;

  /// 统一导入口的文件识别接缝：测试可注入假识别结果验证分路；
  /// 默认走控制器 detectDbFileKind（按内容流式识别）。
  final Future<ActressDbFileKind> Function(String path)? dbKindDetector;

  // 挂载库区接缝（2026-11-29 挂载库批）：repository/store 供
  // 打开挂载库浏览页时透传（播放器与磁力离线要用）；为空时
  // 「打开」给中文提示。mountStore/mountScanLoader/mount-
  /// FilePicker 是测试接缝，生产走单例与默认扫描/选文件。
  final AppRepository? repository;
  final LocalStore? store;
  final MountedLibraryStore? mountStore;
  final Future<MountedScanResult> Function()? mountScanLoader;
  final Future<String?> Function()? mountFilePicker;

  @override
  State<ActressDbManagePage> createState() => _ActressDbManagePageState();
}

class _ActressDbManagePageState extends State<ActressDbManagePage> {
  late final ActressDbTaskController _controller =
      widget.controller ?? ActressDbTaskController.instance;

  ActressDbInfo? _info;
  ActressDbImportMeta? _meta;
  var _loadingInfo = true;
  var _acting = false;

  /// 已并存导入的磁力分类库（删库入口在这里，见磁力分类库区）。
  var _magnetLibraries = const <MagnetLibraryRecord>[];

  /// 站点库区状态（独立槽，与女优库/磁力库互不影响）。
  var _stationImported = false;
  var _stationCount = 0;
  var _stationBackup = false;
  // 站点数据来自包内打底（取消激活）：与用户导入态分开记，
  // 呈现与勾选删除都按它分流。
  var _stationBuiltin = false;
  StationLibraryImportMeta? _stationMeta;
  var _stationBusy = false;
  String? _stationResult;

  /// 勾选删除的已勾项（键：actress / station / `magnet:<id>`，
  /// 2026-11-28 删除改勾选式）。刷新时与现存项求交集，删掉的
  /// 项不再留在勾选里。
  final Set<String> _deleteSelection = {};

  /// MYTV 文件夹是否绑定成功（导出大文件可复制到那里拿走；
  /// 绑定结果由列表页启动时解析并缓存，这里只读缓存口径）。
  var _mytvBound = false;

  /// 挂载库区状态（2026-11-29 挂载库批）：已登记的挂载条目
  /// 与 MYTV/db 里扫到的未挂载候选；挂载只是登记，不复制
  /// 不改原文件。女优库自 2026-11-29 定版起只认导入版，
  /// 外置 .db 不再冒充女优库——改由本区挂载简易浏览。
  var _mountedEntries = const <MountedLibraryEntry>[];
  var _mountCandidates = const <MountedDbCandidate>[];
  var _mountNeedsPermission = false;
  var _mountBusy = false;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
    _refresh();
    unawaited(_refreshMounts());
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  void _onControllerChanged() {
    if (!mounted) return;
    setState(() {});
    // 任务刚结束时计数可能变了（导入换库/表格更新），刷一次信息。
    if (!_controller.busy) _refresh();
  }

  Future<void> _refresh() async {
    final loader = widget.infoLoader ?? loadActressDbInfo;
    final metaLoader = widget.metaLoader ?? loadActressDbImportMeta;
    try {
      final info = await loader(widget.dbPath);
      final meta = await metaLoader();
      var magnetLibraries = const <MagnetLibraryRecord>[];
      if (info.exists) {
        magnetLibraries = await _loadMagnetLibraries();
      }
      await _refreshStation();
      if (!mounted) return;
      setState(() {
        _info = info;
        _meta = meta;
        _magnetLibraries = magnetLibraries;
        _loadingInfo = false;
        // 勾选删除：已不存在的项（刚删掉/被换库带走）退出勾选，
        //免得勾选数与实际能删的对不上。
        final liveKeys = _deletableItems().map((item) => item.key).toSet();
        _deleteSelection.removeWhere((key) => !liveKeys.contains(key));
        // MYTV 绑定状态（导出复制用）：只读列表页启动时已解析的
        // 缓存，不在这里另起解析（不给本页刷新引入额外异步）。
        _mytvBound = ActressMytvBind.instance.current?.bound ?? false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingInfo = false);
    }
  }

  Future<({bool imported, int itemCount, bool backupExists})>
  _defaultStationStatus() async {
    await StationLibrary.ensureLoaded();
    return (
      imported: StationLibrary.isImported,
      itemCount: StationLibrary.itemCount,
      backupExists: await StationLibrary.backupExists(),
    );
  }

  Future<void> _refreshStation() async {
    try {
      final status = await (widget.stationStatusLoader ??
          _defaultStationStatus)();
      final meta = await (widget.stationMetaLoader ??
          loadStationImportMeta)();
      final builtin = await (widget.stationBuiltinLoader ??
          () async => StationLibrary.usingBuiltinBaseline)();
      if (!mounted) return;
      _stationImported = status.imported;
      _stationCount = status.itemCount;
      _stationBackup = status.backupExists;
      _stationMeta = meta;
      _stationBuiltin = builtin;
    } catch (_) {
      // 站点库状态读不到按未导入显示，不拖垮整页刷新。
    }
  }

  Future<StationLibraryImportResult> _defaultStationRestore() async {
    final core = await StationLibrary.currentCoreVersion();
    return StationLibrary.restoreBackup(
      manifestIds: ContentRegistry.stationLibraryManifestIds,
      currentCoreVersion: core,
    );
  }

  Future<StationLibraryImportResult> _defaultStationImportFrom(
    String filePath,
  ) async {
    final core = await StationLibrary.currentCoreVersion();
    return StationLibrary.importPickedFile(
      filePath,
      manifestIds: ContentRegistry.stationLibraryManifestIds,
      currentCoreVersion: core,
    );
  }

  /// 站点库导入的执行尾（结果文案/刷新口径共用）：[starter] 负责
  /// 真正把库导进来——内容区引导走自己的选文件入口，管理页统一
  /// 导入口走识别分路后的按路径导入。
  Future<void> _runStationImport(
    Future<StationLibraryImportResult> Function() starter,
  ) async {
    if (_controller.busy || _acting || _stationBusy) return;
    setState(() {
      _stationBusy = true;
      _stationResult = null;
    });
    try {
      final result = await starter();
      if (!mounted) return;
      setState(() {
        _stationResult = result.ok
            ? '已导入站点库：共 ${result.itemCount} 条'
                  '（阅读书源 + 听书蜘蛛），名单里的站现在可以用了'
            : result.cancelled
            ? null
            : '导入失败：${result.error ?? '未知原因'}';
      });
      if (result.ok) _snack('站点库已导入');
    } catch (e) {
      if (mounted) {
        setState(() {
          _stationResult = '导入失败：${_friendlyError(e)}';
        });
      }
    } finally {
      if (mounted) setState(() => _stationBusy = false);
      _refresh();
    }
  }

  /// 统一导入口识别出站点库后走这里：文件已经选好，直接按路径
  /// 导入（八步版本门与整库签名校验在 StationLibraryImporter
  /// 里，一概不动）。
  Future<void> _importStationLibraryFrom(String filePath) {
    return _runStationImport(
      () => (widget.stationImportFromPath ?? _defaultStationImportFrom)(
        filePath,
      ),
    );
  }

  Future<void> _restoreStationBackup() async {
    if (_controller.busy || _acting || _stationBusy) return;
    final ok = await _confirm(
      title: '回退上一版站点库？',
      body: '把上次导入时留下的上一版站点库顶回来，'
          '现在的站点库会被换掉。回退前会先验一遍，验不过不动。',
      action: '回退',
    );
    if (!ok) return;
    setState(() {
      _stationBusy = true;
      _stationResult = null;
    });
    try {
      final result = await (widget.stationRestorer ??
          _defaultStationRestore)();
      if (!mounted) return;
      setState(() {
        _stationResult = result.ok
            ? '已回退到上一版站点库：共 ${result.itemCount} 条'
            : '回退失败：${result.error ?? '未知原因'}';
      });
      if (result.ok) _snack('已回退上一版站点库');
    } catch (e) {
      if (mounted) {
        setState(() {
          _stationResult = '回退失败：${_friendlyError(e)}';
        });
      }
    } finally {
      if (mounted) setState(() => _stationBusy = false);
      _refresh();
    }
  }

  Future<List<MagnetLibraryRecord>> _loadMagnetLibraries() async {
    MagnetLibraryStore? store;
    try {
      store = await (widget.magnetStoreOpener ??
          _controller.magnetStoreOpener)(widget.dbPath);
      return await store.listLibraries();
    } catch (_) {
      return const [];
    } finally {
      try {
        await store?.close();
      } catch (_) {}
    }
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// 有任务在跑时的统一拦截：返回 true = 已拦下，调用方直接停。
  bool _blockedByBusy() {
    if (!_controller.busy) return false;
    _snack('${_controller.busyLabel}，先取消任务或等它完成再操作');
    return true;
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String action,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('再想想'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  // ---------------------------------------------------------------------
  // 动作
  // ---------------------------------------------------------------------

  /// 删女优库本体（勾选删除的执行件，无确认无提示）：连同它的
  /// 磁力分类登记一起没（登记就存在这个库文件里）。备份文件不
  /// 跟着删，后悔了还能恢复备份。
  Future<void> _performDeleteActressDb() async {
    await widget.closeDatabase();
    await (widget.deleteFiles ?? deleteActressDbFiles)(widget.dbPath);
    await (widget.clearMeta ?? clearActressDbImportMeta)();
    await widget.reloadDatabase();
    // 库没了：各任务对旧库的结果一并清掉，页面只剩空态。
    _controller.clearDbScopedResults();
  }

  /// 删一个磁力分类库（勾选删除的执行件，无确认无提示）：它带
  /// 来的分类与独有作品随之消失，女优库原有作品不受影响。
  Future<void> _performDeleteMagnetLibrary(int libraryId) async {
    MagnetLibraryStore? store;
    try {
      store = await (widget.magnetStoreOpener ??
          _controller.magnetStoreOpener)(widget.dbPath);
      await store.removeLibrary(libraryId);
      await widget.reloadDatabase();
    } finally {
      try {
        await store?.close();
      } catch (_) {}
    }
  }

  /// 可勾选删除的已导入项清单（勾选删除区的单一数据源，与各
  /// 区状态显示同源：女优库认当前库文件、站点库认站点库状态、
  /// 磁力认当前库里的登记）。
  List<({String key, String label, String detail})> _deletableItems() {
    final items = <({String key, String label, String detail})>[];
    final info = _info;
    if (info != null && info.exists) {
      items.add((
        key: 'actress',
        label: '女优库',
        detail: '${info.videos} 部作品 · ${info.actresses} 位演员',
      ));
    }
    // 包内打底态不进勾选删除：打底是随包数据、删不掉，进了
    // 清单只会让人误以为能删（删导入库的入口只对真导入态出）。
    if (_stationImported && !_stationBuiltin) {
      items.add((
        key: 'station',
        label: '站点库',
        detail: '共 $_stationCount 条（阅读书源 + 听书蜘蛛）',
      ));
    }
    for (final record in _magnetLibraries) {
      items.add((
        key: 'magnet:${record.id}',
        label: '磁力分类「${record.category}」',
        detail: '${record.works} 部 · 来源 ${record.sourceName}',
      ));
    }
    return items;
  }

  /// 勾选删除（2026-11-28 用户令：删除改勾选式）：只删勾中的
  /// 项，没勾的一律不动；确认框里写清这次勾了哪几项。执行顺
  /// 序先磁力分类、再站点库、最后女优库本体——女优库文件删掉
  /// 后磁力登记无处可删，所以排最后。
  Future<void> _deleteSelected() async {
    if (_blockedByBusy() || _acting || _stationBusy) return;
    final items = _deletableItems()
        .where((item) => _deleteSelection.contains(item.key))
        .toList();
    if (items.isEmpty) return;
    final names = items.map((item) => item.label).join('、');
    final ok = await _confirm(
      title: '删除所选的 ${items.length} 项？',
      body: '这次勾选的是：$names。\n'
          '没勾的库一条都不动。删完勾选的就没了，要用得重新导入。'
          '（女优库的备份文件不会跟着删，后悔了还能恢复备份。）',
      action: '删除',
    );
    if (!ok) return;
    setState(() => _acting = true);
    try {
      final ordered = [
        ...items.where((item) => item.key.startsWith('magnet:')),
        ...items.where((item) => item.key == 'station'),
        ...items.where((item) => item.key == 'actress'),
      ];
      for (final item in ordered) {
        if (item.key == 'actress') {
          await _performDeleteActressDb();
        } else if (item.key == 'station') {
          await (widget.stationDeleter ?? StationLibrary.deleteLibrary)();
        } else {
          await _performDeleteMagnetLibrary(
            int.parse(item.key.substring('magnet:'.length)),
          );
        }
      }
      _deleteSelection.clear();
      // 通知全 App 自动刷新（列表页监听数据代次）。
      _controller.notifyDbMutated();
      _snack('已删除：$names');
    } catch (e) {
      _snack('删除失败：${_friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _acting = false);
      _refresh();
    }
  }

  Future<void> _restoreBackup() async {
    if (_blockedByBusy() || _acting) return;
    final ok = await _confirm(
      title: '恢复备份？',
      body: '把上次导入时留下的备份顶回成当前数据库，'
          '现在的库内容会被换掉。',
      action: '恢复',
    );
    if (!ok) return;
    setState(() => _acting = true);
    try {
      await widget.closeDatabase();
      await (widget.restoreBackupFile ?? restoreActressDbBackup)(
        widget.dbPath,
      );
      await widget.reloadDatabase();
      _controller.notifyDbMutated();
      // 顶回来的是一份别的库：旧结果同样作废。
      _controller.clearDbScopedResults();
      _snack('已恢复备份');
    } catch (e) {
      _snack('恢复失败：${_friendlyError(e)}');
    } finally {
      if (mounted) setState(() => _acting = false);
      _refresh();
    }
  }

  Future<void> _deleteBackup() async {
    if (_acting) return;
    final ok = await _confirm(
      title: '删除备份？',
      body: '备份删了就没了，当前数据库不受影响。',
      action: '删除备份',
    );
    if (!ok) return;
    try {
      await (widget.deleteBackupFile ?? deleteActressDbBackup)(widget.dbPath);
      _snack('已删除备份');
    } catch (e) {
      _snack('删除备份失败：${_friendlyError(e)}');
    }
    _refresh();
  }

  /// 统一导入口（2026-11-28 用户令：导入口只留一个）：选一份
  /// 文件，软件按内容自己认是女优库、磁力分类库还是站点库，
  /// 认出后自动走各自原来的导入路。
  Future<void> _startUnifiedImport() async {
    if (_blockedByBusy()) return;
    final picker = widget.pickSqlFile ?? _pickSqlFile;
    final picked = await picker();
    if (picked == null || picked.isEmpty) return;
    await _routeDbImport(picked);
  }

  /// 识别 + 分路（统一入口与重试共用同一条路，不留两套口径）：
  /// 识别在控制器里流式扫内容（进度走顶部横幅），分到哪条路
  /// 就调哪条路原来的导入——预检、校验、版本门、落位一概不动。
  Future<void> _routeDbImport(String filePath) async {
    final ActressDbFileKind kind;
    try {
      kind = await (widget.dbKindDetector ?? _controller.detectDbFileKind)(
        filePath,
      );
    } catch (e) {
      // 文件损坏到解不开：识别这一步就拒收，还没动任何库。
      _snack(_friendlyError(e));
      return;
    }
    switch (kind) {
      case ActressDbFileKind.station:
        await _importStationLibraryFrom(filePath);
      case ActressDbFileKind.actress:
        await _controller.startSqlImport(
          sqlPath: filePath,
          dbPath: widget.dbPath,
          closeDatabase: widget.closeDatabase,
          onSwapped: (_) async {
            await widget.reloadDatabase();
            _refresh();
          },
          onImportFailed: () async {
            // 导入失败：重开一次数据库刷新状态——2026-11-29
            // 定版后女优库只认导入版，失败就停在未导入空态
            // ＋失败原因呈现，不再落任何外置兜底。
            await widget.reloadDatabase();
            _refresh();
          },
        );
      case ActressDbFileKind.actressDb:
        // 二进制库本体（.db / .db.gz）：走直导路（解压→只读
        // 校验→换库），回调与女优库 SQL 路共用一套。
        await _controller.startDirectDbImport(
          sourcePath: filePath,
          dbPath: widget.dbPath,
          closeDatabase: widget.closeDatabase,
          onSwapped: (_) async {
            await widget.reloadDatabase();
            _refresh();
          },
          onImportFailed: () async {
            await widget.reloadDatabase();
            _refresh();
          },
        );
      case ActressDbFileKind.magnet:
        if (_info != null && !_info!.exists) {
          _snack('还没有女优库：先导入女优库文件，磁力分类库要并进女优库里');
          return;
        }
        await _controller.startMagnetImport(
          sqlPath: filePath,
          dbPath: widget.dbPath,
          onMerged: (_) async {
            await widget.reloadDatabase();
            _refresh();
          },
        );
      case ActressDbFileKind.unknown:
        _snack(
          '这份文件认不出：不是女优库、磁力分类库或站点库的 .sql 文件，'
          '没有做任何导入',
        );
    }
  }

  /// 用上次转存的暂存文件重试导入（控制器在导入失败时保留了
  /// 暂存文件）：不用重新选文件、不用再等选择器拷一遍大文件；
  /// 分路与统一入口同一条（识别后走各自的路）。
  Future<void> _retryStagedSqlImport() async {
    if (_blockedByBusy()) return;
    final staged = _controller.stagedSqlPath;
    if (staged == null || staged.isEmpty) return;
    await _routeDbImport(staged);
  }

  Future<void> _startTableUpdate() async {
    if (_blockedByBusy()) return;
    if (_info != null && !_info!.exists) {
      _snack('还没有数据库：先导入 .sql 数据库再用表格更新');
      return;
    }
    final picker = widget.pickTableFile ?? _pickTableFile;
    final picked = await picker();
    if (picked == null || picked.isEmpty) return;
    final result = await _controller.startTableUpdate(
      filePath: picked,
      dbPath: widget.dbPath,
    );
    if (result != null && result.ok) {
      await widget.reloadDatabase();
      _refresh();
    }
  }

  String _magnetImportResultText(MagnetMergeResult result) {
    if (!result.ok) return '导入失败：${result.error ?? '未知原因'}';
    final String head;
    if (result.categories.length > 1) {
      head = '已导入 ${result.categories.length} 个分类'
          '（${result.categories.join('、')}）：'
          '新增 ${result.addedWorks} 部作品（共收录 ${result.totalWorks} 部）';
    } else {
      head = '已导入分类「${result.category}」：新增 ${result.addedWorks} 部作品'
          '（这个分类共 ${result.totalWorks} 部）';
    }
    final text = StringBuffer(head);
    if (result.replaced) text.write('；同名分类已更新为这一版');
    return text.toString();
  }

  Future<void> _startExport() async {
    if (_blockedByBusy()) return;
    if (_info != null && !_info!.exists) {
      _snack('还没有数据库：先导入 .sql 数据库再导出');
      return;
    }
    final format = await showDialog<ActressExportFormat>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: const Text('导出格式'),
        children: [
          for (final format in ActressExportFormat.values)
            SimpleDialogOption(
              onPressed: () => Navigator.of(dialogContext).pop(format),
              child: Text(_formatLabel(format)),
            ),
        ],
      ),
    );
    if (format == null) return;
    await _controller.startExport(
      format: format,
      dbPath: widget.dbPath,
      outDir: path.dirname(widget.dbPath),
      closeDatabase: widget.closeDatabase,
      reloadDatabase: widget.reloadDatabase,
    );
    _refresh();
  }

  String _formatLabel(ActressExportFormat format) => switch (format) {
    ActressExportFormat.sql => 'SQL 文件（.sql，全库，可导回）',
    ActressExportFormat.sqlGz => 'SQL 压缩文件（.sql.gz，全库，可导回）',
    ActressExportFormat.csv => 'CSV 表格（作品表，可改后导回更新）',
    ActressExportFormat.xlsx => 'Excel 表格（.xlsx，作品表）',
    ActressExportFormat.db => '数据库原文件（.db，整库拷贝）',
  };

  /// 导出文件另存到用户选的位置（安卓兼容批 2026-11-26）：
  /// 优先走原生 SAF 流式保存（系统保存框选位置、原生侧流式
  /// 拷贝，多大的文件都不用整份读进内存、不用任何存储权限）；
  /// 通道不存在（老包/非安卓）时小文件退回 file_picker 的整份
  /// 字节保存，大文件提示改用「复制到 MYTV 文件夹」。
  Future<void> _saveExportCopy(ActressExportResult result) async {
    final filePath = result.path;
    if (filePath == null) return;
    final fileName = path.basename(filePath);
    var channelHandled = false;
    try {
      final saved = await _deviceChannel.invokeMethod<bool>(
        'saveFileToUserLocation',
        {'sourcePath': filePath, 'fileName': fileName},
      );
      if (saved != null) {
        channelHandled = true;
        _snack(saved ? '已保存到所选位置' : '已取消保存');
      }
    } on MissingPluginException {
      // 老包没有这个通道：走下面的兜底。
    } on PlatformException catch (e) {
      _snack('保存失败：${e.message ?? '系统保存失败'}');
      return;
    }
    if (channelHandled) return;
    if (result.bytes > 32 * 1024 * 1024) {
      _snack(
        _mytvBound
            ? '文件太大，没法这样保存；请用「复制到 MYTV 文件夹」拿走'
            : '文件太大，没法这样保存；导出文件留在应用内部目录里',
      );
      return;
    }
    try {
      final bytes = await File(filePath).readAsBytes();
      final saved = await FilePicker.saveFile(
        dialogTitle: '保存导出文件',
        fileName: fileName,
        bytes: bytes,
      );
      _snack(saved == null ? '已取消保存' : '已保存到所选位置');
    } catch (e) {
      _snack('保存失败：${_friendlyError(e)}');
    }
  }

  /// 把导出文件复制到 MYTV 文件夹（用户能用文件管理器拿到的
  /// 位置）：流式拷贝不进内存，多大都行；没绑定成功不给入口。
  Future<void> _copyExportToMytv(ActressExportResult result) async {
    final filePath = result.path;
    if (filePath == null) return;
    try {
      final bind = await ActressMytvBind.instance.ensureBound();
      if (!bind.bound) {
        _snack('MYTV 文件夹还没绑定成功，复制不了');
        return;
      }
      final root = path.dirname(bind.mergedJsonExportPath);
      final target = path.join(root, path.basename(filePath));
      await File(filePath).copy(target);
      _snack('已复制到 MYTV 文件夹');
    } catch (e) {
      _snack('复制失败：${_friendlyError(e)}');
    }
  }

  /// 异常转用户话术（2026-11-28 全页扫漏）：不许把英文异常原
  /// 文糊到界面上。StateError 只取里面的中文结论（剥掉
  /// Bad state: 英文前缀）；格式类异常是文件坏了；文件系统
  /// 异常多半是文件没了/空间不够；平台异常取系统给的说明；
  /// 其余走控制器的话术映射兜底。
  String _friendlyError(Object e) {
    if (e is StateError) return e.message;
    if (e is FormatException) return '文件格式不对或已损坏，请换一份文件再试';
    if (e is FileSystemException) {
      return '文件读写失败：请确认文件还在、手机空间够用，再试一次';
    }
    if (e is PlatformException) {
      return e.message ?? '手机系统组件出错，请再试一次';
    }
    return ActressDbTaskController.friendlySqlImportError(
      e.toString().split('\n').first,
    );
  }

  /// 选文件失败的用户话术：插件把所选文件拷进应用缓存失败时
  /// 报 unknown_path（多半是文件不在本机、空间不足或容器中转
  /// 失败），别把英文异常原文直接糊给用户。
  String _pickerErrorText(Object e) {
    if (e is PlatformException && e.code == 'unknown_path') {
      return '没能读取所选文件：请确认文件就在本机、手机空间够用，再选一次';
    }
    return '打不开文件选择器：${_friendlyError(e)}';
  }

  Future<String?> _pickSqlFile() async {
    try {
      // 不让系统选择器按扩展名先筛（安卓兼容批 2026-11-26）：
      // FileType.custom 在安卓上会变成按 MIME 类型过滤，.sql
      // 没有公认 MIME，很多机型/文件管理器（鸿蒙容器里的更是
      // 另一套）会把 .sql 文件直接藏掉、用户选不到。放行全部
      // 文件，选完在这里按扩展名验、选错有明确提示；导入器
      // 本身还会再验一次。与导入中心的 FileType.any 同口径。
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (files.isEmpty) return null;
      final picked = files.first.path;
      if (picked == null || picked.isEmpty) {
        _snack('选不到文件路径，请重选一次');
        return null;
      }
      final lower = picked.toLowerCase();
      // 2026-11-29 起 .db / .db.gz（二进制库本体）也走这个统一
      // 入口（识别层按 SQLite 魔数认、走直导路），扩展名门与
      // 识别口径对齐，别在选完文件这一步先把 .db 拒掉。
      if (!lower.endsWith('.sql') &&
          !lower.endsWith('.sql.gz') &&
          !lower.endsWith('.db') &&
          !lower.endsWith('.db.gz')) {
        _snack('只认 .sql、.sql.gz、.db 或 .db.gz 文件，请重新选');
        return null;
      }
      return picked;
    } catch (e) {
      _snack(_pickerErrorText(e));
      return null;
    }
  }

  Future<String?> _pickTableFile() async {
    try {
      // 同 _pickSqlFile：放行全部文件、选完按扩展名验，
      // 不让系统选择器按 MIME 先筛掉文件。
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (files.isEmpty) return null;
      final picked = files.first.path;
      if (picked == null || picked.isEmpty) {
        _snack('选不到文件路径，请重选一次');
        return null;
      }
      final lower = picked.toLowerCase();
      if (!lower.endsWith('.csv') && !lower.endsWith('.xlsx')) {
        _snack('只认 .csv 或 .xlsx 表格文件，请重新选');
        return null;
      }
      return picked;
    } catch (e) {
      _snack(_pickerErrorText(e));
      return null;
    }
  }

  /// 「当前数据库」未导入时的呈现（2026-11-29 定版收口）：
  /// 女优库只认导入版，没导入就是空态＋导入引导——外置 .db
  /// 不再悄悄绑成女优库直读；MYTV/db 或别处的 .db 改走下方
  /// 「挂载库」简易浏览（只取分类/标题/封面/播放链接）。
  Widget _noDbSection(ColorScheme colors, TextTheme textStyle) {
    final dimStyle = textStyle.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Text(
      '还没有导入数据库。\n演员库现在是空的，导入一份 .sql 数据库后就能用。\n'
      '放在 MYTV/db 或别处的 .db 文件可以在下方「挂载库」里挂载，'
      '按分类简易浏览、点开能播（不进女优库）。',
      style: dimStyle,
    );
  }

  // ---------------------------------------------------------------------
  // 挂载库区（2026-11-29 挂载库批）
  // ---------------------------------------------------------------------

  MountedLibraryStore get _mountStore =>
      widget.mountStore ?? MountedLibraryStore.instance;

  Future<void> _refreshMounts() async {
    try {
      final entries = await _mountStore.load();
      final scan = await (widget.mountScanLoader ??
          scanDefaultMountCandidates)();
      if (!mounted) return;
      final mountedPaths = {for (final entry in entries) entry.path};
      setState(() {
        _mountedEntries = entries;
        _mountCandidates = [
          for (final candidate in scan.candidates)
            if (!mountedPaths.contains(candidate.filePath)) candidate,
        ];
        _mountNeedsPermission = scan.needsPermission;
      });
    } catch (_) {
      // 挂载区刷新失败不挡本页其余功能。
    }
  }

  Future<void> _mountCandidate(MountedDbCandidate candidate) async {
    if (_mountBusy) return;
    setState(() => _mountBusy = true);
    try {
      await _mountStore.mount(candidate.filePath);
    } finally {
      if (mounted) setState(() => _mountBusy = false);
    }
    await _refreshMounts();
  }

  Future<void> _unmountEntry(MountedLibraryEntry entry) async {
    if (_mountBusy) return;
    setState(() => _mountBusy = true);
    try {
      await _mountStore.unmount(entry.path);
    } finally {
      if (mounted) setState(() => _mountBusy = false);
    }
    await _refreshMounts();
  }

  Future<void> _pickAndMount() async {
    if (_mountBusy) return;
    String? picked;
    final picker = widget.mountFilePicker;
    if (picker != null) {
      picked = await picker();
    } else {
      final files = await FilePicker.pickFiles(type: FileType.any);
      picked = files.isEmpty ? null : files.first.path;
    }
    if (picked == null || !mounted) return;
    if (!picked.toLowerCase().endsWith('.db')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('挂载只认 .db 数据库文件，请重新选')),
      );
      return;
    }
    var pickedSize = 0;
    try {
      pickedSize = File(picked).lengthSync();
    } catch (_) {
      pickedSize = 0;
    }
    await _mountCandidate(
      MountedDbCandidate(
        filePath: picked,
        name: path.basename(picked),
        sizeBytes: pickedSize,
      ),
    );
  }

  Future<void> _requestMountPermission() async {
    await ActressMytvBind.instance.requestPermission();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('在系统设置里给火蚁TV开启「所有文件访问权限」，回来点「重新检测」'),
      ),
    );
  }

  void _openMounted(MountedLibraryEntry entry) {
    final repository = widget.repository;
    final store = widget.store;
    if (repository == null || store == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('这个入口暂时打不开挂载库，请从演员库的数据库管理进入')),
      );
      return;
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => MountedLibraryPage(
            entry: entry,
            repository: repository,
            store: store,
          ),
        ),
      ),
    );
  }

  Widget _mountSection(ColorScheme colors, TextTheme textStyle) {
    final dimStyle = textStyle.bodyMedium?.copyWith(
      color: colors.onSurfaceVariant,
    );
    String sizeText(int bytes) {
      if (bytes <= 0) return '';
      final mb = bytes / (1024 * 1024);
      return '（${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB）';
    }

    return Column(
      key: const ValueKey('actress-db-manage-mount-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '把别的 .db 数据库挂上来简易浏览：只取分类、标题、封面、'
          '播放链接，按分类看、点开能播；其余详情打开时从站点补。'
          '挂载只是登记，不复制、不改原文件；和女优库分开，'
          '不进演员库名单与搜索。',
          style: dimStyle,
        ),
        if (_mountNeedsPermission) ...[
          const SizedBox(height: 6),
          Text(
            '还没给「所有文件访问权限」，扫不到 MYTV/db 里的 .db。'
            '去授权后点「重新检测」；也可以用下方「选文件挂载」逐个选。',
            style: dimStyle,
          ),
          Row(
            children: [
              TextButton(
                key: const ValueKey('actress-db-manage-mount-grant'),
                onPressed: () => unawaited(_requestMountPermission()),
                child: const Text('去授权'),
              ),
              TextButton(
                key: const ValueKey('actress-db-manage-mount-recheck'),
                onPressed: () => unawaited(_refreshMounts()),
                child: const Text('重新检测'),
              ),
            ],
          ),
        ],
        for (final entry in _mountedEntries)
          ListTile(
            key: ValueKey('mounted-entry-${entry.path}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.storage_outlined),
            title: Text(entry.name),
            subtitle: const Text('已挂载'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: _mountBusy ? null : () => _openMounted(entry),
                  child: const Text('打开'),
                ),
                TextButton(
                  onPressed: _mountBusy
                      ? null
                      : () => unawaited(_unmountEntry(entry)),
                  child: const Text('取消挂载'),
                ),
              ],
            ),
          ),
        for (final candidate in _mountCandidates)
          ListTile(
            key: ValueKey('mounted-candidate-${candidate.filePath}'),
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.storage_outlined),
            title: Text(candidate.name),
            subtitle: Text('在 MYTV/db 里${sizeText(candidate.sizeBytes)}'),
            trailing: TextButton(
              onPressed: _mountBusy
                  ? null
                  : () => unawaited(_mountCandidate(candidate)),
              child: const Text('挂载'),
            ),
          ),
        if (_mountedEntries.isEmpty && _mountCandidates.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('MYTV/db 里暂时没扫到 .db 文件。', style: dimStyle),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('actress-db-manage-mount-pick'),
            onPressed: _mountBusy ? null : () => unawaited(_pickAndMount()),
            icon: const Icon(Icons.folder_open_outlined, size: 18),
            label: const Text('选文件挂载'),
          ),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------------
  // 界面
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textStyle = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('数据库管理')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (_controller.busy) _busyBanner(colors, textStyle),
          _sectionTitle(textStyle, '当前数据库'),
          if (_loadingInfo)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: LinearProgressIndicator(),
            )
          else if (_info == null || !_info!.exists)
            _noDbSection(colors, textStyle)
          else
            _currentDbInfo(colors, textStyle),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '挂载库（简易浏览）'),
          _mountSection(colors, textStyle),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '导入与更新'),
          _actionRow(
            colors: colors,
            textStyle: textStyle,
            title: '导入数据库',
            subtitle: '全页只有一个导入口：选一份 .sql（或 .sql.gz）'
                '或 .db（或 .db.gz）文件，软件按内容自己认是女优库、'
                '磁力分类库还是站点库，认出后自动走各自的导入（女优库'
                '整库替换、磁力库并存合并、站点库验签换库）；认不出会'
                '说明原因，不瞎导',
            buttonText: '选文件导入',
            onPressed: _controller.busy ? null : _startUnifiedImport,
          ),
          if (_controller.sqlImportResult != null)
            _resultText(
              colors,
              textStyle,
              _sqlImportResultText(_controller.sqlImportResult!),
            ),
          if (!_controller.busy &&
              _controller.stagedSqlAvailable &&
              _controller.stagedSqlPath != null)
            _actionRow(
              colors: colors,
              textStyle: textStyle,
              title: '重试导入',
              subtitle: '上次选的文件（${path.basename(_controller.stagedSqlPath!)}）'
                  '还留着，直接再导一次，不用重新选文件',
              buttonText: '重试',
              onPressed: _retryStagedSqlImport,
            ),
          _actionRow(
            colors: colors,
            textStyle: textStyle,
            title: '表格导入更新',
            subtitle: 'CSV / Excel 按番号更新：有的改、没有的加，'
                '表格里没出现的作品不动',
            buttonText: '选表格',
            onPressed: _controller.busy ? null : _startTableUpdate,
          ),
          if (_controller.tableUpdateResult != null)
            _resultText(
              colors,
              textStyle,
              _controller.tableUpdateResult!.summary,
            ),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '磁力分类库'),
          // 本区只留状态显示（2026-11-28 统一导入口）：导入走上方
          // 「导入数据库」，删除走下方勾选删除区。
          // 磁力区状态单一来源（2026-11-28）：「导入过没有」只认
          // 当前库里真有的分类库登记（_magnetLibraries，每次刷新
          // 从库里现读）。控制器的上次导入结果是进程内的旧账，
          // 库被换/删/恢复后它说的还是旧库的事——成功结果在当
          // 前库里一条登记都没有时就是过期账，不显示，免得和
          // 下面的空态同屏打架；失败结果是刚发生的事，照常显示。
          if (_controller.magnetImportResult != null &&
              !(_controller.magnetImportResult!.ok &&
                  _magnetLibraries.isEmpty))
            _resultText(
              colors,
              textStyle,
              _magnetImportResultText(_controller.magnetImportResult!),
            ),
          if (_magnetLibraries.isEmpty)
            Text(
              '还没有导入过磁力分类库。',
              style: textStyle.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            )
          else
            for (final record in _magnetLibraries)
              ListTile(
                key: ValueKey('magnet-library-${record.id}'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cloud_outlined),
                title: Text(record.category),
                subtitle: Text(
                  '${record.works} 部 · 来源 ${record.sourceName}'
                  '${record.importedAtMillis > 0 ? ' · 导入于 ${_formatTime(DateTime.fromMillisecondsSinceEpoch(record.importedAtMillis))}' : ''}',
                ),
              ),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '站点库'),
          if (_stationBuiltin)
            Text(
              '站点已随包内置：共 $_stationCount 条（阅读书源 + 听书蜘蛛）'
              '，装上就能用，不需要导入站点库。',
              style: textStyle.bodyMedium,
            )
          else if (_stationImported)
            Text(
              '已导入站点库：共 $_stationCount 条（阅读书源 + 听书蜘蛛）'
              '${_stationMeta == null ? '' : '\n最近一次导入：${_formatTime(_stationMeta!.importedAt)} · 来源 ${_stationMeta!.sourceName.isEmpty ? '未知' : _stationMeta!.sourceName}${_stationMeta!.libraryVersion.isEmpty ? '' : ' · 库版本 ${_stationMeta!.libraryVersion}'}${_stationMeta!.requiredCoreLabel.isEmpty ? '' : ' · 要求 App 版本 ${_stationMeta!.requiredCoreLabel} 或更高'}'}',
              style: textStyle.bodyMedium,
            )
          else
            Text(
              '还没有导入站点库。\n阅读区的内置书源与听书区的内置蜘蛛'
              '现在只有名单、点不开；导入「魔蚁站点.sql」后才能用。',
              style: textStyle.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              '说明：片库的 jar 站第一期不在站点库范围内，没导入也能用；'
              '红果、听书网、懒人听书、番茄音乐是原生站，同样不受影响。'
              '站点库是独立的一份，删除它不动女优库与磁力分类库。',
              style: textStyle.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ),
          // 本区只留状态显示（2026-11-28 统一导入口）：导入走上方
          // 「导入数据库」，删除走下方勾选删除区，回退保留在本区。
          if (_stationBusy)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: LinearProgressIndicator(),
            ),
          if (_stationResult != null)
            _resultText(colors, textStyle, _stationResult!),
          if (_stationBackup)
            _actionRow(
              colors: colors,
              textStyle: textStyle,
              title: '回退上一版站点库',
              subtitle: '上次导入时留下的上一版还在，验过才顶回来',
              buttonText: '回退',
              onPressed: _controller.busy || _acting || _stationBusy
                  ? null
                  : _restoreStationBackup,
            ),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '导出'),
          _actionRow(
            colors: colors,
            textStyle: textStyle,
            title: '导出数据库',
            subtitle: '选格式导出：SQL / SQL 压缩 / CSV / Excel / 数据库原文件',
            buttonText: '导出',
            onPressed: _controller.busy ? null : _startExport,
          ),
          if (_controller.exportResult != null)
            _exportResultArea(colors, textStyle, _controller.exportResult!),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '备份'),
          if (_info?.bakExists ?? false) ...[
            Text(
              '有一份备份：${formatDbBytes(_info!.bakBytes)}'
              '${_info!.bakModified == null ? '' : ' · ${_formatTime(_info!.bakModified!)}'}'
              '（导入替换时自动留下的上一个库）',
              style: textStyle.bodyMedium,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                OutlinedButton(
                  onPressed: _controller.busy || _acting
                      ? null
                      : _restoreBackup,
                  child: const Text('恢复备份'),
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: _acting ? null : _deleteBackup,
                  child: const Text('删除备份'),
                ),
              ],
            ),
          ] else
            Text(
              '暂无备份。下次导入替换数据库时会自动留一份。',
              style: textStyle.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          const SizedBox(height: 20),
          _sectionTitle(textStyle, '删除已导入的库'),
          ..._deleteChecklist(colors, textStyle),
        ],
      ),
    );
  }

  /// 勾选删除区（2026-11-28 用户令）：已导入的东西逐项列出
  /// （女优库、站点库各一项，磁力细到每个分类一项），勾哪项
  /// 删哪项，没勾的不动；清单与各区状态显示同源（见
  /// _deletableItems），删完刷新后清单随之变。
  List<Widget> _deleteChecklist(ColorScheme colors, TextTheme textStyle) {
    final items = _deletableItems();
    if (items.isEmpty) {
      return [
        Text(
          '还没有导入任何库，没有可删的。',
          style: textStyle.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      ];
    }
    final locked = _controller.busy || _acting || _stationBusy;
    return [
      Text(
        '勾选要删的项，删完勾选的就没了、要用得重新导入；没勾的一律不动。',
        style: textStyle.bodySmall?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      for (final item in items)
        CheckboxListTile(
          key: ValueKey('delete-item-${item.key}'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: _deleteSelection.contains(item.key),
          onChanged: locked
              ? null
              : (checked) => setState(() {
                  if (checked ?? false) {
                    _deleteSelection.add(item.key);
                  } else {
                    _deleteSelection.remove(item.key);
                  }
                }),
          title: Text(item.label),
          subtitle: Text(item.detail),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: colors.error,
            foregroundColor: colors.onError,
          ),
          onPressed: locked || _deleteSelection.isEmpty
              ? null
              : _deleteSelected,
          child: Text(
            _deleteSelection.isEmpty
                ? '删除所选'
                : '删除所选（${_deleteSelection.length} 项）',
          ),
        ),
      ),
    ];
  }

  Widget _busyBanner(ColorScheme colors, TextTheme textStyle) {
    final controller = _controller;
    String detail = controller.busyLabel;
    VoidCallback? onCancel;
    double? fraction;
    if (controller.detectRunning) {
      final detectFraction = controller.detectFraction;
      detail = detectFraction == null
          ? '正在识别文件…'
          : '正在识别文件…（${(detectFraction * 100).toStringAsFixed(0)}%）';
      fraction = detectFraction;
    } else if (controller.sqlImportRunning) {
      final progress = controller.sqlImportProgress;
      if (progress != null) {
        detail = progress.phase == '正在检查文件'
            ? '正在检查文件完整性…'
                  '（${(progress.fraction * 100).toStringAsFixed(0)}%）'
            : '正在导入数据库…已导入 ${progress.statements} 条'
                  '（${(progress.fraction * 100).toStringAsFixed(0)}%）';
        fraction = progress.fraction;
      }
      onCancel = controller.cancelSqlImport;
    } else if (controller.tableUpdateRunning) {
      detail = '正在用表格更新数据库…'
          '${controller.tableUpdateDone}/${controller.tableUpdateTotal} 行';
      if (controller.tableUpdateTotal > 0) {
        fraction = controller.tableUpdateDone / controller.tableUpdateTotal;
      }
      onCancel = controller.cancelTableUpdate;
    } else if (controller.exportRunning) {
      detail = '正在导出数据库…'
          '${controller.exportDone}/${controller.exportTotal} 行';
      if (controller.exportTotal > 0) {
        fraction = controller.exportDone / controller.exportTotal;
      }
      onCancel = controller.cancelExport;
    } else if (controller.magnetImportRunning) {
      final progress = controller.magnetImportProgress;
      if (progress != null) {
        detail = progress.phase == '正在检查文件'
            ? '正在检查文件完整性…'
                  '（${(progress.fraction * 100).toStringAsFixed(0)}%）'
            : '正在导入磁力分类库…已导入 ${progress.statements} 条'
                  '（${(progress.fraction * 100).toStringAsFixed(0)}%）';
        fraction = progress.fraction;
      } else {
        detail = '正在导入磁力分类库…';
      }
      onCancel = controller.cancelMagnetImport;
    }
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const SizedBox.square(
                  dimension: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text(detail, style: textStyle.bodyMedium)),
                if (onCancel != null)
                  TextButton(onPressed: onCancel, child: const Text('取消')),
              ],
            ),
            const SizedBox(height: 8),
            LinearProgressIndicator(value: fraction?.clamp(0, 1)),
            const SizedBox(height: 6),
            Text(
              '任务在后台进行，可以离开这个页面去用别的功能；'
              '但删除/恢复要等任务结束（或先取消）。',
              style: textStyle.bodySmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _currentDbInfo(ColorScheme colors, TextTheme textStyle) {
    final info = _info!;
    final meta = _meta;
    final lines = <String>[
      '作品 ${info.videos} 部 · 女优 ${info.actresses} 人 · '
          '播放地址 ${info.playUrls} 条',
      '库文件大小 ${formatDbBytes(info.fileBytes)}',
      if (meta == null)
        '最近一次导入：未知（没有导入记录）'
      else
        '最近一次导入：${_formatTime(meta.importedAt)}'
            ' · 来源 ${meta.sourceName.isEmpty ? '未知' : meta.sourceName}',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(line, style: textStyle.bodyMedium),
          ),
      ],
    );
  }

  String _sqlImportResultText(ActressSqlImportResult result) {
    if (!result.ok) return '导入失败：${result.error ?? '未知原因'}';
    final base =
        '已导入：${result.videos} 部作品 · ${result.actresses} 人'
        ' · 播放地址 ${result.playUrls} 条';
    if (result.warnings.isEmpty) return base;
    return '$base\n${result.warnings.join('\n')}';
  }

  Widget _exportResultArea(
    ColorScheme colors,
    TextTheme textStyle,
    ActressExportResult result,
  ) {
    if (!result.ok) {
      return _resultText(colors, textStyle, '导出失败：${result.error ?? '未知原因'}');
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '已导出：${path.basename(result.path ?? '')}'
            '（${formatDbBytes(result.bytes)}）\n保存位置：${result.path}\n'
            '这个位置在应用内部目录里，文件管理器看不到；'
            '要拿走请用下面「另存到…」选个位置保存'
            '${_mytvBound ? '，或复制到 MYTV 文件夹' : ''}。',
            style: textStyle.bodySmall?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
          Row(
            children: [
              TextButton(
                onPressed: () => _saveExportCopy(result),
                child: const Text('另存到…'),
              ),
              if (_mytvBound)
                TextButton(
                  onPressed: () => _copyExportToMytv(result),
                  child: const Text('复制到 MYTV 文件夹'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(TextTheme textStyle, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(title, style: textStyle.titleMedium),
    );
  }

  Widget _resultText(
    ColorScheme colors,
    TextTheme textStyle,
    String text,
  ) {
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
      child: Text(
        text,
        style: textStyle.bodySmall?.copyWith(color: colors.onSurfaceVariant),
      ),
    );
  }

  Widget _actionRow({
    required ColorScheme colors,
    required TextTheme textStyle,
    required String title,
    required String subtitle,
    required String buttonText,
    required VoidCallback? onPressed,
    bool danger = false,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: textStyle.titleSmall),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: textStyle.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          danger
              ? OutlinedButton(
                  onPressed: onPressed,
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colors.error,
                    side: BorderSide(color: colors.error),
                  ),
                  child: Text(buttonText),
                )
              : OutlinedButton(
                  onPressed: onPressed,
                  child: Text(buttonText),
                ),
        ],
      ),
    );
  }

  static String _formatTime(DateTime time) {
    String pad(int v) => v.toString().padLeft(2, '0');
    return '${time.year}-${pad(time.month)}-${pad(time.day)} '
        '${pad(time.hour)}:${pad(time.minute)}';
  }
}
