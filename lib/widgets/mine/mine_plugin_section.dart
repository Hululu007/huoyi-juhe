import 'dart:async';

import 'package:flutter/material.dart';

import '../../services/apk_plugin_stations.dart';
import '../../services/ds_resource_packs.dart';
import '../../services/fxp_intake.dart';
import '../../services/idj_plugin_store.dart';
import '../../services/source_registry.dart';
import '../apk_install_wizard.dart';
import '../engine_plugin_section.dart';
import '../home/home_shelf.dart';
import '../plugin_zone_view.dart';
import '../series_detail/moyi_detail_theme.dart';

/// 「我的」页内嵌插件管理（用户 2026-11-27 20:16 令）：落在今日
/// 阅读原来的位置（修仙档案卡正下方），不再点行跳独立管理页——
/// 插件市场与已安装两段都在原地折叠/展开：收起时每段只露三排
/// （三列网格的三排），点「展开全部」看全、再点收回。功能口径与
/// 原插件管理页一字不差：市场安装、后台静默自动更新（不显更新
/// 字样）、已装启停、长按或卡尾按钮卸载（同一确认框）、右上角
/// 「+」加本地包 / 远程源、远程地址不显示、成人插件未到元婴
/// （3000 修为）时整条不显示、卸载留记录四态。选站弹窗插件区
/// 不受影响（只显示）。
///
/// 失败提示一律走 [idjPluginUserErrorText] 中文口径，不露原文。
class MinePluginSection extends StatefulWidget {
  const MinePluginSection({super.key, this.store});

  /// 插件仓库注入缝：不传用登记表的共用实例；测试 / 预览传假的。
  final IdjPluginStore? store;

  @override
  State<MinePluginSection> createState() => _MinePluginSectionState();
}

class _MinePluginSectionState extends State<MinePluginSection> {
  IdjPluginStore get _store =>
      widget.store ?? SourceRegistry.instance.idjStore;

  List<IdjInstalledPlugin>? _installed;
  bool _loading = true;
  bool _installedExpanded = false;

  /// 已装站点插件包（.exe）账目与仓库区段代次（装/卸后 +1 让
  /// 仓库区段重挂载重拉）。
  List<ApkPluginAccount> _apkAccounts = const [];
  int _apkEpoch = 0;

  /// 已装 DS 游戏资源包账目（资源包自家一本账，与站点包
  /// 账目分开，见 DsResourcePackStore）。
  List<DsResourcePackRecord> _resourcePacks = const [];
  bool _inboxScanned = false;

  /// 投放夹（MYTV/plugins）待装条目（待装 + 无法识别两类；
  /// 自动装上新版的不留条目）。
  List<ApkDropScanEntry> _dropPending = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_loadInstalled());
    unawaited(_loadApkAccounts());
    unawaited(_reloadResourcePacks());
  }

  Future<void> _reloadResourcePacks() async {
    try {
      final records = await DsResourcePackStore.instance.listInstalled();
      if (!mounted) return;
      setState(() => _resourcePacks = records);
    } catch (error) {
      debugPrint('已装资源包列表加载失败：$error');
    }
  }

  Future<void> _uninstallResourcePack(DsResourcePackRecord record) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('卸载「${record.name}」？'),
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
    try {
      await DsResourcePackStore.instance.uninstall(record.id);
    } catch (error) {
      debugPrint('卸载资源包失败（${record.id}）：$error');
      _showSnack('卸载失败，请稍后重试');
      return;
    }
    await _reloadResourcePacks();
    // 仓库区段重挂载，让市场卡的已装态同步销掉。
    setState(() => _apkEpoch++);
    _showSnack('已卸载「${record.name}」');
  }

  /// 进插件管理面：先补显文件关联装入的结果（冷启时由启动向导
  /// 装的，进面时把结果提示补出来；没被接住的待装包这里静默补
  /// 装）、再扫投放夹（MYTV/plugins：新包列待装、高版静默装、
  /// 坏包灰置），最后读已装账目。扫描只在本区段首次出现时跑。
  Future<void> _loadApkAccounts() async {
    if (!_inboxScanned) {
      _inboxScanned = true;
      final outcome = FxpIntake.takeLastOutcome();
      if (outcome != null && mounted) _showSnack(outcome);
      try {
        final result = await FxpIntake.installPendingFile();
        FxpIntake.takeLastOutcome(); // 结果已直接提示，清掉存档防重显
        if (result != null && mounted) {
          _showSnack(
            result.alreadyInstalled
                ? '「${result.name}」已装入'
                : '已装入站点：${result.name}',
          );
        }
      } catch (error) {
        if (mounted) {
          _showSnack(
            error is FormatException ? error.message : '站点包安装失败，请稍后重试',
          );
        }
      }
      await _scanDropFolder(showAutoSnack: true);
    }
    await _reloadApkAccounts();
  }

  /// 扫投放夹并刷新待装列表（装/卸后复扫）。源文件在装成功时
  /// 已被收走（22:00 定版），卸载后投放夹里不再有原文件、不重
  /// 列；只有还没装成功的文件（待装/无法识别/装失败）还留着。
  Future<void> _scanDropFolder({bool showAutoSnack = false}) async {
    final scan = await ApkPluginStations.instance.scanDropFolder();
    if (!mounted) return;
    setState(() {
      _dropPending = [
        for (final entry in scan)
          if (entry.status == ApkDropStatus.pending ||
              entry.status == ApkDropStatus.unrecognized)
            entry,
      ];
    });
    final auto = scan
        .where((e) => e.status == ApkDropStatus.autoUpdated)
        .length;
    if (showAutoSnack && auto > 0) {
      _showSnack('投放夹里 $auto 个站点包已自动装入新版');
    }
    if (auto > 0) await _reloadApkAccounts();
  }

  /// 投放夹待装条目点装：走统一安装向导（同一条安装链），带
  /// removeSourceOnSuccess——装成功源文件即被收走（22:00 定版），
  /// 装完复扫（该条目应消失）并刷新账目。
  Future<void> _installDropEntry(ApkDropScanEntry entry) async {
    final results = await showApkInstallWizard(
      context,
      [entry.file],
      removeSourceOnSuccess: true,
    );
    if (!mounted) return;
    if (results.isNotEmpty && results.first.ok) {
      await _scanDropFolder();
      await _reloadApkAccounts();
    }
  }

  Future<void> _reloadApkAccounts() async {
    try {
      final accounts = await ApkPluginStations.instance.listInstalled();
      if (!mounted) return;
      setState(() {
        _apkAccounts = accounts;
        _apkEpoch++;
      });
    } catch (error) {
      debugPrint('已装站点包列表加载失败：$error');
    }
  }

  Future<void> _uninstallApkPackage(ApkPluginAccount account) async {
    final confirmed = await confirmUninstallApkPluginPackage(
      context,
      account.name,
    );
    if (!confirmed || !mounted) return;
    try {
      await ApkPluginStations.instance.uninstall(account.pluginId);
    } catch (error) {
      debugPrint('卸载站点插件包失败（${account.pluginId}）：$error');
      _showSnack('卸载失败，请稍后重试');
      return;
    }
    await _reloadApkAccounts();
    // 复扫刷新待装列表（源文件装时已收走，卸载不会让它重列；
    // 还没装成功留下的文件照常列出）。
    await _scanDropFolder();
    _showSnack('已卸载「${account.name}」');
  }

  /// 投放夹待装一行：凡人软件图标 + 站名 + 版本 + 站数 + 装入
  /// 按钮；无法识别的灰置、点它给中文原因。
  Widget _dropPendingRow(ApkDropScanEntry entry) {
    final peek = entry.peek;
    final recognized = entry.status == ApkDropStatus.pending;
    final title = recognized ? peek!.name : entry.fileName;
    final meta = recognized
        ? 'v${peek!.version}${peek.stationCount > 0 ? ' · ${peek.stationCount} 个站' : ''}'
        : '无法识别';
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Opacity(
        opacity: recognized ? 1 : 0.55,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: moyiSheetCardFill,
            borderRadius: BorderRadius.circular(10),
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
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      meta,
                      style: const TextStyle(
                        fontSize: 12,
                        color: moyiMutedOnDark,
                      ),
                    ),
                  ],
                ),
              ),
              if (recognized)
                FilledButton(
                  onPressed: () => unawaited(_installDropEntry(entry)),
                  child: const Text('装入'),
                )
              else
                TextButton(
                  onPressed: () =>
                      _showSnack(entry.error ?? '无法识别这个站点包'),
                  child: const Text('无法识别'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _loadInstalled() async {
    try {
      final installed = await _store.listInstalled();
      if (!mounted) return;
      setState(() {
        _installed = installed;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      debugPrint('已装插件列表加载失败：$error');
      _showSnack(idjPluginUserErrorText(error, '已装插件加载失败，请稍后重试'));
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _setEnabled(IdjInstalledPlugin plugin, bool enabled) async {
    try {
      await _store.setEnabled(plugin.entry.pluginId, enabled);
    } catch (error) {
      debugPrint('插件启停失败（${plugin.entry.pluginId}）：$error');
      _showSnack(idjPluginUserErrorText(error, '操作失败，请稍后重试'));
    }
    await _loadInstalled();
  }

  Future<void> _uninstall(IdjInstalledPlugin plugin) async {
    final confirmed = await confirmUninstallPlugin(context, plugin.entry.name);
    if (!confirmed || !mounted) return;
    try {
      await _store.uninstall(plugin.entry.pluginId);
    } catch (error) {
      debugPrint('卸载插件失败（${plugin.entry.pluginId}）：$error');
      _showSnack(idjPluginUserErrorText(error, '卸载失败，请稍后重试'));
      return;
    }
    await _loadInstalled();
    _showSnack('已卸载插件「${plugin.entry.name}」');
  }

  @override
  Widget build(BuildContext context) {
    // 插件区不受境界控制（用户 2026-11-29 19:49 令）：已装插件
    // 全数列出，成人与否不按修为过滤（此前挂过成人闸，已摘除）。
    final visibleInstalled = [
      for (final plugin in _installed ?? const <IdjInstalledPlugin>[]) plugin,
    ];
    return Column(
      key: const ValueKey('mine-plugin-section'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            homeGutter,
            homeSectionGap,
            homeGutter - 8,
            4,
          ),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  '插件管理',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 19,
                    height: 1.25,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.3,
                    color: Colors.white,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('plugin-manage-add'),
                icon: const Icon(Icons.add, color: moyiCyan),
                tooltip: '添加插件',
                onPressed: () => showPluginAddSheet(
                  context,
                  store: _store,
                  onChanged: () => unawaited(_loadInstalled()),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: homeGutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PluginMarketSection(
                store: _store,
                onChanged: () => unawaited(_loadInstalled()),
              ),
              const SizedBox(height: 20),
              const Text(
                '已安装插件',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              if (_loading && _installed == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '正在加载已装插件…',
                    style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
                  ),
                ),
              if (_installed != null && visibleInstalled.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    '还没有安装插件，在上方市场里点安装即可',
                    style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
                  ),
                ),
              if (visibleInstalled.isNotEmpty)
                _installedGrid(visibleInstalled),
              const SizedBox(height: 24),
              const Text(
                '站点插件包',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  '自有 .exe 格式，一站一包，装上即多一个站；仓库里有新版会自动装上，本地文件也能装（兜底）。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ),
              if (_dropPending.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text(
                  '投放夹待装',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Text(
                    '把站点包放进手机的 MYTV/plugins 文件夹就会出现在这里，点装入才安装；原文件不会被删除。',
                    style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                  ),
                ),
                for (final entry in _dropPending) _dropPendingRow(entry),
              ],
              const SizedBox(height: 8),
              ApkPluginRepoSection(
                key: ValueKey('apk-repo-section-$_apkEpoch'),
                onChanged: () {
                  unawaited(_reloadApkAccounts());
                  unawaited(_reloadResourcePacks());
                },
              ),
              if (_apkAccounts.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text(
                  '已装站点包',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                ApkPluginInstalledList(
                  accounts: _apkAccounts,
                  onUninstall: _uninstallApkPackage,
                ),
              ],
              if (_resourcePacks.isNotEmpty) ...[
                const SizedBox(height: 16),
                const Text(
                  '已装资源包',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: Colors.white,
                  ),
                ),
                DsResourcePackInstalledList(
                  records: _resourcePacks,
                  onUninstall: _uninstallResourcePack,
                ),
              ],
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('apk-local-install'),
                  icon: const Icon(Icons.file_open, size: 18),
                  label: const Text('从本地文件安装站点包'),
                  onPressed: () => installApkPluginFromLocalFile(
                    context,
                    onChanged: () => unawaited(_reloadApkAccounts()),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                '引擎插件',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'Python、MPV 这类重引擎做成独立安装包：装上多一份能力，不装也不占主体大小；没装时用到对应功能的地方会告诉你来这里装。',
                  style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
                ),
              ),
              const SizedBox(height: 8),
              EnginePluginSection(
                onChanged: () => unawaited(_loadInstalled()),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 已装插件三列网格（与市场卡同列数/同卡形）：收起只露三排，
  /// 超过三排时网格下方给「展开全部 / 收起」开关，原地展开收回。
  /// 卡内依次是首字块、站名、版本/状态、启停开关 + 卸载按钮；
  /// 长按整卡同样弹卸载确认（与原管理页行口径一致）。
  Widget _installedGrid(List<IdjInstalledPlugin> plugins) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 500 ? 4 : 3;
        const spacing = 8.0;
        final tileWidth = (width - spacing * (columns - 1)) / columns;
        final extent = tileWidth * 9 / 16 + 112;
        final cap = columns * 3;
        final shown = _installedExpanded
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
              itemBuilder: (context, index) =>
                  _installedCard(plugins[index]),
            ),
            if (plugins.length > cap)
              Center(
                child: TextButton(
                  key: const ValueKey('plugin-installed-expand'),
                  onPressed: () => setState(
                    () => _installedExpanded = !_installedExpanded,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_installedExpanded ? '收起' : '展开全部'),
                      Icon(
                        _installedExpanded
                            ? Icons.expand_less
                            : Icons.expand_more,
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

  Widget _installedCard(IdjInstalledPlugin plugin) {
    final entry = plugin.entry;
    final typeLabel = switch (entry.type) {
      'video' => '视频',
      'shortdrama' => '短剧',
      'comic' => '漫画',
      'live' => '直播',
      _ => entry.type,
    };
    final status = plugin.damaged
        ? '已损坏 · ${plugin.damageReason}'
        : 'v${entry.version} · $typeLabel';
    final firstChar = entry.name.isEmpty ? '?' : entry.name.characters.first;
    final card = Container(
      key: ValueKey('plugin-installed-row-${entry.pluginId}'),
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
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: plugin.damaged
                          ? Colors.redAccent
                          : moyiMutedOnDark,
                    ),
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      // 开关本体比三列小卡的内宽大，收进固定盒等比
                      // 缩小（点击仍走开关本体，命中坐标随盒缩放）。
                      SizedBox(
                        width: 44,
                        height: 30,
                        child: FittedBox(
                          child: Switch(
                            key: ValueKey(
                              'plugin-installed-toggle-${entry.pluginId}',
                            ),
                            value: entry.enabled,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            onChanged: (value) =>
                                unawaited(_setEnabled(plugin, value)),
                          ),
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        key: ValueKey(
                          'plugin-installed-uninstall-${entry.pluginId}',
                        ),
                        icon: const Icon(
                          Icons.delete_outline,
                          color: moyiMutedOnDark,
                          size: 20,
                        ),
                        tooltip: '卸载插件',
                        constraints: const BoxConstraints(
                          minWidth: 32,
                          minHeight: 32,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed: () => unawaited(_uninstall(plugin)),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
    return GestureDetector(
      onLongPress: () => unawaited(_uninstall(plugin)),
      child: card,
    );
  }
}
