import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../actress/actress_db_import.dart';
import '../actress/actress_db_source.dart';
import '../actress/import_job_service.dart';
import '../actress/unified_import_page.dart';
import '../services/file_text_picker.dart';
import '../services/import_failure_record.dart';
import '../services/live_sources.dart';
import '../services/local_file_import.dart';
import '../services/source_file_intake.dart';
import '../services/builtin_stations.dart';
import '../services/source_registry.dart';
import '../services/sql_text_stream.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import 'local_html_viewer_page.dart';
import 'site_browse_page.dart';

/// 站源管理的一级技术分组：按技术分，空组也保留（页里显示“暂无…”）。
/// 预置内置站（extra['builtin'] == true）不在此表里，页里另起 jar 内置组；
/// 混合技术组不按类型再拆组，行内类型标区分。
List<({String title, String emptyTitle, List<SourceEntry> entries})>
managementTechGroups(List<SourceEntry> custom) {
  final own = custom.where((e) => e.extra['builtin'] != true).toList();
  List<SourceEntry> byKind(SourceKind kind) =>
      own.where((e) => e.kind == kind).toList();
  List<SourceEntry> jsonSources() => own
      .where(
        (e) =>
            e.kind == SourceKind.customMaccms ||
            e.kind == SourceKind.remoteJson,
      )
      .toList();
  return [
    (
      title: 'JSON 网页源',
      emptyTitle: '暂无 JSON 网页源',
      entries: jsonSources(),
    ),
    (
      title: 'JS 内容源',
      emptyTitle: '暂无 JS 内容源',
      entries: byKind(SourceKind.jsImport),
    ),
    (
      title: 'Python 内容源',
      emptyTitle: '暂无 Python 内容源',
      entries: byKind(SourceKind.pyImport),
    ),
    (
      title: 'Jar 内容源',
      emptyTitle: '暂无 Jar 内容源',
      entries: byKind(SourceKind.jarImport),
    ),
    (
      title: 'XBPQ',
      emptyTitle: '暂无 XBPQ 规则',
      entries: byKind(SourceKind.xbpqImport),
    ),
    (
      title: '本地网页',
      emptyTitle: '暂无本地网页',
      entries: byKind(SourceKind.htmlImport),
    ),
    (
      title: '阅读书源',
      emptyTitle: '暂无阅读书源',
      entries: byKind(SourceKind.legadoImport),
    ),
  ];
}

/// 导入/添加弹窗里的输入框：深紫半透明底 + 白字 + 提示字白 55% + 可见描边。
InputDecoration _moyiDialogField({
  required String labelText,
  String? hintText,
}) => InputDecoration(
  labelText: labelText,
  hintText: hintText,
  labelStyle: const TextStyle(color: moyiMutedOnDark),
  hintStyle: const TextStyle(color: moyiMutedOnDark),
  filled: true,
  fillColor: moyiDarkCardFill,
  border: const OutlineInputBorder(
    borderSide: BorderSide(color: moyiDarkCardBorder),
  ),
  enabledBorder: const OutlineInputBorder(
    borderSide: BorderSide(color: moyiDarkCardBorder),
  ),
  focusedBorder: const OutlineInputBorder(
    borderSide: BorderSide(color: moyiGold),
  ),
);

class SourceManagementPage extends StatefulWidget {
  const SourceManagementPage({super.key});

  @override
  State<SourceManagementPage> createState() => _SourceManagementPageState();
}

class _SourceManagementPageState extends State<SourceManagementPage> {
  bool _loading = true;
  final Set<String> _collapsedSections = {};
  final Map<String, String?> _checkResults = {};
  final Set<String> _checking = {};
  int? _liveChannelCount;

  /// 最近一次导入/装库失败的落盘记录（2026-11-29 失败可见
  /// 化批）：进页读、页顶展示，重启后仍在——用户截图即可
  /// 报障，不再依赖翻日志文件。
  ImportFailureRecord? _lastFailure;

  /// 统一导入流的导入服务（与数据库管理页同款缺省装配）：
  /// 本页顶部的「导入数据库」入口直接托管既有统一导入流，
  /// 不另造导入器。
  late final ActressDbImportService _dbImportService =
      ActressDbImportService(source: ActressDbSource.instance);

  ImportJobService get _jobService => ImportJobService.instance;
  ImportJobPhase _lastJobPhase = ImportJobPhase.idle;

  @override
  void initState() {
    super.initState();
    _jobService.state.addListener(_onJobState);
    _lastJobPhase = _jobService.state.value.phase;
    _jobService.ensureStartupChecked();
    unawaited(_loadInitial());
    unawaited(_loadLiveChannelCount());
  }

  @override
  void dispose() {
    _jobService.state.removeListener(_onJobState);
    super.dispose();
  }

  /// 进页先按登记表＋失败记录出首屏（不挡在装载上），随后补
  /// 装一程（2026-11-29 复盘）：冷启那程若没装上，本页不再
  /// 拿冷内存状态整场假空——补装完对账并刷新，名单与计数
  /// 随之变准。
  Future<void> _loadInitial() async {
    await SourceRegistry.instance.load();
    _lastFailure = await ImportFailureStore.read();
    if (mounted) setState(() => _loading = false);
    await BuiltinStations.instance.syncBuiltinStations();
    await _refresh();
  }

  /// 统一导入任务状态变化：跑完（成功）后重对账＋刷新本页，
  /// 与数据库管理页同款订阅法；任务本体在服务里，离开本页
  /// 照常跑。
  void _onJobState() {
    if (!mounted) return;
    final phase = _jobService.state.value.phase;
    if (phase == ImportJobPhase.succeeded &&
        _lastJobPhase == ImportJobPhase.running) {
      unawaited(_afterImportSucceeded());
    }
    _lastJobPhase = phase;
    setState(() {});
  }

  Future<void> _afterImportSucceeded() async {
    await BuiltinStations.instance.syncBuiltinStations();
    await _refresh();
  }

  /// 欲火直播内置频道表的条数：只作展示，读不到就只显示直播源个数。
  Future<void> _loadLiveChannelCount() async {
    try {
      final source = LiveSources.byId('yuhuo_live');
      if (source == null) return;
      final channels = await LiveSources.loadBuiltinListChannels(source);
      if (!mounted) return;
      setState(() => _liveChannelCount = channels.length);
    } catch (_) {
      // 读不到频道表不影响站源管理，静默只显示源个数。
    }
  }

  Future<void> _refresh() async {
    await SourceRegistry.instance.load();
    _lastFailure = await ImportFailureStore.read();
    if (mounted) setState(() {});
  }

  /// 顶部「导入数据库」入口（2026-11-29 用户令补齐）：与数据
  /// 库管理页完全同一条统一导入流——列 MYTV/db 可导文件，
  /// 选定后由统一分发按内容认库（站点/女优/磁力/合并）并走
  /// 后台导入任务。此前本页只有页尾的逐文件导入钮，用户在
  /// 长列表里根本翻不到，等于没有入口。
  Future<void> _startUnifiedImport() async {
    if (_jobService.state.value.running) return;
    final files = await _dbImportService.listMytvDbImportFiles();
    if (!mounted) return;
    final result = await Navigator.of(context).push<Object?>(
      MaterialPageRoute<Object?>(
        builder: (_) => UnifiedImportListPage(files: files),
      ),
    );
    if (!mounted || result == null) return;
    if (result == UnifiedImportListPage.pickOtherFile) {
      await _pickOtherFileForUnifiedImport();
      return;
    }
    final file = result as ({String name, String path, int sizeBytes});
    await _runUnifiedImport(
      path: file.path,
      sourceName: file.name,
      deleteAfter: false,
    );
  }

  /// 统一导入的次要方式：系统选择器选其他位置的小文件，先
  /// 拷进收件文件再认库分发（与数据库管理页同款）。
  Future<void> _pickOtherFileForUnifiedImport() async {
    if (_jobService.state.value.running) return;
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: '数据库文件', extensions: ['db', 'sql', 'gz']),
      ],
    );
    if (picked == null || !mounted) return;
    File inbox;
    try {
      inbox = await _dbImportService.inboxFileFor(picked.name);
      final sink = inbox.openWrite();
      try {
        await sink.addStream(picked.openRead());
      } finally {
        await sink.close();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入失败：${importFailureZh(e)}')),
      );
      return;
    }
    await _runUnifiedImport(
      path: inbox.path,
      sourceName: picked.name,
      deleteAfter: true,
    );
  }

  /// 发起统一导入：认库＋分发在 [UnifiedImportDispatch]，由
  /// [ImportJobService] 驱动（与页面解绑，切走照常跑完）。
  Future<void> _runUnifiedImport({
    required String path,
    required String sourceName,
    required bool deleteAfter,
  }) async {
    if (_jobService.state.value.running) return;
    final dispatch = UnifiedImportDispatch(
      source: ActressDbSource.instance,
      importService: _dbImportService,
    );
    await _jobService.start(
      sourceName: sourceName,
      runner: (onProgress, isCancelled) => dispatch.run(
        path: path,
        sourceName: sourceName,
        deleteAfter: deleteAfter,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
  }

  Future<void> _check(String siteId) async {
    if (_checking.contains(siteId)) return;
    setState(() {
      _checking.add(siteId);
      _checkResults.remove(siteId);
    });
    final error = await SourceRegistry.instance.checkSite(siteId);
    if (!mounted) return;
    setState(() {
      _checking.remove(siteId);
      _checkResults[siteId] = error;
    });
  }

  Future<void> _addDialog() async {
    final nameController = TextEditingController();
    final addressController = TextEditingController();
    var kind = SourceKind.customMaccms;
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: moyiSheetFill,
          title: const Text(
            '添加站源',
            style: TextStyle(color: Colors.white),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: '名称（可空，默认用地址）',
                    labelStyle: TextStyle(color: moyiMutedOnDark),
                    hintStyle: TextStyle(color: moyiMutedOnDark),
                    filled: true,
                    fillColor: moyiDarkCardFill,
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiGold),
                    ),
                  ),
                ),
                TextField(
                  controller: addressController,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: '地址',
                    hintText: 'MacCMS 站点地址或远程 JSON 配置地址',
                    labelStyle: TextStyle(color: moyiMutedOnDark),
                    hintStyle: TextStyle(color: moyiMutedOnDark),
                    filled: true,
                    fillColor: moyiDarkCardFill,
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiGold),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButton<SourceKind>(
                  value: kind,
                  isExpanded: true,
                  dropdownColor: moyiSheetFill,
                  style: const TextStyle(color: Colors.white),
                  items: const [
                    DropdownMenuItem(
                      value: SourceKind.customMaccms,
                      child: Text(
                        'MacCMS 站点',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.remoteJson,
                      child: Text(
                        '远程 JSON 配置',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.legadoImport,
                      child: Text(
                        '远程阅读书源 JSON',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => kind = value);
                  },
                ),
                const Text(
                  'MacCMS 站点按通用模板解析，个别模板可能不全；'
                  '远程 JSON 配置展开为影视站；远程阅读书源 JSON 展开为小说源。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              style: TextButton.styleFrom(foregroundColor: moyiGold),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: TextButton.styleFrom(foregroundColor: moyiGold),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    try {
      String message;
      if (kind == SourceKind.customMaccms) {
        final entry = await SourceRegistry.instance.addCustomMaccms(
          nameController.text,
          addressController.text,
        );
        message = '已添加站源：${entry.name}';
      } else if (kind == SourceKind.legadoImport) {
        final entries = await SourceRegistry.instance.addLegadoRemote(
          addressController.text,
        );
        message = '已导入 ${entries.length} 个书源';
      } else {
        final entry = await SourceRegistry.instance.addRemoteJson(
          nameController.text,
          addressController.text,
        );
        message = '已添加远程配置：${entry.detail}';
      }
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  Future<void> _addImportDialog() async {
    final nameController = TextEditingController();
    final sourceController = TextEditingController();
    final jarUrlController = TextEditingController();
    final classController = TextEditingController();
    final md5Controller = TextEditingController();
    final extController = TextEditingController();
    var kind = SourceKind.pyImport;
    var contentType = ContentType.mixed;
    // 选文件失败的文案：直接写在弹窗里（弹窗盖在页上，SnackBar 会被
    // 弹窗挡住看不见），与“选文件失败：原因”同款前缀。
    var pickError = '';
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AlertDialog(
          backgroundColor: moyiSheetFill,
          title: const Text(
            '导入蜘蛛',
            style: TextStyle(color: Colors.white),
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: '名称',
                    labelStyle: TextStyle(color: moyiMutedOnDark),
                    hintStyle: TextStyle(color: moyiMutedOnDark),
                    filled: true,
                    fillColor: moyiDarkCardFill,
                    border: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiDarkCardBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderSide: BorderSide(color: moyiGold),
                    ),
                  ),
                ),
                DropdownButton<SourceKind>(
                  value: kind,
                  isExpanded: true,
                  dropdownColor: moyiSheetFill,
                  style: const TextStyle(color: Colors.white),
                  items: const [
                    DropdownMenuItem(
                      value: SourceKind.pyImport,
                      child: Text(
                        'Python（选择 .py 文件，引擎直跑）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.jarImport,
                      child: Text(
                        'Jar（填 jar 地址与类名）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.jsImport,
                      child: Text(
                        'JS（粘贴源码，引擎直跑）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.xbpqImport,
                      child: Text(
                        'XBPQ（粘贴规则 JSON，声明式解析）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: SourceKind.legadoImport,
                      child: Text(
                        '阅读书源（粘贴 JSON，可含多个源）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) setDialogState(() => kind = value);
                  },
                ),
                DropdownButton<ContentType>(
                  value: contentType,
                  isExpanded: true,
                  dropdownColor: moyiSheetFill,
                  style: const TextStyle(color: Colors.white),
                  items: const [
                    DropdownMenuItem(
                      value: ContentType.mixed,
                      child: Text(
                        '类型：综合（影视与阅读都出现）',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: ContentType.video,
                      child: Text(
                        '类型：影视',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: ContentType.novel,
                      child: Text(
                        '类型：小说',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: ContentType.comic,
                      child: Text(
                        '类型：漫画',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                    DropdownMenuItem(
                      value: ContentType.audio,
                      child: Text(
                        '类型：听书',
                        style: TextStyle(color: Colors.white),
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => contentType = value);
                    }
                  },
                ),
                if (kind == SourceKind.pyImport) ...[
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        try {
                          final picked = await pickTextFile(
                            label: 'Python',
                            extensions: ['py'],
                          );
                          if (picked == null) return;
                          setDialogState(() {
                            sourceController.text = picked.content;
                            pickError = '';
                          });
                        } catch (e) {
                          setDialogState(
                            () => pickError = '选文件失败：$e',
                          );
                        }
                      },
                      style: OutlinedButton.styleFrom(
                        foregroundColor: moyiGold,
                        side: const BorderSide(color: moyiDarkCardBorder),
                      ),
                      icon: const Icon(Icons.folder_open),
                      label: const Text('选择 .py 文件'),
                    ),
                  ),
                  if (pickError.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        pickError,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Colors.redAccent,
                        ),
                      ),
                    ),
                  TextField(
                    controller: sourceController,
                    maxLines: 8,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(
                      labelText: '蜘蛛源码',
                      hintText:
                          '选择 .py 文件后源码显示在这里（含 class Spider），也可直接粘贴',
                    ),
                  ),
                ],
                if (kind == SourceKind.jarImport) ...[
                  TextField(
                    controller: jarUrlController,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(labelText: 'jar 地址'),
                  ),
                  TextField(
                    controller: classController,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(
                      labelText: '类名（可空，自动枚举首个可实例化类）',
                    ),
                  ),
                  TextField(
                    controller: md5Controller,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(labelText: 'jar md5（可空）'),
                  ),
                  TextField(
                    controller: extController,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(labelText: 'ext（可空）'),
                  ),
                ],
                if (kind == SourceKind.jsImport)
                  TextField(
                    controller: sourceController,
                    maxLines: 8,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(
                      labelText: '蜘蛛源码',
                      hintText: '粘贴 .js 文件全文，含 homeContent 等方法',
                    ),
                  ),
                if (kind == SourceKind.xbpqImport)
                  TextField(
                    controller: sourceController,
                    maxLines: 8,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(
                      labelText: 'XBPQ 规则',
                      hintText: '粘贴规则 JSON 全文，含主页地址、分类、数组等字段',
                    ),
                  ),
                if (kind == SourceKind.legadoImport)
                  TextField(
                    controller: sourceController,
                    maxLines: 8,
                    style: const TextStyle(color: Colors.white),
                    decoration: _moyiDialogField(
                      labelText: '阅读书源 JSON',
                      hintText: '粘贴单个书源或书源数组，站名取源里自带的名字',
                    ),
                  ),
                const Text(
                  '引擎仅支持 Android；其他平台导入后暂不可播放。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              style: TextButton.styleFrom(foregroundColor: moyiGold),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              style: TextButton.styleFrom(foregroundColor: moyiGold),
              child: const Text('添加'),
            ),
          ],
        ),
      ),
    );
    if (result != true || !mounted) return;
    try {
      List<SourceEntry> added;
      if (kind == SourceKind.pyImport) {
        added = [
          await SourceRegistry.instance.addPyImport(
            nameController.text,
            sourceController.text,
            contentType: contentType,
          ),
        ];
      } else if (kind == SourceKind.jarImport) {
        added = [
          await SourceRegistry.instance.addJarImport(
            nameController.text,
            jarUrlController.text,
            classController.text,
            md5Controller.text,
            extController.text,
            contentType: contentType,
          ),
        ];
      } else if (kind == SourceKind.xbpqImport) {
        added = [
          await SourceRegistry.instance.addXbpqImport(
            nameController.text,
            sourceController.text,
            contentType: contentType,
          ),
        ];
      } else if (kind == SourceKind.legadoImport) {
        added = await SourceRegistry.instance.addLegadoImport(
          sourceController.text,
          contentType: contentType,
        );
      } else {
        added = [
          await SourceRegistry.instance.addJsImport(
            nameController.text,
            sourceController.text,
            contentType: contentType,
          ),
        ];
      }
      await _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(describeImportedEntries(added))),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(e.toString())));
      }
    }
  }

  /// 本地文件批量导入（统一入口）：一次多选 py/json/html/js，逐个按
  /// 扩展名 + 内容嗅探分流到现有解析器，单个失败不中断整批，最后
  /// 弹一次汇总（成功几个、失败几个、失败原因、每个站分到哪个区）。
  /// 选文件器本身起不来/读不到时弹“选文件失败：原因”，不静默。
  Future<void> _importLocalFiles() async {
    List<PickedTextFile> picked;
    try {
      picked = await pickTextFiles(
        label: '本地源文件',
        extensions: ['py', 'json', 'html', 'htm', 'js'],
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('选文件失败：$e')));
      return;
    }
    if (picked.isEmpty) return;
    final result =
        await LocalFileImportService.instance.importPickedFiles(picked);
    await _refresh();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: moyiSheetFill,
        title: const Text(
          '批量导入结果',
          style: TextStyle(color: Colors.white),
        ),
        content: SingleChildScrollView(
          child: Text(
            result.summaryText,
            style: const TextStyle(color: Colors.white),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            style: TextButton.styleFrom(foregroundColor: moyiGold),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 从文件夹批量导入（2026-12-02）：系统目录授权后递归读取
  /// .py/.json/.js/.html，一次灌进同一导入链；单个坏文件不中断整批。
  /// 上限（500 个 / 单文件 8MB / 合计 40MB）由原生侧把关，超了在
  /// 汇总末尾说明，不静默截断。
  Future<void> _importFromFolder() async {
    ({List<PickedTextFile> files, bool truncated}) picked;
    try {
      picked = await FolderSourceImport.pick();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('选文件夹失败：$e')));
      return;
    }
    if (picked.files.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('这个文件夹里没找到 .py / .json / .js / .html 文件'),
        ),
      );
      return;
    }
    final result = await LocalFileImportService.instance.importPickedFiles(
      picked.files,
    );
    await _refresh();
    if (!mounted) return;
    final text = picked.truncated
        ? '${result.summaryText}\n\n'
              '文件夹里文件太多，只读了前面一部分（上限 500 个 / 合计 40MB），剩下的换个目录再导一次。'
        : result.summaryText;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: moyiSheetFill,
        title: const Text(
          '文件夹导入结果',
          style: TextStyle(color: Colors.white),
        ),
        content: SingleChildScrollView(
          child: Text(
            text,
            style: const TextStyle(color: Colors.white),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            style: TextButton.styleFrom(foregroundColor: moyiGold),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final registry = SourceRegistry.instance;
    final builtin = registry.builtinEntries();
    final builtinJar = registry.custom
        .where(
          (entry) =>
              entry.extra['builtin'] == true &&
              entry.extra['builtinManaged'] != true,
        )
        .toList();
    // 新内置站（manifest 注册）：只读组展示，启停走登记行
    // enabled；internal 行是演员库内部借用，不在本页出列。
    final builtinStations = registry.custom
        .where(
          (entry) =>
              entry.extra['builtinManaged'] == true &&
              entry.extra['internal'] != true,
        )
        .toList();
    final custom = registry.custom
        .where((entry) => entry.extra['builtin'] != true)
        .toList();
    // 一级分组按技术（见 managementTechGroups）；混合技术组不按类型
    // 再拆组，每行副标题里已有类型标（影视/小说/漫画/听书/综合）区分；
    // 阅读区与换源仍按类型过滤，那是行为，不随分组显示变。
    final techGroups = managementTechGroups(custom);
    final liveNames = LiveSources.builtin.map((s) => s.name).join('、');
    return MoyiPageBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: const Text('站源管理'),
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          foregroundColor: Colors.white,
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: [
                  if (_lastFailure != null) _failureCard(_lastFailure!),
                  ..._section('import', '导入', [
                    _rowCard(
                      ListTile(
                        key: const ValueKey('source-management-unified-import'),
                        leading: const Icon(
                          Icons.file_download_outlined,
                          color: moyiGold,
                        ),
                        title: const Text(
                          '导入数据库',
                          style: TextStyle(color: moyiBodyOnDark),
                        ),
                        subtitle: Text(
                          _jobService.state.value.running
                              ? '正在导入：${_jobService.state.value.sourceName ?? ''}'
                              : '从 MYTV/db 导入女优库 / 磁力库 / 合并库，软件按内容自动认库',
                          style: const TextStyle(color: moyiMutedOnDark),
                        ),
                        trailing: const Icon(
                          Icons.chevron_right,
                          color: moyiMutedOnDark,
                        ),
                        onTap: _jobService.state.value.running
                            ? null
                            : _startUnifiedImport,
                      ),
                    ),
                  ]),
                  ..._section('builtin-drama', '内置短剧', [
                    for (final entry in builtin) _builtinTile(entry),
                  ]),
                  for (final group in techGroups)
                    ..._section('tech:${group.title}', group.title, [
                      if (group.entries.isEmpty)
                        _rowCard(
                          ListTile(
                            title: Text(
                              group.emptyTitle,
                              style: const TextStyle(color: moyiMutedOnDark),
                            ),
                          ),
                        ),
                      for (final entry in group.entries) _customTile(entry),
                    ]),
                  ..._section('live', '直播源', [
                    _rowCard(
                      ListTile(
                        title: const Text(
                          '直播源汇总',
                          style: TextStyle(color: moyiBodyOnDark),
                        ),
                        subtitle: Text(
                          (_liveChannelCount == null
                                  ? '${LiveSources.builtin.length} 个直播源：$liveNames'
                                  : '${LiveSources.builtin.length} 个直播源：$liveNames'
                                        '，其中欲火直播频道表 $_liveChannelCount 条') +
                              // 瘦身步骤 3 起清单类直播源改走插件包：
                              // 没装任何直播包时在汇总卡上给出去处。
                              (LiveSources.pluginSources.isEmpty
                                  ? '。更多直播源在站点列表的插件区，装好直播插件包后会自动出现在这里'
                                  : ''),
                          style: const TextStyle(color: moyiMutedOnDark),
                        ),
                      ),
                    ),
                  ]),
                  ..._section('builtin-stations', '内置站', [
                    if (builtinStations.isEmpty)
                      _rowCard(
                        const ListTile(
                          title: Text(
                            '暂无内置站',
                            style: TextStyle(color: moyiMutedOnDark),
                          ),
                        ),
                      ),
                    for (final entry in builtinStations)
                      _builtinStationTile(entry),
                  ]),
                  ..._section('jar-builtin', 'jar 内置', [
                    if (builtinJar.isEmpty)
                      _rowCard(
                        const ListTile(
                          title: Text(
                            '暂无 jar 内置站源',
                            style: TextStyle(color: moyiMutedOnDark),
                          ),
                        ),
                      ),
                    for (final entry in builtinJar) _customTile(entry),
                  ]),
                  ..._section('content', '内容源', [
                    _rowCard(
                      const ListTile(
                        title: Text(
                          '小说 / 听书 / 漫画内容源',
                          style: TextStyle(color: moyiBodyOnDark),
                        ),
                        subtitle: Text(
                          '各组按技术分，行内带类型标（影视/小说/漫画/听书/综合）区分；'
                          '阅读区与换源仍按类型过滤',
                          style: TextStyle(color: moyiMutedOnDark),
                        ),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 24),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: OutlinedButton(
                      onPressed: _addDialog,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: moyiGold,
                        side: const BorderSide(color: moyiDarkCardBorder),
                      ),
                      child: const Text('添加 MacCMS / 远程 JSON 站源'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: OutlinedButton(
                      onPressed: _addImportDialog,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: moyiGold,
                        side: const BorderSide(color: moyiDarkCardBorder),
                      ),
                      child: const Text('导入 Python / Jar / JS / XBPQ'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    child: OutlinedButton(
                      onPressed: _importLocalFiles,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: moyiGold,
                        side: const BorderSide(color: moyiDarkCardBorder),
                      ),
                      child: const Text('批量导入本地文件（.py / .json / .html）'),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: OutlinedButton(
                      key: const ValueKey('source-management-import-folder'),
                      onPressed: _importFromFolder,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: moyiGold,
                        side: const BorderSide(color: moyiDarkCardBorder),
                      ),
                      child: const Text('从文件夹批量导入（选一个目录）'),
                    ),
                  ),
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 24),
                    child: Text(
                      '一次可选多个文件；单个失败不中断整批，导完汇总一次告诉你每个站分到了影视区还是小说区；导进影视区的站，下次打开影视区切换弹窗时直接切到导入区。',
                      style: TextStyle(
                        fontSize: 12,
                        color: moyiMutedOnDark,
                      ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  /// 深底上的站源行：深紫半透明卡底 + 紫描边（与搜索页同款）。
  ///
  /// 卡里再包一层透明 Material：ListTile 的墨水溅画在最近的 Material
  /// 祖先上，没有这层会被外面的 DecoratedBox 底色盖住（Flutter 断言）。
  /// 最近一次失败卡（2026-11-29 失败可见化批）：范围 + 时间
  /// + 中文原因，重启后仍显示；原因写入时已清洗，绝不含英
  /// 文异常原文。用户确认无碍后可手动清除。
  Widget _failureCard(ImportFailureRecord failure) {
    final at = failure.at;
    String two(int v) => v.toString().padLeft(2, '0');
    final when =
        '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Container(
        key: const ValueKey('last-import-failure'),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: moyiDarkCardFill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.redAccent.withValues(alpha: .55)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    '上次${failure.scopeZh}失败（$when）',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('last-import-failure-clear'),
                  onPressed: () async {
                    await ImportFailureStore.clear();
                    if (mounted) setState(() => _lastFailure = null);
                  },
                  child: const Text('清除', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            Text(
              failure.reasonZh,
              style: const TextStyle(color: moyiMutedOnDark, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowCard(Widget child) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: BoxDecoration(
      color: moyiDarkCardFill,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: moyiDarkCardBorder),
    ),
    child: Material(
      type: MaterialType.transparency,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
  );

  /// 金色开关：开态金 track + 白 thumb，未开态白 12% track（深底可读，
  /// 与原来主题金开关同色，不断开关逻辑）。
  Widget _goldSwitch({
    required bool value,
    required ValueChanged<bool> onChanged,
  }) => Switch(
    value: value,
    onChanged: onChanged,
    activeTrackColor: moyiGold,
    activeThumbColor: Colors.white,
    inactiveTrackColor: Colors.white.withValues(alpha: 0.12),
    inactiveThumbColor: Colors.white,
    trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
  );

  /// 分节折叠（2026-11-29 用户令恢复）：分节头可点，点一下
  /// 收起本节、再点展开；默认全展开（与平铺观感一致），状态
  /// 只记页内、不落盘——重进页面回到全展开。
  /// （代码考古：本页在可达历史里从未有过折叠实现，此为按
  /// 用户口径新增的同等交互，非旧代码复活。）
  List<Widget> _section(String key, String title, List<Widget> body) {
    final collapsed = _collapsedSections.contains(key);
    return [
      InkWell(
        key: ValueKey('source-management-section-$key'),
        onTap: () => setState(() {
          if (collapsed) {
            _collapsedSections.remove(key);
          } else {
            _collapsedSections.add(key);
          }
        }),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 20, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
              ),
              Icon(
                collapsed ? Icons.expand_more : Icons.expand_less,
                size: 18,
                color: moyiMutedOnDark,
              ),
            ],
          ),
        ),
      ),
      if (!collapsed) ...body,
    ];
  }

  Widget _builtinTile(SourceEntry entry) {
    final checking = _checking.contains(entry.id);
    final checkError = _checkResults[entry.id];
    final clientExists =
        SourceRegistry.instance.hasDramaContentClient(entry.id) ||
        entry.id == 'original';
    return _rowCard(
      ListTile(
        title: Text(
          entry.name,
          style: const TextStyle(color: moyiBodyOnDark),
        ),
        subtitle: Text(
          checkError == null
              ? (entry.enabled
                    ? '已启用'
                    : '已关闭，不出现在站点列表与全局搜索')
              : '检测失败：$checkError',
          style: const TextStyle(color: moyiMutedOnDark),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (clientExists)
              TextButton(
                onPressed: checking ? null : () => _check(entry.id),
                style: TextButton.styleFrom(foregroundColor: moyiGold),
                child: Text(checking ? '检测中…' : '检测'),
              ),
            _goldSwitch(
              value: entry.enabled,
              onChanged: (value) async {
                await SourceRegistry.instance.setBuiltinEnabled(
                  entry.id,
                  value,
                );
                await _refresh();
              },
            ),
          ],
        ),
      ),
    );
  }

  /// 可浏览的导入源：有内容客户端的 legado/py/jar/js/xbpq 导入源；
  /// 预置内置站不走这里（影视与午夜页已有它们的浏览入口）。
  bool _browsable(SourceEntry entry) {
    if (entry.extra['builtin'] == true) return false;
    return entry.kind == SourceKind.legadoImport ||
        entry.kind == SourceKind.pyImport ||
        entry.kind == SourceKind.jarImport ||
        entry.kind == SourceKind.jsImport ||
        entry.kind == SourceKind.xbpqImport;
  }

  /// 新内置站只读行：名字＋类型＋启用开关（走登记行 enabled，
  /// 与 SourceRegistry.setCustomEnabled 同口），不给删除/改类
  /// 型入口（站点随包发布，删改走发版）。
  Widget _builtinStationTile(SourceEntry entry) {
    return _rowCard(
      ListTile(
        title: Text(
          entry.name,
          style: const TextStyle(color: moyiBodyOnDark),
        ),
        subtitle: Text(
          '${entry.kind.label} · ${entry.contentType.label}',
          style: const TextStyle(color: moyiMutedOnDark),
        ),
        trailing: _goldSwitch(
          value: entry.enabled,
          onChanged: (value) async {
            await SourceRegistry.instance.setCustomEnabled(
              entry.id,
              value,
            );
            await _refresh();
          },
        ),
      ),
    );
  }

  Widget _customTile(SourceEntry entry) {
    final checking = _checking.contains(entry.id);
    final checkError = _checkResults[entry.id];
    final playable = entry.kind == SourceKind.customMaccms;
    return _rowCard(
      ListTile(
        title: Text(
          entry.name,
          style: const TextStyle(color: moyiBodyOnDark),
        ),
        subtitle: Text(
          [
            '${entry.kind.label} · ${entry.contentType.label}',
            if (entry.address.isNotEmpty) entry.address,
            if (entry.detail.isNotEmpty) entry.detail,
            if (entry.extra['downloadPath'] is String &&
                (entry.extra['downloadPath'] as String).isNotEmpty)
              '下载文件：${entry.extra['downloadPath']}',
            if (checkError != null) '检测失败：$checkError',
          ].join('\n'),
          style: const TextStyle(color: moyiMutedOnDark),
        ),
        isThreeLine: true,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_browsable(entry))
              TextButton(
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SiteBrowsePage(
                      siteId: entry.id,
                      siteName: entry.name,
                    ),
                  ),
                ),
                style: TextButton.styleFrom(foregroundColor: moyiGold),
                child: const Text('浏览'),
              ),
            if (entry.kind == SourceKind.htmlImport)
              TextButton(
                onPressed: () {
                  final path = entry.extra['path'] as String?;
                  if (path == null || path.isEmpty) return;
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => LocalHtmlViewerPage(
                        title: entry.name,
                        filePath: path,
                      ),
                    ),
                  );
                },
                style: TextButton.styleFrom(foregroundColor: moyiGold),
                child: const Text('打开'),
              ),
            PopupMenuButton<ContentType>(
              icon: const Icon(
                Icons.category_outlined,
                color: moyiMutedOnDark,
              ),
              tooltip: '改类型',
              onSelected: (type) async {
                await SourceRegistry.instance.setCustomContentType(
                  entry.id,
                  type,
                );
                await _refresh();
              },
              itemBuilder: (_) => [
                for (final type in ContentType.values)
                  PopupMenuItem(
                    value: type,
                    child: Text(
                      type == entry.contentType
                          ? '${type.label}（当前）'
                          : type.label,
                    ),
                  ),
              ],
            ),
            if (playable)
              TextButton(
                onPressed: checking ? null : () => _check(entry.id),
                style: TextButton.styleFrom(foregroundColor: moyiGold),
                child: Text(checking ? '检测中…' : '检测'),
              ),
            _goldSwitch(
              value: entry.enabled,
              onChanged: (value) async {
                await SourceRegistry.instance.setCustomEnabled(
                  entry.id,
                  value,
                );
                await _refresh();
              },
            ),
            IconButton(
              icon: const Icon(
                Icons.delete_outline,
                color: moyiMutedOnDark,
              ),
              onPressed: () async {
                await SourceRegistry.instance.removeCustom(entry.id);
                await _refresh();
              },
            ),
          ],
        ),
      ),
    );
  }
}
