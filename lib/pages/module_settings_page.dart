import 'dart:async';

import 'package:flutter/material.dart';

import '../services/source_file_intake.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';

/// 应用模块设置页（2026-12-02 立、2026-12-05 指引改指市场模块包）。
///
/// 形态照用户口径：模块包装上后，底部导航对应入口才出现；入口
/// 在这里可以随时关闭/打开，关了只是收入口，模块数据一条不动。
/// 目前只有「演员库」一个模块；未安装时本页显示安装指引与重新检测，
/// 不假装能开关。
class ModuleSettingsPage extends StatefulWidget {
  const ModuleSettingsPage({super.key, this.gate});

  /// 可注入（测试用）；缺省用全局单例。
  final ActressModuleGate? gate;

  @override
  State<ModuleSettingsPage> createState() => _ModuleSettingsPageState();
}

class _ModuleSettingsPageState extends State<ModuleSettingsPage> {
  ActressModuleGate get _gate => widget.gate ?? ActressModuleGate.instance;

  bool _probing = false;

  @override
  void initState() {
    super.initState();
    _gate.addListener(_onChanged);
    unawaited(_gate.load());
  }

  @override
  void dispose() {
    _gate.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _reprobe() async {
    setState(() => _probing = true);
    try {
      await _gate.load(force: true);
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final installed = _gate.installed;
    final version = _gate.version;
    return Scaffold(
      appBar: AppBar(title: const Text('应用模块')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Container(
            decoration: BoxDecoration(
              color: moyiSheetFill,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: moyiDarkCardBorder),
            ),
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.person_outline, color: moyiGold),
                  title: const Text(
                    '演员库模块',
                    style: TextStyle(color: moyiBodyOnDark),
                  ),
                  subtitle: Text(
                    installed
                        ? '已安装${version == null ? '' : ' · v$version'}，'
                              '底部导航会出现「演员库」入口'
                        : '未安装：去「我的 → 插件市场」装上「演员库」模块包后，'
                              '底部导航才出「演员库」入口',
                    style: const TextStyle(color: moyiMutedOnDark),
                  ),
                ),
                SwitchListTile(
                  value: _gate.entryVisible,
                  onChanged: installed
                      ? (value) => unawaited(_gate.setEntryVisible(value))
                      : null,
                  activeThumbColor: moyiGold,
                  title: const Text(
                    '在底部导航显示演员库',
                    style: TextStyle(color: moyiBodyOnDark),
                  ),
                  subtitle: Text(
                    installed
                        ? '关掉只是收入口，演员库里的数据不动，随时能再打开；'
                              '也可以在底部栏长按直接隐藏这个页签'
                        : '模块未安装，这一项先不可调',
                    style: const TextStyle(color: moyiMutedOnDark),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: moyiSheetFill,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: moyiDarkCardBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '装/卸模块包后',
                  style: TextStyle(color: moyiBodyOnDark, fontSize: 14),
                ),
                const SizedBox(height: 6),
                const Text(
                  '在插件市场里装完/卸完，本页和底部导航会自己刷新；'
                  '没刷新就点下面的「重新检测」。'
                  '卸载模块包后入口会自动从底部导航消失，演员库数据仍保留在本机。',
                  style: TextStyle(color: moyiMutedOnDark, fontSize: 12.5),
                ),
                const SizedBox(height: 12),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton(
                    onPressed: _probing ? null : _reprobe,
                    style: OutlinedButton.styleFrom(
                      foregroundColor: moyiGold,
                      side: const BorderSide(color: moyiDarkCardBorder),
                    ),
                    child: Text(_probing ? '检测中…' : '重新检测'),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
