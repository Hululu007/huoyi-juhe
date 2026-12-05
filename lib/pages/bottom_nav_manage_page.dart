import 'dart:async';

import 'package:flutter/material.dart';

import '../services/bottom_nav_prefs.dart';
import '../services/source_file_intake.dart';
import '../widgets/editable_bottom_nav_bar.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/settings/settings_widgets.dart';

/// 底部导航管理页：调底栏页签的顺序之外的显隐（排序在底栏长按
/// 编辑态里拖），隐藏的页签在这里恢复，另有恢复默认布局。
/// （2026-11-30 游戏页签与演员库门禁删除后，本页不再有任何
/// 解锁标注。）
///
/// 「当前显示」与壳实际渲染的底栏同口径（2026-12-05）：同样
/// 经 ActressModuleGate.filterNavIds 过滤——演员库模块没装/
/// 入口关着时，演员库不进「当前显示」，改列「暂不可用」并
/// 写明原因，不再出现管理页列着、底栏没有的两账分叉。
class BottomNavManagePage extends StatefulWidget {
  const BottomNavManagePage({super.key, this.prefs, this.gate});

  /// 可注入（测试用）；缺省用全局单例。
  final BottomNavPrefs? prefs;

  /// 可注入（测试用）；缺省用全局单例。
  final ActressModuleGate? gate;

  @override
  State<BottomNavManagePage> createState() => _BottomNavManagePageState();
}

class _BottomNavManagePageState extends State<BottomNavManagePage> {
  BottomNavPrefs get _prefs => widget.prefs ?? BottomNavPrefs.instance;

  ActressModuleGate get _gate => widget.gate ?? ActressModuleGate.instance;

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefsChanged);
    _gate.addListener(_onPrefsChanged);
    unawaited(_prefs.load());
    unawaited(_gate.load());
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefsChanged);
    _gate.removeListener(_onPrefsChanged);
    super.dispose();
  }

  void _onPrefsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _hide(String id) async {
    final ok = await _prefs.hide(id);
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('至少保留一个页签')),
      );
    }
  }

  Future<void> _confirmReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('恢复默认布局'),
        content: const Text('底栏页签将回到默认顺序，隐藏的页签全部恢复显示。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('恢复默认'),
          ),
        ],
      ),
    );
    if (confirmed == true) await _prefs.reset();
  }

  Widget _tabRow(BottomNavTabDef def, {required bool hidden}) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(def.icon, size: 22, color: Colors.white),
          const SizedBox(width: 14),
          Expanded(
            child: Text(
              def.label,
              style: const TextStyle(
                fontSize: 15,
                color: Colors.white,
              ),
            ),
          ),
          TextButton(
            onPressed: () =>
                hidden ? _prefs.restore(def.id) : _hide(def.id),
            child: Text(hidden ? '恢复' : '隐藏'),
          ),
        ],
      ),
    );
  }

  /// 门控挡住的页签行（目前只有演员库）：灰显＋原因，无显隐钮
  /// ——它的去留不由 BottomNavPrefs 决定，钮摆出来也是假的。
  Widget _blockedRow(BottomNavTabDef def) {
    final reason = _gate.installed
        ? '入口已在「设置 → 外观 → 应用模块」里关闭'
        : '模块未安装：去「我的 → 插件市场」装上「演员库」模块包后出现';
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(def.icon, size: 22, color: moyiMutedOnDark),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  def.label,
                  style: const TextStyle(
                    fontSize: 15,
                    color: moyiMutedOnDark,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  reason,
                  style: const TextStyle(
                    fontSize: 12,
                    color: moyiMutedOnDark,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 18, 4, 8),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: moyiMutedOnDark,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = _prefs.state;
    final prefsVisible = visibleBottomNavIds(state);
    // 与壳实际底栏同一过滤：门控不显的页签不进「当前显示」。
    final visible = _gate.filterNavIds(prefsVisible);
    final blockedIds = <String>[
      for (final id in prefsVisible)
        if (!visible.contains(id)) id,
    ];
    final hiddenIds = <String>[
      for (final id in state.order)
        if (state.hidden.contains(id)) id,
    ];
    return SettingsScaffold(
      title: '底部导航管理',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          _sectionTitle('当前显示'),
          SettingsGroupCard(
            children: [
              for (final id in visible)
                _tabRow(
                  bottomNavTabDef(id),
                  hidden: false,
                ),
            ],
          ),
          if (blockedIds.isNotEmpty) ...[
            _sectionTitle('暂不可用'),
            SettingsGroupCard(
              children: [
                for (final id in blockedIds)
                  _blockedRow(bottomNavTabDef(id)),
              ],
            ),
          ],
          _sectionTitle('已隐藏'),
          SettingsGroupCard(
            children: [
              if (hiddenIds.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  child: Text(
                    '暂无隐藏的页签',
                    style: TextStyle(fontSize: 13, color: moyiMutedOnDark),
                  ),
                )
              else
                for (final id in hiddenIds)
                  _tabRow(
                    bottomNavTabDef(id),
                    hidden: true,
                  ),
            ],
          ),
          const SizedBox(height: 24),
          OutlinedButton(
            onPressed: _confirmReset,
            child: const Text('恢复默认布局'),
          ),
        ],
      ),
    );
  }
}
