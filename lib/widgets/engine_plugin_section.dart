import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_update.dart';
import '../services/engine_plugin_index.dart';
import '../services/engine_plugin_manager.dart';
import '../services/engine_plugin_repo.dart';
import 'series_detail/moyi_detail_theme.dart';

/// 「插件管理」里的引擎插件区段（引擎外置第 0 步）：凡人官方
/// 引擎（Python / MPV）逐个一行——状态、安装、启停、卸载都在
/// 原地办，不跳新页。数据源是共用仓索引里的 DS 格式 env 条目
/// ＋系统包登记（经 EnginePluginManager 对账）；安装走
/// EnginePluginRepo 的全闸链（身份→完整性→落盘解析→同钥信任
/// →系统安装器）。引擎未装时对应功能在各自页面给分因文案
/// （EngineRuntimeStatus），这里是补装与管理的唯一落点。
class EnginePluginSection extends StatefulWidget {
  const EnginePluginSection({
    super.key,
    this.repo,
    this.manager,
    this.hostVersionLoader,
    this.abiLoader,
    required this.onChanged,
  });

  /// 注入缝：不传用默认实例，测试 / 预览传假的。
  final EnginePluginRepo? repo;
  final EnginePluginManager? manager;
  final Future<String> Function()? hostVersionLoader;
  final String Function()? abiLoader;
  final VoidCallback onChanged;

  @override
  State<EnginePluginSection> createState() => _EnginePluginSectionState();
}

class _EnginePluginSectionState extends State<EnginePluginSection> {
  late final EnginePluginRepo _repo = widget.repo ?? EnginePluginRepo();
  late final EnginePluginManager _manager =
      widget.manager ?? EnginePluginManager();

  List<EngineState>? _states;
  bool _indexFailed = false;
  String? _error;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<String> _hostVersion() async {
    if (widget.hostVersionLoader != null) {
      return widget.hostVersionLoader!();
    }
    final version = await AppUpdateBridge.instance.currentVersion();
    return '${version.major}.${version.minor}.${version.patch}';
  }

  Future<void> _load() async {
    try {
      EnginePluginIndex? index;
      var indexFailed = false;
      try {
        index = await _repo.fetchIndex();
      } catch (_) {
        // 索引拉不到不挡已装引擎的管理（状态按系统登记出）。
        indexFailed = true;
      }
      final states = await _manager.refreshStates(
        index: index,
        hostVersion: await _hostVersion(),
        abi: (widget.abiLoader ?? currentEngineAbi)(),
      );
      if (!mounted) return;
      setState(() {
        _states = states;
        _indexFailed = indexFailed;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '引擎状态读取失败：$error');
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _install(EngineState state) async {
    final entry = state.entry;
    if (entry == null) return;
    setState(() => _busy.add(state.spec.packageName));
    try {
      final message = await _repo.install(entry);
      if (message == null) {
        // 装后复核落账：用户在系统安装器里确认后系统登记才有，
        // 这里先记一次尝试完成，回来刷新时对账会收口/建账。
        await _manager.confirmInstalled(
          entry: entry,
          hostVersion: await _hostVersion(),
        );
        _snack('已打开系统安装器，装完回到这里状态会自动更新');
      } else {
        _snack(message);
      }
    } catch (error) {
      _snack('引擎安装失败：$error');
    } finally {
      if (mounted) {
        setState(() => _busy.remove(state.spec.packageName));
        unawaited(_load());
        widget.onChanged();
      }
    }
  }

  Future<void> _uninstall(EngineState state) async {
    final ok = await _manager.requestUninstall(state.spec.packageName);
    _snack(
      ok ? '已打开系统卸载，卸完回到这里状态会自动更新' : '当前环境调不起系统卸载，请到系统设置里卸载',
    );
    unawaited(_load());
    widget.onChanged();
  }

  Future<void> _toggle(EngineState state, bool enabled) async {
    await _manager.setRecordEnabled(state.spec.packageName, enabled);
    unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    final states = _states;
    if (_error != null) {
      return _StatusLine(_error!, action: '重试', onAction: () => unawaited(_load()));
    }
    if (states == null) return const _StatusLine('正在读取引擎状态…');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_indexFailed)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              '仓库暂时连不上：已装引擎照常管理，新装等网络恢复后再试。',
              style: TextStyle(fontSize: 12, color: moyiMutedOnDark),
            ),
          ),
        for (final state in states) _row(state),
      ],
    );
  }

  Widget _row(EngineState state) {
    final busy = _busy.contains(state.spec.packageName);
    final negotiation = state.negotiation;
    final installedVersion = state.packageInfo?.versionName ?? '';
    final entryVersion = state.entry?.version ?? '';
    final String status;
    switch (negotiation) {
      case EngineNegotiation.notOffered:
        status = '尚未上架';
      case EngineNegotiation.notInstalled:
        status = entryVersion.isEmpty ? '未安装' : '未安装 · 仓库 v$entryVersion';
      case EngineNegotiation.updateAvailable:
        status = '已装 v$installedVersion · 仓库有 v$entryVersion';
      case EngineNegotiation.current:
        status = '已装 v$installedVersion';
      case EngineNegotiation.hostTooOld:
        status = '需要先更新本应用才能装';
      case EngineNegotiation.unavailableHere:
        status = '当前设备用不了这个包';
      case EngineNegotiation.disabledBySystem:
        status = '被系统停用了，暂时用不了';
      case EngineNegotiation.untrustedInstalled:
        status = '装着的包签名不对，已停用';
      case EngineNegotiation.notOfficial:
        status = '仓库条目异常，已拦截';
    }
    final enabled = state.record?.enabled ?? true;
    final installed = state.packageInfo?.installed ?? false;
    return Container(
      key: ValueKey('engine-row-${state.spec.packageName}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: moyiDarkCardFill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: moyiDarkCardBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  state.spec.displayName,
                  style: const TextStyle(fontSize: 14, color: Colors.white),
                ),
                const SizedBox(height: 2),
                Text(
                  busy ? '处理中…' : status,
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
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else ...[
            if (negotiation == EngineNegotiation.notInstalled)
              _actionButton('安装', () => unawaited(_install(state))),
            if (negotiation == EngineNegotiation.updateAvailable)
              _actionButton('装新版', () => unawaited(_install(state))),
            if (installed &&
                negotiation != EngineNegotiation.untrustedInstalled)
              Switch(
                value: enabled,
                onChanged: (value) => unawaited(_toggle(state, value)),
              ),
            if (installed)
              TextButton(
                onPressed: () => unawaited(_uninstall(state)),
                child: const Text('卸载'),
              ),
          ],
        ],
      ),
    );
  }

  Widget _actionButton(String label, VoidCallback onPressed) {
    return FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: moyiCyan,
        foregroundColor: Colors.black,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        textStyle: const TextStyle(fontSize: 13),
      ),
      child: Text(label),
    );
  }
}

/// 单行状态（加载中 / 失败重试）。
class _StatusLine extends StatelessWidget {
  const _StatusLine(this.text, {this.action, this.onAction});

  final String text;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 12, color: moyiMutedOnDark),
          ),
        ),
        if (action != null)
          TextButton(onPressed: onAction, child: Text(action!)),
      ],
    );
  }
}
