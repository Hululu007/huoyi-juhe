import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;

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
import '../services/module_install.dart';
import '../services/ds_app_installer.dart';
import '../services/ds_resource_packs.dart';
import '../services/plugin_market_store.dart';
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

  /// 统一市场 store（2026-12-04 重写）：索引缓存与安装分发
  /// 走它，注入缝与本区段原有口径一致（测试注入假 repo/假
  /// 安装桥时 store 用同一批注入件，不另起第二套）。
  PluginMarketStore get _store => PluginMarketStore(
    repo: _repo,
    dsInstaller: widget.dsInstaller,
    resourceStore: widget.resourceStore,
  );

  /// 市场呈现态（模板 PluginMarketSection 同款）：分类、搜索
  /// 词、分页游标。
  String _category = '全部插件';
  String _keyword = '';
  int _pageSize = 24;
  static const int _pageStep = 24;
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

  /// 模块包已装账（模块条目卡面的「已安装」判定与长按
  /// 卸载入口都读它，账本在 FxpModuleInstaller）。
  Map<String, FxpModuleRecord> _moduleRecords = const {};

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

  Future<void> _load({bool refresh = false}) async {
    try {
      // 索引走统一市场 store（缓存优先、失败回退缓存，模板
      // 同款）；静默对账仍走 repo（口径不变，见下）。
      var index = await _store.loadIndex(refresh: refresh);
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
          index = await _store.loadIndex(refresh: true);
        } catch (_) {}
      }
      final accounts = await _stations.listInstalled();
      final uninstalled = await _stations.readUninstalledVersions();
      final packRecords = await _resourceStore.listInstalled();
      // 模块账顺带刷新（读已装账，失败不拦仓库列表）。
      var moduleRecords = _moduleRecords;
      try {
        moduleRecords = await FxpModuleInstaller.ledger();
      } catch (_) {}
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
        _moduleRecords = moduleRecords;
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

  /// 数据库条目点装：不走向导、不落通用安装路——直接调
  /// 起同一台后台导入引擎（与演员库数据库管理页共用
  /// [ImportJobService]：下载→验包→抽库→统一导入分发→
  /// 回读验收）。点完只报「已转后台导入」，进度在数据库
  /// 管理页实时可见（进度窗经提示条的「看进度」打开），
  /// 导完演员库直接用新库、免重启免再点。已有导入在跑时
  /// 不重复发起，给中文互斥提示。
  Future<void> _installDbEntry(ApkRepoEntry entry) async {
    if (ImportJobService.instance.isRunning) {
      _showDbImportSnack('数据库正在导入中，等它导完再装（进度在演员库「数据库管理」页看）');
      return;
    }
    unawaited(ActressDbMarketImport.start(entry: entry));
    if (!mounted) return;
    // 任务机的互斥判定是同步前缀：发起调用返回时状态已
    // 落位，接没接直接看状态，不等任务终局。
    if (ImportJobService.instance.isRunning) {
      _showDbImportSnack(
        '已转后台导入：在演员库「数据库管理」页能看实时进度，导完直接能用，不用重启',
      );
    } else {
      _showDbImportSnack('数据库正在导入中，等它导完再装（进度在演员库「数据库管理」页看）');
    }
    await _load();
  }

  /// 数据库导入提示条：带「看进度」动作打开导入进度窗
  /// （窗与任务解耦，关窗导入照跑）。
  void _showDbImportSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: '看进度',
          onPressed: () {
            if (mounted) unawaited(showDbMarketImportWindow(context));
          },
        ),
      ),
    );
  }

  /// 统一条目点装（2026-12-04 市场按鸿蒙番茄原装写法重写）：
  /// 分发走 PluginMarketStore（把关先拒 → 下载 → 校验 → 按
  /// 形态落消费端），进度走 XP 风格进度窗（分段绿条，模板
  /// 同款）。数据库条目仍走它自己的导入任务＋进度窗（见
  /// _installDbEntry），核心仍走带重启确认的点装链，DS 独立
  /// 应用/资源包仍走各自现行链——本方法只接站点包与索引
  /// 数据包这一路。
  Future<void> _installEntry(ApkRepoEntry entry) async {
    if (entry.pluginId == ActressDbPackage.packageId) {
      await _installDbEntry(entry);
      return;
    }
    if (_busy.contains(entry.pluginId)) return;
    setState(() => _busy.add(entry.pluginId));
    final marketEntry = MarketEntry(
      key: 'pkg:${entry.pluginId}',
      name: entry.name,
      version: entry.version,
      categoryLabel: entry.category.isNotEmpty ? entry.category : '站点包',
      route: MarketEntryRoute.stationPackage,
      usable: true,
      size: entry.size,
      stations: entry.stations,
      repoEntry: entry,
    );
    final outcome = await _runMarketInstallWithProgress(
      marketEntry,
      title: '正在安装 ${entry.name}',
    );
    if (!mounted) return;
    setState(() => _busy.remove(entry.pluginId));
    if (outcome.ok) {
      widget.onChanged();
      await _load();
    }
    if (!mounted) return;
    _showSnack(context, outcome.message);
  }

  /// XP 进度窗里跑一次 store 安装（模板 PluginMarketSection
  /// 的 _install 同形态）：窗只画进度，业务在 store；完成让
  /// 进度走完再收窗，免得一闪而过看不清。
  Future<MarketInstallOutcome> _runMarketInstallWithProgress(
    MarketEntry entry, {
    required String title,
  }) async {
    final progress = ValueNotifier<double>(0);
    final label = ValueNotifier<String>('准备安装…');
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _MarketXpProgressDialog(
          title: title,
          progress: progress,
          label: label,
        ),
      ).then((_) => dialogOpen = false),
    );
    MarketInstallOutcome outcome;
    try {
      outcome = await _store.install(
        entry,
        onProgress: (value, text) {
          progress.value = value;
          label.value = text;
        },
      );
    } catch (error) {
      outcome = MarketInstallOutcome(ok: false, message: '装不上：$error');
    }
    progress.value = 1;
    label.value = outcome.ok ? '安装完成' : outcome.message;
    await Future<void>.delayed(const Duration(milliseconds: 650));
    if (dialogOpen && mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    progress.dispose();
    label.dispose();
    return outcome;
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

  /// 已装判定（统一口径）：站点包看装载器账、数据库看导入
  /// 库激活记录、DS 资源包看资源店账、DS 应用看本会话调起
  /// 记录、核心看核心槽状态。
  bool _isEntryInstalled(MarketEntry entry) {
    switch (entry.route) {
      case MarketEntryRoute.dbPackage:
        return entry.version.isNotEmpty &&
            _dbLibraryVersion == entry.version;
      case MarketEntryRoute.dsPack:
        return _dsPackRecords.containsKey(entry.dsEntry!.id);
      case MarketEntryRoute.dsApp:
        return _dsLaunched.contains(entry.dsEntry!.id);
      case MarketEntryRoute.core:
        return _coreState.activeSource == CoreLibrarySource.imported ||
            (_coreState.pendingRestart &&
                _coreState.source == CoreLibrarySource.imported);
      case MarketEntryRoute.stationPackage:
        final account = _accountOf(entry.repoEntry!.pluginId);
        return account != null &&
            IdjPluginManifest.compareVersions(
                  account.version,
                  entry.version,
                ) >=
                0;
      case MarketEntryRoute.modulePackage:
        final record = _moduleRecords[entry.repoEntry!.pluginId];
        return record != null &&
            IdjPluginManifest.compareVersions(
                  record.version,
                  entry.version,
                ) >=
                0;
      case MarketEntryRoute.blocked:
        return false;
    }
  }

  bool _isEntryBusy(MarketEntry entry) {
    if (entry.isDb && ImportJobService.instance.isRunning) return true;
    return switch (entry.route) {
      MarketEntryRoute.stationPackage ||
      MarketEntryRoute.modulePackage => _busy.contains(
        entry.repoEntry!.pluginId,
      ),
      MarketEntryRoute.dsApp => _dsBusy.contains(entry.dsEntry!.id),
      MarketEntryRoute.dsPack => _dsPackBusy.contains(entry.dsEntry!.id),
      MarketEntryRoute.core => _coreBusy.contains(entry.coreEntry!.id),
      _ => false,
    };
  }

  int get _installedCount {
    var count = _accounts.length + _dsPackRecords.length + _moduleRecords.length;
    final index = _index;
    if (index != null) {
      final dbEntry = index.byPluginId(ActressDbPackage.packageId);
      if (dbEntry != null &&
          dbEntry.version.isNotEmpty &&
          _dbLibraryVersion == dbEntry.version) {
        count++;
      }
    }
    return count;
  }

  List<MarketEntry> get _allMarketEntries {
    final index = _index;
    if (index == null) return const [];
    final hiddenFiltered = visibleApkRepoEntries(
      index.entries,
      uninstalledVersions: _uninstalled,
    );
    final visibleIds = {for (final e in hiddenFiltered) e.pluginId};
    final filteredIndex = ApkRepoIndex(
      name: index.name,
      entries: [
        for (final e in index.entries)
          if (visibleIds.contains(e.pluginId)) e,
      ],
      dsEntries: index.dsEntries,
      cores: index.cores,
    );
    return buildMarketEntries(filteredIndex, coreSkips: _store.coreSkips);
  }

  List<MarketEntry> get _visibleMarketEntries {
    final keyword = _keyword.trim().toLowerCase();
    return _allMarketEntries.where((entry) {
      if (_category != '全部插件' && entry.categoryLabel != _category) {
        return false;
      }
      if (keyword.isEmpty) return true;
      return entry.name.toLowerCase().contains(keyword) ||
          entry.key.toLowerCase().contains(keyword);
    }).toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final index = _index;
    final all = _allMarketEntries;
    final visible = _visibleMarketEntries;
    final categories = marketCategoriesOf(all);
    if (_category != '全部插件' && !categories.contains(_category)) {
      _category = '全部插件';
    }
    return Container(
      margin: const EdgeInsets.only(top: 4),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.045),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _marketHeader(),
          if (_keyword.isNotEmpty) _keywordRow(),
          if (_autoPhaseText != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
              child: Text(
                _autoPhaseText!,
                key: const ValueKey('apk-repo-auto-phase'),
                style: const TextStyle(fontSize: 12, color: moyiMutedOnDark),
              ),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 4, 14, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        fontSize: 13,
                        color: Colors.redAccent,
                      ),
                    ),
                  ),
                  TextButton(
                    key: const ValueKey('plugin-market-retry'),
                    onPressed: () => unawaited(_load(refresh: true)),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          if (_loading && index == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 26),
              child: Center(
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else ...[
            _categoryBar(categories),
            if (visible.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 22),
                child: Center(
                  child: Text(
                    '这个分类下没有插件',
                    style: TextStyle(color: Colors.white54, fontSize: 12),
                  ),
                ),
              )
            else
              _marketGrid(visible),
          ],
        ],
      ),
    );
  }

  Widget _marketHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 2),
      child: Row(
        children: [
          const Icon(Icons.extension_outlined, size: 18, color: Colors.white70),
          const SizedBox(width: 8),
          Expanded(
            child: Row(
              children: [
                const Flexible(
                  child: Text(
                    '插件市场',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '已装 $_installedCount',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11, color: Colors.white38),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('plugin-market-search'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            tooltip: '搜插件',
            onPressed: () => unawaited(_openSearch()),
            icon: const Icon(Icons.search, size: 18, color: Colors.white70),
          ),
          IconButton(
            key: const ValueKey('plugin-market-install-all'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            tooltip: '全部安装',
            onPressed: _loading ? null : () => unawaited(_installAll()),
            icon: const Icon(
              Icons.download_done,
              size: 18,
              color: Colors.white70,
            ),
          ),
          IconButton(
            key: const ValueKey('apk-repo-refresh'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            tooltip: '刷新市场',
            onPressed: _loading ? null : () => unawaited(_load(refresh: true)),
            icon: const Icon(Icons.refresh, size: 18, color: Colors.white70),
          ),
          IconButton(
            key: const ValueKey('plugin-market-add'),
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
            tooltip: '从链接装插件',
            onPressed: () => unawaited(_installFromLink()),
            icon: const Icon(Icons.add, size: 20, color: Colors.white70),
          ),
        ],
      ),
    );
  }

  Widget _keywordRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              '搜：$_keyword',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: Colors.white54),
            ),
          ),
          GestureDetector(
            onTap: () => setState(() {
              _keyword = '';
              _pageSize = _pageStep;
            }),
            child: const Icon(Icons.close, size: 14, color: Colors.white38),
          ),
        ],
      ),
    );
  }

  Future<void> _openSearch() async {
    final result = await _showMarketXpInput(
      title: '搜插件',
      hint: '输入插件名里的字',
      confirmText: '搜索',
      initial: _keyword,
    );
    if (!mounted || result == null) return;
    setState(() {
      _keyword = result.trim();
      _pageSize = _pageStep;
    });
  }

  /// 分类条：单行横向可滑（模板同款），分类从全部条目出
  /// （含不可装条目的分类，不从可装子集出）。
  Widget _categoryBar(List<String> categories) {
    return SizedBox(
      height: 32,
      child: ListView.separated(
        key: const ValueKey('plugin-market-category-bar'),
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        physics: const BouncingScrollPhysics(),
        itemCount: categories.length,
        separatorBuilder: (_, _) => const SizedBox(width: 6),
        itemBuilder: (_, index) {
          final name = categories[index];
          final selected = name == _category;
          return Center(
            child: GestureDetector(
              onTap: () => setState(() {
                _category = name;
                _pageSize = _pageStep;
              }),
              child: Container(
                height: 26,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 11),
                decoration: BoxDecoration(
                  color: selected
                      ? Colors.white.withValues(alpha: 0.16)
                      : Colors.white.withValues(alpha: 0.04),
                  borderRadius: BorderRadius.circular(13),
                  border: Border.all(
                    color: selected
                        ? Colors.white.withValues(alpha: 0.28)
                        : Colors.transparent,
                  ),
                ),
                child: Text(
                  name,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 12,
                    color: selected ? Colors.white : Colors.white60,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  /// 卡片网格（模板同款：Wrap 两列嵌外层滚动、首屏限量铺卡
  /// ＋显示更多）：一百多张卡一次全建出来进页就卡。
  Widget _marketGrid(List<MarketEntry> entries) {
    return LayoutBuilder(
      builder: (_, constraints) {
        const gap = 8.0;
        const padding = 24.0;
        final cardWidth = (constraints.maxWidth - padding - gap) / 2;
        final shown = entries.length > _pageSize
            ? entries.sublist(0, _pageSize)
            : entries;
        final rest = entries.length - shown.length;
        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final entry in shown)
                    SizedBox(
                      width: cardWidth,
                      height: cardWidth / 2.3,
                      child: _marketCard(entry),
                    ),
                ],
              ),
              if (rest > 0)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Center(
                    child: TextButton(
                      key: const ValueKey('plugin-market-more'),
                      onPressed: () => setState(() => _pageSize += _pageStep),
                      child: Text(
                        '显示更多（还有 $rest 个）',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.white70,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Key _cardKey(MarketEntry entry) {
    return switch (entry.route) {
      MarketEntryRoute.dsApp ||
      MarketEntryRoute.dsPack => ValueKey('ds-app-row-${entry.dsEntry!.id}'),
      MarketEntryRoute.core ||
      MarketEntryRoute.blocked when entry.coreEntry != null => ValueKey(
        'core-repo-row-${entry.coreEntry!.id}',
      ),
      _ => ValueKey('apk-repo-row-${entry.repoEntry?.pluginId ?? entry.key}'),
    };
  }

  Key? _installKey(MarketEntry entry) {
    if (!entry.usable) {
      return switch (entry.route) {
        MarketEntryRoute.dsApp || MarketEntryRoute.dsPack => ValueKey(
          'ds-app-blocked-${entry.dsEntry!.id}',
        ),
        _ => ValueKey(
          'apk-repo-blocked-${entry.repoEntry?.pluginId ?? entry.key}',
        ),
      };
    }
    return switch (entry.route) {
      MarketEntryRoute.dsApp || MarketEntryRoute.dsPack => ValueKey(
        'ds-app-install-${entry.dsEntry!.id}',
      ),
      MarketEntryRoute.stationPackage ||
      MarketEntryRoute.modulePackage ||
      MarketEntryRoute.dbPackage => ValueKey(
        'apk-repo-install-${entry.repoEntry!.pluginId}',
      ),
      _ => null,
    };
  }

  Widget _marketCard(MarketEntry entry) {
    final installed = _isEntryInstalled(entry);
    final busy = _isEntryBusy(entry);
    final supported = entry.usable;
    final String status;
    if (!supported) {
      status = '不支持';
    } else if (busy) {
      status = entry.isDb ? '导入中…' : '安装中…';
    } else if (installed) {
      status = entry.isDb
          ? '已导入'
          : entry.route == MarketEntryRoute.dsApp
          ? '已打开安装器'
          : entry.route == MarketEntryRoute.core
          ? (_coreState.pendingRestart ? '已导入 · 待重启生效' : '导入核心生效中')
          : '已安装';
    } else {
      final size = _formatApkPluginSize(entry.size);
      final base = entry.version.isEmpty ? '' : 'v${entry.version}';
      status = size.isEmpty
          ? base
          : (base.isEmpty ? size : '$base · $size');
    }
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.1,
      child: GestureDetector(
        key: _installKey(entry),
        onTap: busy
            ? null
            : !supported
            ? () => _showUnsupported(entry)
            : installed
            ? null
            : () => unawaited(_installMarketEntry(entry)),
        onLongPress: _longPressOf(entry),
        child: Container(
          key: _cardKey(entry),
          padding: const EdgeInsets.fromLTRB(9, 7, 9, 7),
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: Colors.white.withValues(alpha: 0.06)),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      entry.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        height: 1.15,
                      ),
                    ),
                  ),
                  if (entry.categoryLabel.isNotEmpty) ...[
                    const SizedBox(width: 4),
                    Text(
                      entry.categoryLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 9,
                        color: Colors.white38,
                      ),
                    ),
                  ],
                ],
              ),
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
                        fontSize: 9.5,
                        color: Colors.white38,
                        height: 1.1,
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (busy)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  else
                    _MarketSilverButton(
                      label: !supported
                          ? '不支持'
                          : installed
                          ? (entry.isDb ? '已导入' : '已装')
                          : '安装',
                      onTap: !supported
                          ? () => _showUnsupported(entry)
                          : installed || busy
                          ? null
                          : () => unawaited(_installMarketEntry(entry)),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  VoidCallback? _longPressOf(MarketEntry entry) {
    // 长按卸载（2026-11-27 定版保住）：站点包、DS 资源包与
    // 模块包有本地账、可卸；其余形态长按无动作（卸载去处
    // 在各自管理面）。
    if (entry.route == MarketEntryRoute.stationPackage) {
      final account = _accountOf(entry.repoEntry!.pluginId);
      if (account == null) return null;
      return () => unawaited(_uninstallAccount(account));
    }
    if (entry.route == MarketEntryRoute.dsPack &&
        _dsPackRecords.containsKey(entry.dsEntry!.id)) {
      return () => unawaited(_uninstallResourcePack(entry.dsEntry!));
    }
    if (entry.route == MarketEntryRoute.modulePackage &&
        _moduleRecords.containsKey(entry.repoEntry!.pluginId)) {
      return () => unawaited(_uninstallModuleEntry(entry));
    }
    return null;
  }

  void _showUnsupported(MarketEntry entry) {
    unawaited(
      _showMarketXpConfirm(
        title: '这个装不了',
        message: entry.blockReason.isNotEmpty
            ? entry.blockReason
            : '这类插件本机装不了',
        confirmText: '知道了',
        hideCancel: true,
      ),
    );
  }

  /// 统一条目点装分发：各形态仍走各自现行链（数据库→导入
  /// 任务窗、核心→带重启确认的点装、DS→系统安装器/资源店、
  /// 站点包→store＋XP 进度窗）。
  Future<void> _installMarketEntry(MarketEntry entry) async {
    switch (entry.route) {
      case MarketEntryRoute.blocked:
        _showUnsupported(entry);
        return;
      case MarketEntryRoute.dbPackage:
        if (ImportJobService.instance.isRunning) {
          await showDbMarketImportWindow(context);
          return;
        }
        await _installDbEntry(entry.repoEntry!);
        return;
      case MarketEntryRoute.core:
        await _installCoreEntry(entry.coreEntry!);
        return;
      case MarketEntryRoute.dsApp:
        await _installDsApp(entry.dsEntry!);
        return;
      case MarketEntryRoute.dsPack:
        await _installResourcePack(entry.dsEntry!);
        return;
      case MarketEntryRoute.stationPackage:
        await _installEntry(entry.repoEntry!);
        return;
      case MarketEntryRoute.modulePackage:
        await _installModuleEntry(entry);
        return;
    }
  }

  /// 模块条目点装：走 store 的 module 分流（下载→校验→
  /// 模块安装器解包登记），进度窗与站点包同款；装完演员库
  /// 的 MissAV/潮流两源即刻可用（登记在安装器里当场落）。
  Future<void> _installModuleEntry(MarketEntry entry) async {
    final pluginId = entry.repoEntry!.pluginId;
    if (_busy.contains(pluginId)) return;
    setState(() => _busy.add(pluginId));
    final outcome = await _runMarketInstallWithProgress(
      entry,
      title: '正在安装 ${entry.name}',
    );
    if (!mounted) return;
    setState(() => _busy.remove(pluginId));
    if (outcome.ok) {
      widget.onChanged();
      await _load();
    }
    if (!mounted) return;
    _showSnack(context, outcome.message);
  }

  /// 模块条目长按卸载：确认后走 store 卸载（摘源＋删目录
  /// ＋销账，被顶替的内置种子由对账补回）。
  Future<void> _uninstallModuleEntry(MarketEntry entry) async {
    final confirmed = await confirmUninstallApkPluginPackage(
      context,
      entry.name,
    );
    if (!confirmed || !mounted) return;
    final outcome = await _store.uninstall(entry);
    if (!mounted) return;
    if (outcome.ok) {
      widget.onChanged();
      await _load();
    }
    if (!mounted) return;
    _showSnack(context, outcome.message);
  }

  /// 一键安装（模板同款）：当前筛选下所有「可装且未装」的
  /// 站点包/数据包串行装完；数据库包在队尾走它自己的导入
  /// 任务。DS 应用（要跳系统安装器）与核心（要重启确认）不
  /// 进一键——逐个点装，确认框里明说。
  Future<void> _installAll() async {
    final targets = _visibleMarketEntries
        .where(
          (entry) =>
              entry.usable &&
              !_isEntryInstalled(entry) &&
              (entry.route == MarketEntryRoute.stationPackage ||
                  entry.route == MarketEntryRoute.dbPackage),
        )
        .toList(growable: false);
    if (targets.isEmpty) {
      _showSnack(context, '这里没有要装的插件，都已经装过了');
      return;
    }
    final confirmed = await _showMarketXpConfirm(
      title: '全部安装',
      message:
          '将安装当前分类下 ${targets.length} 个插件（站点包与数据库包），'
          '装完站点会直接出现在站点列表里。DS 应用与核心不在一键范围内，请逐个点装。',
      confirmText: '开始安装',
    );
    if (confirmed != true || !mounted) return;
    final progress = ValueNotifier<double>(0);
    final label = ValueNotifier<String>('准备安装…');
    var dialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _MarketXpProgressDialog(
          title: '正在安装 ${targets.length} 个插件',
          progress: progress,
          label: label,
        ),
      ).then((_) => dialogOpen = false),
    );
    var ok = 0;
    final failed = <String>[];
    for (var i = 0; i < targets.length; i++) {
      if (!mounted) break;
      final entry = targets[i];
      label.value = '第 ${i + 1}/${targets.length} 个：${entry.name}';
      MarketInstallOutcome outcome;
      try {
        if (entry.isDb) {
          await ActressDbMarketImport.start(entry: entry.repoEntry!);
          outcome = await _awaitDbJobOutcome(entry.name);
        } else {
          outcome = await _store.install(
            entry,
            onProgress: (value, text) {
              progress.value = (i + value) / targets.length;
              label.value =
                  '第 ${i + 1}/${targets.length} 个：${entry.name} · $text';
            },
          );
        }
      } catch (error) {
        outcome = MarketInstallOutcome(ok: false, message: '$error');
      }
      if (outcome.ok) {
        ok++;
      } else {
        failed.add(entry.name);
      }
      progress.value = (i + 1) / targets.length;
    }
    label.value = failed.isEmpty
        ? '全部装好了：$ok 个'
        : '装好 $ok 个，${failed.length} 个没装上';
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (dialogOpen && mounted) {
      Navigator.of(context, rootNavigator: true).pop();
    }
    progress.dispose();
    label.dispose();
    if (!mounted) return;
    widget.onChanged();
    await _load();
    if (!mounted) return;
    final head = failed.take(3).join('、');
    _showSnack(
      context,
      failed.isEmpty
          ? '全部安装完成：$ok 个'
          : '装好 $ok 个；没装上：$head${failed.length > 3 ? ' 等' : ''}',
    );
  }

  /// 等数据库导入任务落终局（一键安装串行用）：状态订阅转
  /// future，落终局按任务结果回 outcome。
  Future<MarketInstallOutcome> _awaitDbJobOutcome(String name) async {
    final service = ImportJobService.instance;
    if (!service.state.value.running) {
      final phase = service.state.value.phase;
      return MarketInstallOutcome(
        ok: phase == ImportJobPhase.succeeded,
        message: phase == ImportJobPhase.succeeded
            ? '「$name」已导入'
            : '「$name」没导入成功',
      );
    }
    final completer = Completer<MarketInstallOutcome>();
    void listener() {
      final state = service.state.value;
      if (state.running) return;
      service.state.removeListener(listener);
      if (!completer.isCompleted) {
        completer.complete(
          MarketInstallOutcome(
            ok: state.phase == ImportJobPhase.succeeded,
            message: state.phase == ImportJobPhase.succeeded
                ? '「$name」已导入'
                : (state.error ?? '「$name」没导入成功'),
          ),
        );
      }
    }

    service.state.addListener(listener);
    return completer.future;
  }

  Future<void> _installFromLink() async {
    final text = await _showMarketXpInput(
      title: '从链接装插件',
      hint: '粘贴插件包或订阅链接',
      confirmText: '确定',
      initial: '',
    );
    if (text == null || !mounted) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    final outcome = await _store.installFromText(trimmed);
    if (!mounted) return;
    if (outcome.routedToDbJob) {
      await showDbMarketImportWindow(context);
      if (!mounted) return;
      await _load();
      return;
    }
    _showSnack(context, outcome.message);
    if (outcome.ok) {
      widget.onChanged();
      await _load();
    }
  }

  /// XP 皮输入框（市场内用，与模板同形态：蓝标题栏＋米白窗
  /// 体＋银按钮；配色与安装向导同源）。
  Future<String?> _showMarketXpInput({
    required String title,
    required String hint,
    required String confirmText,
    required String initial,
  }) {
    final controller = TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (dialogContext) => _MarketXpInputDialog(
        controller: controller,
        title: title,
        hint: hint,
        confirmText: confirmText,
      ),
    ).whenComplete(controller.dispose);
  }

  Future<bool?> _showMarketXpConfirm({
    required String title,
    required String message,
    required String confirmText,
    bool hideCancel = false,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (_) => _MarketXpConfirmDialog(
        title: title,
        message: message,
        confirmText: confirmText,
        hideCancel: hideCancel,
      ),
    );
  }
}

/// XP 风格进度窗（模板 XpInstallProgressDialog 的凡人版）：
/// 蓝色渐变标题栏＋米白窗体＋分段绿条＋阶段文案。只画进度，
/// 业务在调用方。
class _MarketXpProgressDialog extends StatelessWidget {
  const _MarketXpProgressDialog({
    required this.title,
    required this.progress,
    required this.label,
  });

  final String title;
  final ValueListenable<double> progress;
  final ValueListenable<String> label;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      child: Container(
        width: 360,
        decoration: BoxDecoration(
          color: const Color(0xFFECE9D8),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF0846B4), width: 2),
          boxShadow: const [
            BoxShadow(color: Colors.black45, blurRadius: 18, offset: Offset(3, 5)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _MarketXpTitleBar(title: title),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ValueListenableBuilder<String>(
                      valueListenable: label,
                      builder: (_, text, _) => Text(
                        text,
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFF1B1B18),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    ValueListenableBuilder<double>(
                      valueListenable: progress,
                      builder: (_, value, _) => _MarketXpSegmentedProgress(
                        fraction: value.clamp(0.0, 1.0),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 分段绿条（XP 安装器经典形态）：20 段小方块，按进度点亮。
class _MarketXpSegmentedProgress extends StatelessWidget {
  const _MarketXpSegmentedProgress({required this.fraction});

  final double fraction;
  static const int _segments = 20;

  @override
  Widget build(BuildContext context) {
    final lit = (fraction * _segments).round();
    return Container(
      height: 18,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFF7F7B6E)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < _segments; i++) ...[
            if (i > 0) const SizedBox(width: 2),
            Expanded(
              child: Container(
                color: i < lit ? const Color(0xFF3FA33F) : Colors.transparent,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// XP 蓝色渐变标题栏（与安装向导同款配色）。
class _MarketXpTitleBar extends StatelessWidget {
  const _MarketXpTitleBar({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 34,
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF3D95FF),
            Color(0xFF2B7FE8),
            Color(0xFF0F62D6),
            Color(0xFF0A54C4),
          ],
          stops: [0.0, 0.45, 0.85, 1.0],
        ),
      ),
      padding: const EdgeInsets.only(left: 8, right: 6),
      child: Row(
        children: [
          const SizedBox(
            width: 20,
            height: 20,
            child: FittedBox(child: ApkPluginFileMark()),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: Colors.white,
                shadows: [Shadow(color: Colors.black38, offset: Offset(1, 1))],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// XP 银按钮（模板 XpSilverButton 的凡人版）。
class _MarketSilverButton extends StatelessWidget {
  const _MarketSilverButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 52,
        height: 24,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFDFDFB), Color(0xFFECE9E0), Color(0xFFDDD9CC)],
          ),
          border: Border.all(color: const Color(0xFF716F64)),
          borderRadius: BorderRadius.circular(2),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: onTap == null
                ? const Color(0xFF7A7668)
                : const Color(0xFF1B1B1B),
          ),
        ),
      ),
    );
  }
}

/// XP 皮确认框（市场内用）。
class _MarketXpConfirmDialog extends StatelessWidget {
  const _MarketXpConfirmDialog({
    required this.title,
    required this.message,
    required this.confirmText,
    this.hideCancel = false,
  });

  final String title;
  final String message;
  final String confirmText;
  final bool hideCancel;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      child: Container(
        width: 360,
        decoration: BoxDecoration(
          color: const Color(0xFFECE9D8),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF0846B4), width: 2),
          boxShadow: const [
            BoxShadow(color: Colors.black45, blurRadius: 18, offset: Offset(3, 5)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _MarketXpTitleBar(title: title),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
                child: Text(
                  message,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF1B1B18),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (!hideCancel) ...[
                      _MarketXpWideButton(
                        label: '取消',
                        onTap: () => Navigator.of(context).pop(false),
                      ),
                      const SizedBox(width: 8),
                    ],
                    _MarketXpWideButton(
                      label: confirmText,
                      onTap: () => Navigator.of(context).pop(true),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// XP 皮输入框（市场内用）。
class _MarketXpInputDialog extends StatelessWidget {
  const _MarketXpInputDialog({
    required this.controller,
    required this.title,
    required this.hint,
    required this.confirmText,
  });

  final TextEditingController controller;
  final String title;
  final String hint;
  final String confirmText;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
      child: Container(
        width: 360,
        decoration: BoxDecoration(
          color: const Color(0xFFECE9D8),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: const Color(0xFF0846B4), width: 2),
          boxShadow: const [
            BoxShadow(color: Colors.black45, blurRadius: 18, offset: Offset(3, 5)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _MarketXpTitleBar(title: title),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 18, 8),
                child: TextField(
                  controller: controller,
                  autofocus: true,
                  style: const TextStyle(
                    fontSize: 13,
                    color: Color(0xFF1B1B18),
                  ),
                  decoration: InputDecoration(hintText: hint, isDense: true),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 4, 18, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    _MarketXpWideButton(
                      label: '取消',
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    _MarketXpWideButton(
                      label: confirmText,
                      onTap: () => Navigator.of(context).pop(controller.text),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// XP 宽银按钮（对话框用）。
class _MarketXpWideButton extends StatelessWidget {
  const _MarketXpWideButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 84,
        height: 28,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFFFDFDFB), Color(0xFFECE9E0), Color(0xFFDDD9CC)],
          ),
          border: Border.all(color: const Color(0xFF716F64)),
          borderRadius: BorderRadius.circular(2),
        ),
        child: Text(
          label,
          style: const TextStyle(fontSize: 12.5, color: Color(0xFF1B1B1B)),
        ),
      ),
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
