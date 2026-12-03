import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../actress/actress_db_market.dart';
import '../actress/actress_db_package.dart';
import '../actress/actress_db_source.dart';
import '../actress/import_job_service.dart';
import '../services/apk_plugin_repo.dart';
import '../services/apk_plugin_stations.dart';
import '../services/core_library_manager.dart';
import '../services/core_market.dart';
import '../services/file_text_picker.dart';
import '../services/idj_plugin_store.dart';
import '../services/ds_app_installer.dart';
import '../services/ds_resource_packs.dart';
import 'apk_install_wizard.dart';
import 'db_market_import_face.dart';
import 'series_detail/moyi_detail_theme.dart';
import 'site_grid_dialog.dart';

/// 插件组件：已装插件的站网格由选站弹窗本体渲染（弹窗插件区只
/// 留显示），本文件提供市场区段（订阅列表 + 安装）、添加面板
/// （本地插件包 / 远程插件源）、卸载确认与已装条目构建——市场
/// 与管理全套内嵌在「我的」页插件管理区段（mine_plugin_section
/// .dart，用户 2026-11-27 20:16 令：原地折叠展开、不跳页），
/// 弹窗里不再出现。
///
/// 更新口径（用户 2026-11-27 令）：插件第一次由用户手动安装后，
/// 之后的新版由仓库在市场加载时后台静默自动装上——市场与已装
/// 列表不显示任何「更新 / 可更新 / 有新版本」字样或角标。
/// 卸载入口只在「我的」页插件管理区段：已装卡长按/卡内按钮与市场卡长按
/// （弹同一确认框）。卸载清已装账（包、索引、站点注册）并留一条
/// 「已卸载」记录（仓库持久化）：市场条目自此隐藏，远程版本高于
/// 卸载时版本才重新出现、可安装；装回后记录清除（四态见仓库
/// marketEntryHiddenAfterUninstall）。
///
/// 远程地址口径（用户 2026-11-26 令）：订阅地址绑定在程序里、
/// 界面永不显示地址原文——内置源只显示「官方插件源」，用户源只
/// 显示订阅自带名；条目里的包地址同样不展示。
///
/// 插件区不受境界控制（用户 2026-11-29 19:49 令）：境界分档锁
/// 只管切站弹窗内置区；成人插件在任何境界下都照常显示——市场
/// 条目、已装网格、切站弹窗插件区条目都不再按修为过滤。此前
/// 这里挂过一道跟第 1 档走的成人闸（idjAdultGateOpen），已按令
/// 整段摘除。

/// 已装插件 → 插件区站网格条目：只列启用、未损坏、能当站点用的
/// （video / shortdrama）；成人与否不影响入列（见文件头注）。
/// comic / live 已装但不进网格（本批未接内容链，市场行里如实标注）。
List<SiteGridEntry> pluginZoneEntriesFromInstalled(
  List<IdjInstalledPlugin> installed,
) {
  return [
    for (final plugin in installed)
      if (!plugin.damaged &&
          plugin.entry.enabled &&
          plugin.entry.siteKey.isNotEmpty &&
          (plugin.manifest?.type == 'video' ||
              plugin.manifest?.type == 'shortdrama'))
        (
          id: plugin.entry.siteKey,
          name: plugin.entry.name,
          zone: SiteGridZone.plugin,
          group: SiteGridGroup.video,
        ),
  ];
}

/// 卸载确认框（「我的」页插件管理区段已装网格与市场卡共用）：说清后果——站
/// 从列表移除、运行数据保留、重装可恢复。
Future<bool> confirmUninstallPlugin(BuildContext context, String name) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (confirmContext) => AlertDialog(
      key: const ValueKey('plugin-uninstall-confirm'),
      backgroundColor: moyiSheetFill,
      title: const Text(
        '卸载插件',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      content: Text(
        '确定卸载「$name」吗？卸载后该站从站点列表移除；插件的本地数据会保留，重装后可恢复。',
        style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
      ),
      actions: [
        TextButton(
          key: const ValueKey('plugin-uninstall-cancel'),
          onPressed: () => Navigator.pop(confirmContext, false),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('plugin-uninstall-ok'),
          onPressed: () => Navigator.pop(confirmContext, true),
          child: const Text('卸载', style: TextStyle(color: Colors.redAccent)),
        ),
      ],
    ),
  );
  return confirmed == true;
}

void _showSnack(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
  );
}

/// 「我的」页插件管理区段右上角「+」的添加面板：添加本地插件
/// 包 / 添加远程插件源。完成后经 [onChanged] 通知区段刷新。
Future<void> showPluginAddSheet(
  BuildContext context, {
  required IdjPluginStore store,
  required VoidCallback onChanged,
}) async {
  final action = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: moyiSheetFill,
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const ValueKey('plugin-add-local'),
            leading: const Icon(Icons.file_open, color: moyiCyan),
            title: const Text(
              '添加本地插件包',
              style: TextStyle(color: Colors.white, fontSize: 15),
            ),
            subtitle: const Text(
              '选择 .idjplugin 文件安装',
              style: TextStyle(color: moyiMutedOnDark, fontSize: 12),
            ),
            onTap: () => Navigator.pop(sheetContext, 'local'),
          ),
          ListTile(
            key: const ValueKey('plugin-add-remote'),
            leading: const Icon(Icons.cloud_download, color: moyiCyan),
            title: const Text(
              '添加远程插件源',
              style: TextStyle(color: Colors.white, fontSize: 15),
            ),
            subtitle: const Text(
              '粘贴插件源地址，里面的插件会出现在插件市场里',
              style: TextStyle(color: moyiMutedOnDark, fontSize: 12),
            ),
            onTap: () => Navigator.pop(sheetContext, 'remote'),
          ),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  if (action == 'local') {
    await _addLocalPlugin(context, store: store, onChanged: onChanged);
  } else if (action == 'remote') {
    await _addRemoteSubscription(context, store: store, onChanged: onChanged);
  }
}

Future<void> _addLocalPlugin(
  BuildContext context, {
  required IdjPluginStore store,
  required VoidCallback onChanged,
}) async {
  final picked = await pickTextFile(
    label: '插件包',
    extensions: ['idjplugin'],
  );
  if (picked == null || !context.mounted) return;
  var succeeded = false;
  String message;
  try {
    final installed = await store.installBundleText(picked.content);
    succeeded = true;
    final typeNote =
        (installed.manifest?.type == 'comic' ||
            installed.manifest?.type == 'live')
        ? '（该类型暂未接站点链）'
        : '';
    message = '已安装插件「${installed.entry.name}」$typeNote';
  } catch (error) {
    // 异常原文不上界面：已定义的人话失败直接用，其余给中文兜底。
    debugPrint('本地插件包安装失败：$error');
    message = idjPluginUserErrorText(error, '安装失败，请稍后重试');
  }
  if (!context.mounted) return;
  if (succeeded) onChanged();
  _showSnack(context, message);
}

Future<void> _addRemoteSubscription(
  BuildContext context, {
  required IdjPluginStore store,
  required VoidCallback onChanged,
}) async {
  final controller = TextEditingController();
  final url = await showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const ValueKey('plugin-add-remote-dialog'),
      backgroundColor: moyiSheetFill,
      title: const Text(
        '添加远程插件源',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      content: TextField(
        key: const ValueKey('plugin-add-remote-field'),
        controller: controller,
        style: const TextStyle(color: Colors.white, fontSize: 14),
        decoration: const InputDecoration(
          hintText: '粘贴插件源地址（https）',
          hintStyle: TextStyle(color: moyiMutedOnDark),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialogContext),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('plugin-add-remote-submit'),
          onPressed: () =>
              Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('添加'),
        ),
      ],
    ),
  );
  if (url == null || url.isEmpty || !context.mounted) return;
  var succeeded = false;
  String message;
  try {
    final subscription = await store.addSubscription(url);
    succeeded = true;
    message = '已添加插件源「${subscription.displayName}」';
  } catch (error) {
    debugPrint('添加远程插件源失败：$error');
    message = idjPluginUserErrorText(error, '添加插件源失败，请检查地址后重试');
  }
  if (!context.mounted) return;
  if (succeeded) onChanged();
  _showSnack(context, message);
}

/// 插件市场区段：订阅分组（内置源在前）+ 逐条安装按钮 +
/// 已装状态。打开时重拉订阅（内容不持久化）；失败留旧列表记错误。
/// 列表先按现状上屏，随后在后台静默自动更新已装插件（见
/// [IdjPluginStore.autoUpdateFromSubscriptions]），装好后只刷新
/// 卡片状态，不弹提示、不显示更新字样。
class PluginMarketSection extends StatefulWidget {
  const PluginMarketSection({
    super.key,
    required this.store,
    required this.onChanged,
  });

  final IdjPluginStore store;

  /// 装/卸/订阅变化后通知插件管理区段刷新已装列表。
  final VoidCallback onChanged;

  @override
  State<PluginMarketSection> createState() => _PluginMarketSectionState();
}

class _PluginMarketSectionState extends State<PluginMarketSection> {
  List<IdjSubscription>? _subscriptions;
  Map<String, IdjInstalledPlugin> _installedById = {};
  Map<String, String> _uninstalledVersions = {};
  String? _busyPluginId;
  bool _loading = true;
  bool _autoUpdating = false;

  /// 市场网格展开态（用户 2026-11-27 20:16 令）：内嵌在「我的」
  /// 页里默认收起、每源网格只露三排，点「展开全部」看全、再点
  /// 收回。开关是区段级的：多个订阅源共用同一展开态。
  bool _expanded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    try {
      final subscriptions = await widget.store.loadSubscriptions();
      final installed = await widget.store.listInstalled();
      final uninstalled = await widget.store.readUninstalledVersions();
      if (!mounted) return;
      setState(() {
        _subscriptions = subscriptions;
        _installedById = {
          for (final plugin in installed) plugin.entry.pluginId: plugin,
        };
        _uninstalledVersions = uninstalled;
        _loading = false;
      });
      // 现状先上屏，自动更新在后台跑，不拖慢进页。
      unawaited(_autoUpdate(subscriptions));
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      debugPrint('插件市场加载失败：$error');
      _showSnack(context, idjPluginUserErrorText(error, '插件市场加载失败，请稍后重试'));
    }
  }

  /// 后台静默自动更新：把订阅里版本更高的已装插件装上。结束时
  /// 无条件重读已装映射刷新卡片状态（本区段可能被重挂载、先行
  /// 的另一轮已经装好的结果也要带回本实例），装到新版时再通知
  /// 弹窗网格对账；全程不弹提示、不出现更新字样。失败由仓库
  /// 逐个记日志保旧版，这里整体异常同样只记日志。
  Future<void> _autoUpdate(List<IdjSubscription> subscriptions) async {
    if (_autoUpdating) return;
    _autoUpdating = true;
    try {
      final updated = await widget.store.autoUpdateFromSubscriptions(
        subscriptions,
      );
      if (!mounted) return;
      final installed = await widget.store.listInstalled();
      final uninstalled = await widget.store.readUninstalledVersions();
      if (!mounted) return;
      setState(() {
        _installedById = {
          for (final plugin in installed) plugin.entry.pluginId: plugin,
        };
        _uninstalledVersions = uninstalled;
      });
      if (updated.isNotEmpty) widget.onChanged();
    } catch (error) {
      debugPrint('插件自动更新失败：$error');
    } finally {
      _autoUpdating = false;
    }
  }

  Future<void> _install(IdjSubscriptionPlugin plugin) async {
    setState(() => _busyPluginId = plugin.id);
    try {
      final installed = await widget.store.installFromSubscriptionPlugin(
        plugin,
      );
      widget.onChanged();
      await _load();
      if (!mounted) return;
      var message = '已安装插件「${installed.entry.name}」';
      final manifest = installed.manifest;
      if (manifest != null &&
          (manifest.type == 'comic' || manifest.type == 'live')) {
        message += '（该类型暂未接站点链）';
      }
      _showSnack(context, message);
    } catch (error) {
      debugPrint('插件安装失败（${plugin.id}）：$error');
      if (mounted) {
        _showSnack(context, idjPluginUserErrorText(error, '安装失败，请稍后重试'));
      }
    } finally {
      if (mounted) setState(() => _busyPluginId = null);
    }
  }

  /// 市场卡长按卸载（用户 2026-11-27 令，入口在插件管理区段）：
  /// 弹共用确认框，确认后走仓库卸载——包、索引、站点注册清干净，
  /// 并留「已卸载」记录；本卡随列表重拉消失（远程升版后才重新
  /// 出现，见仓库四态口径）。
  Future<void> _uninstallFromCard(IdjSubscriptionPlugin plugin) async {
    final confirmed = await confirmUninstallPlugin(context, plugin.name);
    if (!confirmed || !mounted) return;
    try {
      await widget.store.uninstall(plugin.id);
    } catch (error) {
      debugPrint('卸载插件失败（${plugin.id}）：$error');
      if (mounted) {
        _showSnack(context, idjPluginUserErrorText(error, '卸载失败，请稍后重试'));
      }
      return;
    }
    if (!mounted) return;
    widget.onChanged();
    await _load();
    if (!mounted) return;
    _showSnack(context, '已卸载插件「${plugin.name}」');
  }

  Future<void> _confirmRemoveSubscription(IdjSubscription subscription) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: moyiSheetFill,
        title: const Text(
          '删除插件源',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Text(
          '删除插件源「${subscription.displayName}」？已经装好的插件不受影响。',
          style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text(
              '删除',
              style: TextStyle(color: Colors.redAccent),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      await widget.store.removeSubscription(subscription.url);
    } catch (error) {
      // 原先这段没有兜底：删源失败是未捕获异步错误。原文进日志，
      // 界面给中文提示，列表保持原样。
      debugPrint('删除插件源失败：$error');
      if (mounted) _showSnack(context, '删除插件源失败，请稍后重试');
      return;
    }
    if (!mounted) return;
    widget.onChanged();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const ValueKey('plugin-market-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Text(
              '插件市场',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
            const Spacer(),
            IconButton(
              key: const ValueKey('plugin-market-refresh'),
              icon: const Icon(Icons.refresh, color: moyiMutedOnDark, size: 20),
              onPressed: _loading ? null : _load,
            ),
          ],
        ),
        if (_loading && _subscriptions == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text(
              '正在加载插件市场…',
              style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
            ),
          ),
        if (_subscriptions != null)
          for (final subscription in _subscriptions!)
            _subscriptionBlock(subscription),
      ],
    );
  }

  Widget _subscriptionBlock(IdjSubscription subscription) {
    final visiblePlugins = [
      for (final plugin in subscription.plugins)
        if (// 四态「已卸载隐藏」：没装着、且有已卸载记录、且远程
            // 版本不高于卸载时版本 → 整条不显示。已装条目不走
            // 这条（装回时记录已在仓库清掉）。
            (_installedById.containsKey(plugin.id) ||
                !IdjPluginStore.marketEntryHiddenAfterUninstall(
                  remoteVersion: plugin.version,
                  uninstalledVersion: _uninstalledVersions[plugin.id],
                )))
          plugin,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        GestureDetector(
          onLongPress: subscription.isBuiltIn
              ? null
              : () => _confirmRemoveSubscription(subscription),
          child: Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Text(
              subscription.displayName,
              style: const TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: moyiCyan,
              ),
            ),
          ),
        ),
        if (subscription.error.isNotEmpty && subscription.plugins.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                const Expanded(
                  child: Text(
                    '这个插件源暂时拉不到，检查网络后重试',
                    style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
                  ),
                ),
                TextButton(
                  key: const ValueKey('plugin-market-retry'),
                  onPressed: _load,
                  child: const Text('重试'),
                ),
              ],
            ),
          ),
        if (visiblePlugins.isNotEmpty) _pluginGrid(visiblePlugins),
        for (final cms in subscription.cms)
          ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(
              cms.name,
              style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
            ),
            trailing: const Text(
              '采集站 · 暂不支持',
              style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
            ),
          ),
      ],
    );
  }

  /// 市场条目三列网格（用户 2026-11-27 令，与选站弹窗站卡网格同
  /// 列数口径：宽屏 4 列、手机宽 3 列）。旧的单列长条行（ListTile
  /// 尾随大按钮）已撤：卡内依次是首字图标块、站名、版本/状态、
  /// 安装动作，动作收在卡边界内，不再有行外溢出的按钮。
  /// 门禁过滤在组表时已完成（visiblePlugins），网格按过滤后的
  /// 列表紧凑排布，不留空位。
  /// 折叠口径（用户 2026-11-27 20:16 令）：收起时每源网格只露
  /// 三排，超过三排时网格下方出「展开全部 / 收起」开关（区段级
  /// 展开态，各源共用），原地展开收回、不跳页。
  Widget _pluginGrid(List<IdjSubscriptionPlugin> plugins) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 500 ? 4 : 3;
        const spacing = 8.0;
        final tileWidth = (width - spacing * (columns - 1)) / columns;
        // 卡高：16:9 图标块 + 站名（两行）+ 状态一行 + 动作区，
        // 与站卡网格的卡高口径接近，两个网格上下对齐不跳。
        final extent = tileWidth * 9 / 16 + 104;
        final cap = columns * 3;
        final shown = _expanded
            ? plugins.length
            : (plugins.length < cap ? plugins.length : cap);
        return Column(
          children: [
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: columns,
                mainAxisSpacing: 10,
                crossAxisSpacing: spacing,
                mainAxisExtent: extent,
              ),
              itemCount: shown,
              itemBuilder: (context, index) => _pluginCard(plugins[index]),
            ),
            if (plugins.length > cap)
              Center(
                child: TextButton(
                  key: const ValueKey('plugin-market-expand'),
                  onPressed: () => setState(() => _expanded = !_expanded),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_expanded ? '收起' : '展开全部'),
                      Icon(
                        _expanded ? Icons.expand_less : Icons.expand_more,
                        size: 18,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _pluginCard(IdjSubscriptionPlugin plugin) {
    final installed = _installedById[plugin.id];
    final busy = _busyPluginId == plugin.id;
    final firstChar = plugin.name.isEmpty
        ? '?'
        : plugin.name.characters.first;
    // 状态行 + 动作：未装/损坏/已装/安装中四种。已装就是已装——
    // 订阅里版本更高也不摆「更新」（新版由自动更新在后台静默
    // 装上，用户 2026-11-27 令），状态只留已装版本号。
    final String status;
    final Widget action;
    if (busy) {
      status = '安装中…';
      action = const SizedBox(
        height: 30,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    } else if (installed == null) {
      status = 'v${plugin.version}';
      action = _cardActionButton(plugin, '安装');
    } else if (installed.damaged) {
      status = '已损坏 · v${installed.entry.version}';
      action = _cardActionButton(plugin, '重装');
    } else {
      status = 'v${installed.entry.version}';
      action = const SizedBox(
        height: 30,
        child: Center(
          child: Text(
            '已安装',
            style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
          ),
        ),
      );
    }
    final card = Container(
      key: ValueKey('plugin-market-row-${plugin.id}'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: moyiDarkCardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              color: moyiDarkCardFill,
              alignment: Alignment.center,
              child: Text(
                firstChar,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    plugin.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      color: Colors.white,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 11,
                      color: moyiMutedOnDark,
                    ),
                  ),
                  const Spacer(),
                  action,
                ],
              ),
            ),
          ),
        ],
      ),
    );
    // 已装条目长按卸载（与站网格长按同一确认框）；未装与安装中
    // 的卡不挂长按。手势包在卡外层，不拦卡内的安装/重装按钮点按。
    if (installed == null || busy) return card;
    return GestureDetector(
      onLongPress: () => _uninstallFromCard(plugin),
      child: card,
    );
  }

  Widget _cardActionButton(IdjSubscriptionPlugin plugin, String label) {
    return SizedBox(
      height: 30,
      width: double.infinity,
      child: FilledButton(
        key: ValueKey('plugin-install-${plugin.id}'),
        onPressed: () => _install(plugin),
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          minimumSize: const Size(0, 30),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          textStyle: const TextStyle(fontSize: 13),
        ),
        child: Text(label),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 站点插件包（.exe）区段：远程仓库浏览/下载安装 + 已装包列表 +
// 本地文件兜底安装。分发只走仓库与自有 .exe 格式；本地选文件是
// 兜底入口（装载器内部另有存量包迁移通道，界面不宣称）。
// 仓库老规矩：装过的包在仓库出现更高版本时由区段加载时静默
// 装上新版（界面不出现相关字样与角标）；卸载过的包在仓库列表
// 隐藏、仓库出了更高版本才重新出现；卸载走长按或行尾按钮、
// 同一确认框。
// ---------------------------------------------------------------------------

/// 站点包条目的统一识别图：凡人软件图标（本体 logo 资源）。
/// 这是「文件识别」层——仓库/已装列表里每个包都用它，不逐站
/// 画图；站点出列图标是另一回事（包内 icon 段 → 登记行
/// extra['iconPath']，有才用、没有走现行默认）。
class ApkPluginFileMark extends StatelessWidget {
  const ApkPluginFileMark({super.key});

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.asset(
        'assets/images/app_logo.webp',
        width: 36,
        height: 36,
        fit: BoxFit.cover,
        errorBuilder: (_, _, _) => const SizedBox(
          width: 36,
          height: 36,
          child: Icon(Icons.extension, color: moyiMutedOnDark, size: 28),
        ),
      ),
    );
  }
}

/// 站点插件包卸载确认框（仓库区与已装列表共用）。
Future<bool> confirmUninstallApkPluginPackage(
  BuildContext context,
  String name,
) async {
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (confirmContext) => AlertDialog(
      key: const ValueKey('apk-plugin-uninstall-confirm'),
      backgroundColor: moyiSheetFill,
      title: const Text(
        '卸载站点插件包',
        style: TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: Colors.white,
        ),
      ),
      content: Text(
        '确定卸载「$name」吗？卸载后该站从站点列表移除，包的本地文件一并清除。',
        style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
      ),
      actions: [
        TextButton(
          key: const ValueKey('apk-plugin-uninstall-cancel'),
          onPressed: () => Navigator.pop(confirmContext, false),
          child: const Text('取消'),
        ),
        TextButton(
          key: const ValueKey('apk-plugin-uninstall-ok'),
          onPressed: () => Navigator.pop(confirmContext, true),
          child: const Text('卸载', style: TextStyle(color: Colors.redAccent)),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// 本地文件兜底安装：选文件 → 走统一安装向导（同一条安装链，
/// 内含内容嗅探分流：.exe/.apk 插件包走装载器，.py/.js/.json
/// 源文件走站源登记，.m3u 走直播订阅，2026-12-02 扩围）。
/// 成功/失败都给中文提示；idj 区段有个别转交失败时如实带出。
Future<void> installApkPluginFromLocalFile(
  BuildContext context, {
  required VoidCallback onChanged,
}) async {
  XFile? picked;
  try {
    picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: '站点插件包/源文件',
          extensions: ['exe', 'apk', 'py', 'js', 'json', 'm3u', 'm3u8', 'zip'],
        ),
      ],
    );
  } catch (error) {
    debugPrint('选插件包文件失败：$error');
    _showSnack(context, '打开文件选择失败，请稍后重试');
    return;
  }
  if (picked == null || !context.mounted) return;
  File file;
  if (picked.path.isNotEmpty) {
    file = File(picked.path);
  } else {
    final tempDir = await Directory.systemTemp.createTemp('apk_plugin_pick');
    file = File('${tempDir.path}/${picked.name}');
    await file.writeAsBytes(await picked.readAsBytes(), flush: true);
  }
  // 本地选文件也是手动触发：走统一安装向导（同一条安装链）。
  final results = await showApkInstallWizard(context, [file]);
  if (!context.mounted) return;
  if (results.isNotEmpty && results.first.ok) onChanged();
}

/// 安装结果的人话汇总：本体站数 + idj 区段逐个成败（分开记账）。
String apkPluginInstallSummary(ApkPluginInstall install) {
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

String _formatApkPluginSize(int bytes) {
  if (bytes <= 0) return '';
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
}

/// 仓库区段：拉索引 → 先静默对账已装包的新版 → 三排网格列
/// 可见条目（卡面：图标/包名/状态一行）→ 点卡下载校验安装。
/// 卸载过的包按记录隐藏（见 visibleApkRepoEntries）。已装
/// 条目长按可卸载。
class ApkPluginRepoSection extends StatefulWidget {
  const ApkPluginRepoSection({
    super.key,
    this.repo,
    this.dsInstaller,
    this.resourceStore,
    required this.onChanged,
  });

  /// 仓库客户端注入缝：不传用内置仓库地址的缺省实例。
  final ApkPluginRepo? repo;

  /// DS 独立应用安装器注入缝：不传用缺省单例（测试注入假
  /// 下载/假安装桥，不真联网、不真调安装器）。
  final DsAppInstaller? dsInstaller;

  /// DS 游戏资源包装卸注入缝：不传用缺省单例（测试注入假
  /// 下载与临时落盘根，不真联网、不碰公共目录）。
  final DsResourcePackStore? resourceStore;

  /// 装/卸变化后通知插件管理区段刷新已装列表。
  final VoidCallback onChanged;

  @override
  State<ApkPluginRepoSection> createState() => _ApkPluginRepoSectionState();
}

class _ApkPluginRepoSectionState extends State<ApkPluginRepoSection> {
  ApkPluginRepo get _repo => widget.repo ?? ApkPluginRepo();
  ApkPluginStations get _stations => ApkPluginStations.instance;
  DsResourcePackStore get _resourceStore =>
      widget.resourceStore ?? DsResourcePackStore.instance;

  ApkRepoIndex? _index;
  List<ApkPluginAccount> _accounts = const [];
  Map<String, String> _uninstalled = const {};
  String? _error;
  bool _loading = true;
  final Set<String> _busy = {};

  /// DS 独立应用点装中的条目 id（与站点包的 _busy 分开记：
  /// 两条链互不阻塞）。
  final Set<String> _dsBusy = {};

  /// 本会话已调起过系统安装器的 DS 应用 id：卡面状态显
  /// 「已打开安装器」——只是会话回显，不冒充系统侧已装状态
  /// （装没装由系统安装器与用户决定，凡人不建账）。
  final Set<String> _dsLaunched = {};

  /// DS 游戏资源包点装中的条目 id 与已装账目（资源包有自家
  /// 账，与站点包账目两本，见 DsResourcePackStore）。
  final Set<String> _dsPackBusy = {};
  Map<String, DsResourcePackRecord> _dsPackRecords = const {};

  /// 当前导入库自报的 library_version（数据库条目卡面的
  /// 「已导入」判定：与条目 version 对上才算已导入）。
  String _dbLibraryVersion = '';

  ImportJobPhase? _lastJobPhase;

  /// 核心条目（索引 cores 段）的槽位状态与点装忙碌集：状态读
  /// CoreLibraryManager 的登记（与设置页「核心库」同账），点装走
  /// CoreMarketInstaller 的现行导入链。
  CoreLibraryState _coreState = const CoreLibraryState();
  final Set<String> _coreBusy = {};

  /// 静默装新版进行时的行内阶段文案（不弹窗、不用「更新」字样：
  /// 只显当前阶段，如「潮流AV：解包落盘」），装完即清。
  String? _autoPhaseText;

  @override
  void initState() {
    super.initState();
    ImportJobService.instance.state.addListener(_onImportJobState);
    unawaited(_load());
  }

  @override
  void dispose() {
    ImportJobService.instance.state.removeListener(_onImportJobState);
    super.dispose();
  }

  /// 导入任务状态订阅：数据库条目卡面要实时显「导入中…」，
  /// 任务落终局后重拉一次区段（「已导入」随之刷新）。
  void _onImportJobState() {
    if (!mounted) return;
    final phase = ImportJobService.instance.state.value.phase;
    final wasRunning = _lastJobPhase == ImportJobPhase.running;
    _lastJobPhase = phase;
    setState(() {});
    if (wasRunning &&
        (phase == ImportJobPhase.succeeded ||
            phase == ImportJobPhase.failed)) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    try {
      var index = await _repo.fetchIndex();
      // 静默对账：已装包有更高版本就装上新版，装完重拉一次索引
      // 与账目（失败留旧索引，不拦列表）。不弹窗；用户正停在本面
      // 时只在区段里显一行当前阶段文案。
      final updated = await _repo.autoUpdateInstalled(
        index,
        onProgress: (pluginId, progress) {
          if (!mounted) return;
          final entry = index.byPluginId(pluginId);
          setState(() {
            _autoPhaseText =
                '${entry?.name ?? ''}：${progress.label}';
          });
        },
      );
      if (mounted) setState(() => _autoPhaseText = null);
      if (updated.isNotEmpty) {
        widget.onChanged();
        try {
          index = await _repo.fetchIndex();
        } catch (_) {}
      }
      final accounts = await _stations.listInstalled();
      final uninstalled = await _stations.readUninstalledVersions();
      final packRecords = await _resourceStore.listInstalled();
      final activation = await ActressDbSource.instance.loadActivation();
      // 核心槽位状态顺带刷新（读登记文件，失败不拦仓库列表）。
      try {
        await CoreLibraryManager.instance.refreshState();
        _coreState = CoreLibraryManager.instance.currentState;
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _index = index;
        _accounts = accounts;
        _uninstalled = uninstalled;
        _dsPackRecords = {
          for (final record in packRecords) record.id: record,
        };
        _dbLibraryVersion = activation?.libraryVersion ?? '';
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is FormatException
            ? error.message
            : '仓库加载失败，请稍后重试';
        _loading = false;
      });
      debugPrint('站点插件仓库加载失败：$error');
    }
  }

  ApkPluginAccount? _accountOf(String pluginId) {
    for (final account in _accounts) {
      if (account.pluginId == pluginId) return account;
    }
    return null;
  }

  /// 数据库条目点装：不走向导——发起后台下载导入任务（已
  /// 在跑时不重复发起）并打开进度窗；窗可最小化、任务与窗
  /// 解耦，导完卡面经任务状态订阅自动刷新成「已导入」。
  Future<void> _installDbEntry(ApkRepoEntry entry) async {
    if (!ImportJobService.instance.isRunning) {
      unawaited(ActressDbMarketImport.start(entry: entry));
    }
    if (!mounted) return;
    await showDbMarketImportWindow(context);
    if (!mounted) return;
    await _load();
  }

  Future<void> _installEntry(ApkRepoEntry entry) async {
    if (entry.pluginId == ActressDbPackage.packageId) {
      await _installDbEntry(entry);
      return;
    }
    if (_busy.contains(entry.pluginId)) return;
    setState(() => _busy.add(entry.pluginId));
    // 仓库点装：先下载到临时文件（验哈希），再走统一安装向导
    // （向导内部仍是 installFromFile 同一条链）。
    File tempFile;
    try {
      tempFile = await _repo.downloadToTempFile(entry);
    } catch (error) {
      debugPrint('仓库站点插件包下载失败（${entry.pluginId}）：$error');
      if (!mounted) return;
      setState(() => _busy.remove(entry.pluginId));
      _showSnack(
        context,
        error is FormatException ? error.message : '下载失败，请稍后重试',
      );
      return;
    }
    if (!mounted) return;
    setState(() => _busy.remove(entry.pluginId));
    final results = await showApkInstallWizard(context, [tempFile]);
    final tempDir = tempFile.parent;
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
    if (!mounted) return;
    if (results.isNotEmpty && results.first.ok) {
      widget.onChanged();
      await _load();
    }
  }

  /// DS 独立应用点装：下载 → md5 校验 → 调系统安装器，全程
  /// 在卡上显忙态；桥侧回错（含 install_permission 已跳设置
  /// 页授权）原样中文提示，不走站点包安装向导。
  Future<void> _installDsApp(DsMarketEntry entry) async {
    if (_dsBusy.contains(entry.id)) return;
    setState(() => _dsBusy.add(entry.id));
    try {
      final installer = widget.dsInstaller ?? DsAppInstaller.instance;
      final failure = await installer.downloadAndLaunchInstall(entry);
      if (!mounted) return;
      if (failure == null) {
        setState(() => _dsLaunched.add(entry.id));
        _showSnack(context, '已打开系统安装器，请按提示完成「${entry.name}」的安装');
      } else {
        _showSnack(context, failure.message);
      }
    } catch (error) {
      debugPrint('DS 独立应用点装失败（${entry.id}）：$error');
      if (!mounted) return;
      _showSnack(
        context,
        error is FormatException ? error.message : '下载失败，请稍后重试',
      );
    } finally {
      if (mounted) setState(() => _dsBusy.remove(entry.id));
    }
  }

  /// DS 游戏资源包点装：下载→md5 校验→解压落盘→记账（全程
  /// 在 DsResourcePackStore 里），装完卡面显已装态并通知
  /// 管理面刷新；失败原样给中文原因。
  Future<void> _installResourcePack(DsMarketEntry entry) async {
    if (_dsPackBusy.contains(entry.id)) return;
    setState(() => _dsPackBusy.add(entry.id));
    try {
      final record = await _resourceStore.install(entry);
      if (!mounted) return;
      setState(() {
        _dsPackRecords = {..._dsPackRecords, entry.id: record};
      });
      widget.onChanged();
      _showSnack(
        context,
        '「${entry.name}」已装入（${record.fileCount} 个文件）',
      );
    } catch (error) {
      if (!mounted) return;
      _showSnack(
        context,
        error is FormatException ? error.message : '资源包安装失败，请稍后重试',
      );
    } finally {
      if (mounted) {
        setState(() => _dsPackBusy.remove(entry.id));
      }
    }
  }

  /// DS 游戏资源包卸载确认＋执行（市场卡长按触发；管理面行
  /// 钮走同一 store 卸载、确认在管理面）。
  Future<void> _uninstallResourcePack(DsMarketEntry entry) async {
    final record = _dsPackRecords[entry.id];
    if (record == null || _dsPackBusy.contains(entry.id)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('卸载「${entry.name}」？'),
        content: const Text('会删掉已解压到 MYTV/game 的游戏文件。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('卸载'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _dsPackBusy.add(entry.id));
    try {
      await _resourceStore.uninstall(entry.id);
      if (!mounted) return;
      setState(() {
        _dsPackRecords = {..._dsPackRecords}..remove(entry.id);
      });
      widget.onChanged();
      _showSnack(context, '「${entry.name}」已卸载');
    } catch (_) {
      if (mounted) _showSnack(context, '卸载失败，请稍后重试');
    } finally {
      if (mounted) {
        setState(() => _dsPackBusy.remove(entry.id));
      }
    }
  }

  Future<void> _uninstallAccount(ApkPluginAccount account) async {
    final confirmed = await confirmUninstallApkPluginPackage(
      context,
      account.name,
    );
    if (!confirmed || !mounted) return;
    try {
      await _stations.uninstall(account.pluginId);
    } catch (error) {
      debugPrint('卸载站点插件包失败（${account.pluginId}）：$error');
      _showSnack(context, '卸载失败，请稍后重试');
      return;
    }
    widget.onChanged();
    await _load();
    _showSnack(context, '已卸载「${account.name}」');
  }

  @override
  Widget build(BuildContext context) {
    final index = _index;
    final visible = index == null
        ? const <ApkRepoEntry>[]
        : visibleApkRepoEntries(
            index.entries,
            uninstalledVersions: _uninstalled,
          );
    final dsVisible = index == null
        ? const <DsMarketEntry>[]
        : visibleDsMarketEntries(index.dsEntries);
    final siteEntries = [
      for (final entry in visible)
        if (entry.pluginId != ActressDbPackage.packageId) entry,
    ];
    final dbEntries = [
      for (final entry in visible)
        if (entry.pluginId == ActressDbPackage.packageId) entry,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Expanded(
              child: Text(
                '站点插件仓库',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
            IconButton(
              key: const ValueKey('apk-repo-refresh'),
              icon: const Icon(Icons.refresh, color: moyiMutedOnDark, size: 20),
              tooltip: '重新加载仓库',
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
              onPressed: _loading ? null : () => unawaited(_load()),
            ),
          ],
        ),
        if (_loading && index == null)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '正在加载仓库…',
              style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
            ),
          ),
        if (_autoPhaseText != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Text(
              _autoPhaseText!,
              key: const ValueKey('apk-repo-auto-phase'),
              style: const TextStyle(fontSize: 12, color: moyiMutedOnDark),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _error!,
              style: const TextStyle(fontSize: 13, color: Colors.redAccent),
            ),
          ),
        if (index != null &&
            visible.isEmpty &&
            dsVisible.isEmpty &&
            visibleCoreRepoEntries(index.cores).isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '仓库里暂时没有可装的站点包',
              style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
            ),
          ),
        if (visible.isNotEmpty) ...[
          // 类目分开：站点包归站点包，数据库包单独成组、单独
          // 一条下载导入路（见 _installDbEntry）。
          if (siteEntries.isNotEmpty) _repoEntryGrid(siteEntries),
          if (dbEntries.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.only(top: 16, bottom: 0),
              child: Text(
                '数据库',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
            ),
            _repoEntryGrid(dbEntries),
          ],
        ],
        if (dsVisible.isNotEmpty) ...[
          const Padding(
            padding: EdgeInsets.only(top: 16, bottom: 2),
            child: Text(
              'DS 应用',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: Colors.white,
              ),
            ),
          ),
          const Text(
            '绿点是凡人能用的（独立应用点装后跳系统安装器），红点不能用、点开看原因。',
            style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
          ),
          _dsAppGrid(dsVisible),
        ],
        ..._coreEntriesBlock(index),
      ],
    );
  }

  /// 核心条目区（索引 cores 段）：与站点包同面露出，但核心不是站点
  /// 包——整行卡：名＋状态一行，点卡走核心点装链。没有与本机平台
  /// 匹配的条目时整区不出现（旧壳无此段代码，天然不可见）。
  List<Widget> _coreEntriesBlock(ApkRepoIndex? index) {
    if (index == null) return const [];
    final cores = visibleCoreRepoEntries(index.cores);
    if (cores.isEmpty) return const [];
    return [
      const Padding(
        padding: EdgeInsets.only(top: 16, bottom: 4),
        child: Text(
          '核心库',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
      ),
      const Padding(
        padding: EdgeInsets.only(bottom: 4),
        child: Text(
          '导入核心替换内置核心，校验通过后重启生效；与当前 App 接口不兼容的核心会被拒绝。',
          style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
        ),
      ),
      for (final entry in cores) _coreEntryRow(entry),
    ];
  }

  Widget _coreEntryRow(CoreRepoEntry entry) {
    final busy = _coreBusy.contains(entry.id);
    final String status;
    if (busy) {
      status = '安装中…';
    } else if (_coreState.pendingRestart &&
        _coreState.source == CoreLibrarySource.imported) {
      status = '已导入 · 待重启生效';
    } else if (_coreState.activeSource == CoreLibrarySource.imported) {
      status = '导入核心生效中';
    } else {
      final size = _formatApkPluginSize(entry.size);
      status = size.isEmpty ? 'v${entry.version}' : 'v${entry.version} · $size';
    }
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: InkWell(
        key: ValueKey('core-repo-row-${entry.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: busy ? null : () => unawaited(_installCoreEntry(entry)),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: moyiDarkCardBorder),
            color: moyiDarkCardFill,
          ),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              const Icon(Icons.memory, color: Colors.white, size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13, color: Colors.white),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        color: moyiMutedOnDark,
                      ),
                    ),
                  ],
                ),
              ),
              if (busy)
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// 核心点装：下载 → 前置校验（FRB 哈希、sha256）→ 现行导入链 →
  /// 生效方式二选一（与设置页「核心库」同口径）。核心不走站点包的
  /// 安装向导，也不进静默自动对账。
  Future<void> _installCoreEntry(CoreRepoEntry entry) async {
    if (_coreBusy.contains(entry.id)) return;
    setState(() => _coreBusy.add(entry.id));
    try {
      await CoreMarketInstaller().install(entry);
    } on CoreLibraryImportException catch (error) {
      if (!mounted) return;
      setState(() => _coreBusy.remove(entry.id));
      _showSnack(context, error.message);
      return;
    } catch (error) {
      if (!mounted) return;
      setState(() => _coreBusy.remove(entry.id));
      _showSnack(
        context,
        error is FormatException ? error.message : '核心安装失败，请稍后重试',
      );
      return;
    }
    if (!mounted) return;
    setState(() => _coreBusy.remove(entry.id));
    try {
      await CoreLibraryManager.instance.refreshState();
      if (mounted) {
        setState(() => _coreState = CoreLibraryManager.instance.currentState);
      }
    } catch (_) {}
    if (!mounted) return;
    final restart = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('核心已验证并导入'),
        content: const Text('请选择导入核心何时生效。当前运行中的核心不会被替换。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('下次打开时生效'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('立即重启生效'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (restart == true) {
      final restarted = await CoreLibraryManager.instance.restartNow();
      if (!restarted && mounted) {
        _showSnack(context, '当前平台无法安全自动重启，导入核心将在下次打开时生效');
      }
    } else {
      _showSnack(context, '已保存导入核心，下次打开 App 时生效');
    }
  }

  /// 仓库条目三排网格（用户 2026-12-01 18:07 截图点名改网格）：
  /// 一行三卡（宽屏 4 列，与本页已装网格同口径），卡面照三排
  /// 定版——上图（包图标）下名、状态收成卡内小字一行。区段本体
  /// 在「我的」页的滚动列里，网格 shrinkWrap 不自滚。
  Widget _repoEntryGrid(List<ApkRepoEntry> entries) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final columns = width >= 500 ? 4 : 3;
          const spacing = 8.0;
          final tileWidth = (width - spacing * (columns - 1)) / columns;
          // 卡高 = 图带（16:9）＋ 名（两行）＋ 状态一行 ＋ 内边距。
          final extent = tileWidth * 9 / 16 + 70;
          return GridView.builder(
            key: const ValueKey('apk-repo-grid'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 10,
              crossAxisSpacing: spacing,
              mainAxisExtent: extent,
            ),
            itemCount: entries.length,
            itemBuilder: (context, index) => _repoEntryCard(entries[index]),
          );
        },
      ),
    );
  }

  Widget _repoEntryCard(ApkRepoEntry entry) {
    final isDb = entry.pluginId == ActressDbPackage.packageId;
    final account = isDb ? null : _accountOf(entry.pluginId);
    // 数据库条目没有插件账目：「已导入」看导入库激活记录里
    // 库自报的版本与条目 version 对没对上；导入任务在跑时
    // 卡面显「导入中…」、点卡是打开进度窗续看。
    final dbImported = isDb &&
        entry.version.isNotEmpty &&
        _dbLibraryVersion == entry.version;
    final dbJobRunning = isDb && ImportJobService.instance.isRunning;
    final installed = isDb
        ? dbImported
        : account != null &&
              IdjPluginManifest.compareVersions(
                    account.version,
                    entry.version,
                  ) >=
                  0;
    final busy = _busy.contains(entry.pluginId) || dbJobRunning;
    // 兼容标记（2026-12-03 20:47 定版）：能装的绿点；鸿蒙
    // 专用包（模块包/海阔包）红点——可见、点开只给中文原因，
    // 不出安装动作。
    final supported = apkRepoEntrySupportedInFanren(entry);
    // 状态小字一行：已装显「已安装」；未装显版本·大小；下载中
    // 显「安装中…」；不支持显「不支持」。原单列行的「站数」
    // 不进卡面（别把一整行信息硬塞进卡，任务口径）。
    final String status;
    if (!supported) {
      status = '不支持';
    } else if (busy) {
      status = isDb ? '导入中…' : '安装中…';
    } else if (installed) {
      status = isDb ? '已导入' : '已安装';
    } else {
      final size = _formatApkPluginSize(entry.size);
      status = size.isEmpty ? 'v${entry.version}' : 'v${entry.version} · $size';
    }
    final card = Container(
      key: ValueKey('apk-repo-row-${entry.pluginId}'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: moyiDarkCardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              color: moyiDarkCardFill,
              alignment: Alignment.center,
              child: const ApkPluginFileMark(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    _CompatDot(usable: supported),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: moyiMutedOnDark,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
    // 行为与原单列行一致，只是承载手势换到整卡：未装点卡安装
    // （原行尾「安装」钮的同一条 _installEntry 链）；有账目时长
    // 按卸载（与已装列表同一确认框）。两手势可并存：装了旧版
    // 时点按装新版、长按也能卸。红点条目点卡只出原因。数据
    // 库条目例外：点卡走下载导入路，导入中点卡打开进度窗，
    // 没有插件账目故无长按卸载（删库走女优库管理页原有入口）。
    return GestureDetector(
      key: !supported
          ? ValueKey('apk-repo-blocked-${entry.pluginId}')
          : installed && !dbJobRunning
          ? null
          : ValueKey('apk-repo-install-${entry.pluginId}'),
      onTap: !supported
          ? () => _showSnack(context, fanrenBlockReasonOf(entry))
          : isDb
          ? dbJobRunning
                ? () => unawaited(showDbMarketImportWindow(context))
                : dbImported
                ? null
                : () => unawaited(_installEntry(entry))
          : installed || busy
          ? null
          : () => unawaited(_installEntry(entry)),
      onLongPress: account == null
          ? null
          : () => unawaited(_uninstallAccount(account)),
      child: card,
    );
  }

  /// DS 应用网格：与站点包网格同几何同卡形，卡面状态行带
  /// 红绿点。绿点点卡走点装（下载→校验→系统安装器）；红点
  /// 点卡只出中文原因、不出安装动作。
  Widget _dsAppGrid(List<DsMarketEntry> entries) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          final columns = width >= 500 ? 4 : 3;
          const spacing = 8.0;
          final tileWidth = (width - spacing * (columns - 1)) / columns;
          final extent = tileWidth * 9 / 16 + 70;
          return GridView.builder(
            key: const ValueKey('ds-app-grid'),
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: columns,
              mainAxisSpacing: 10,
              crossAxisSpacing: spacing,
              mainAxisExtent: extent,
            ),
            itemCount: entries.length,
            itemBuilder: (context, index) => _dsAppCard(entries[index]),
          );
        },
      ),
    );
  }

  Widget _dsAppCard(DsMarketEntry entry) {
    // 三路分流：红点（只出原因）／独立应用（系统安装器）／
    // 游戏资源包（解压落盘＋自家账，长按卸载）。
    final packRecord = entry.isGamePack ? _dsPackRecords[entry.id] : null;
    final busy = entry.isGamePack
        ? _dsPackBusy.contains(entry.id)
        : _dsBusy.contains(entry.id);
    final launched = _dsLaunched.contains(entry.id);
    final String status;
    if (!entry.usable) {
      status = '不支持';
    } else if (busy) {
      status = '安装中…';
    } else if (packRecord != null) {
      status = '已安装 · ${packRecord.fileCount} 个文件';
    } else if (!entry.isGamePack && launched) {
      status = '已打开安装器';
    } else {
      final size = _formatApkPluginSize(entry.size);
      status = size.isEmpty
          ? 'v${entry.version}'
          : 'v${entry.version} · $size';
    }
    final card = Container(
      key: ValueKey('ds-app-row-${entry.id}'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: moyiDarkCardBorder),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: Container(
              color: moyiDarkCardFill,
              alignment: Alignment.center,
              child: const ApkPluginFileMark(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Colors.white,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  children: [
                    _CompatDot(usable: entry.usable),
                    const SizedBox(width: 5),
                    Expanded(
                      child: Text(
                        status,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12,
                          color: moyiMutedOnDark,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return GestureDetector(
      key: !entry.usable
          ? ValueKey('ds-app-blocked-${entry.id}')
          : ValueKey('ds-app-install-${entry.id}'),
      onTap: busy
          ? null
          : !entry.usable
          ? () => _showSnack(context, entry.blockReason)
          : entry.isGamePack
          ? packRecord != null
                ? () => _showSnack(context, '「${entry.name}」已安装，长按可卸载')
                : () => unawaited(_installResourcePack(entry))
          : () => unawaited(_installDsApp(entry)),
      onLongPress: entry.isGamePack && packRecord != null && !busy
          ? () => unawaited(_uninstallResourcePack(entry))
          : null,
      child: card,
    );
  }
}

/// 兼容标记点（用户 2026-12-03 20:47 定版）：绿点＝本 App
/// 能用、红点＝不能用（点开给中文原因）。
class _CompatDot extends StatelessWidget {
  const _CompatDot({required this.usable});

  final bool usable;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 7,
      height: 7,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: usable ? const Color(0xFF66BB6A) : const Color(0xFFEF5350),
      ),
    );
  }
}

/// 已装站点插件包列表：名/包 id/版本/站数 + 行尾卸载按钮，
/// 整行长按同样卸载。数据由插件管理区段从装载器账目刷新。
class ApkPluginInstalledList extends StatelessWidget {
  const ApkPluginInstalledList({
    super.key,
    required this.accounts,
    required this.onUninstall,
  });

  final List<ApkPluginAccount> accounts;
  final Future<void> Function(ApkPluginAccount account) onUninstall;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final account in accounts)
          GestureDetector(
            onLongPress: () => unawaited(onUninstall(account)),
            child: Container(
              key: ValueKey('apk-installed-row-${account.pluginId}'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: moyiDarkCardBorder),
              ),
              child: Row(
                children: [
                  const ApkPluginFileMark(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          account.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'v${account.version} · ${account.stationCount} 个站 · ${account.pluginId}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: moyiMutedOnDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('apk-installed-uninstall-${account.pluginId}'),
                    icon: const Icon(
                      Icons.delete_outline,
                      color: moyiMutedOnDark,
                      size: 20,
                    ),
                    tooltip: '卸载站点插件包',
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: () => unawaited(onUninstall(account)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// 已装 DS 游戏资源包列表（「我的」插件管理面）：名/版本/
/// 文件数 + 行尾卸载按钮，整行长按同样卸载。与站点包列表
/// 同形，账目是资源包自家的一本（DsResourcePackStore）。
class DsResourcePackInstalledList extends StatelessWidget {
  const DsResourcePackInstalledList({
    super.key,
    required this.records,
    required this.onUninstall,
  });

  final List<DsResourcePackRecord> records;
  final Future<void> Function(DsResourcePackRecord record) onUninstall;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final record in records)
          GestureDetector(
            onLongPress: () => unawaited(onUninstall(record)),
            child: Container(
              key: ValueKey('ds-pack-row-${record.id}'),
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: moyiDarkCardBorder),
              ),
              child: Row(
                children: [
                  const ApkPluginFileMark(),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          record.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            color: Colors.white,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'v${record.version} · ${record.fileCount} 个文件 · '
                          '${_formatApkPluginSize(record.totalBytes)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12,
                            color: moyiMutedOnDark,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    key: ValueKey('ds-pack-uninstall-${record.id}'),
                    icon: const Icon(
                      Icons.delete_outline,
                      color: moyiMutedOnDark,
                      size: 20,
                    ),
                    tooltip: '卸载资源包',
                    constraints: const BoxConstraints(
                      minWidth: 32,
                      minHeight: 32,
                    ),
                    padding: EdgeInsets.zero,
                    onPressed: () => unawaited(onUninstall(record)),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
