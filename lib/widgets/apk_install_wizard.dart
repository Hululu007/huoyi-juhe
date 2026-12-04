import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../actress/actress_db_market.dart';
import '../actress/actress_db_package.dart';
import '../services/apk_plugin_stations.dart';
import 'db_market_import_face.dart';
import 'plugin_zone_view.dart' show ApkPluginFileMark;

/// 站点插件包安装向导（用户 2026-11-30 22:02 钉死为硬要求）：
/// 三路首装（点文件关联打开 / 投放夹点装 / 仓库点装，含本地选
/// 文件兜底）触发后**都必须弹出这个安装窗口**，不许无窗口静默
/// 装；静默只限已装包的自动装新版（仓库/投放夹对账，那是更新
/// 不是首装）。
///
/// 样式（用户 2026-11-30 22:03 改定，覆盖此前「不仿皮肤」口径）：
/// **仿经典 Windows 安装器**——蓝色渐变标题栏＋软件图标＋右上
/// 最小化/还原/关闭窗框钮、米白窗体、经典实心进度条、右下经典
/// 凸起按钮排布，目标是「旁人扫一眼以为手机在跑 Windows
/// 安装程序」；只这一扇窗口仿，App 其余界面仍是凡人 UI。关闭
/// 钮进行时等同「取消」、终态等同关窗；最小化/还原钮是窗框
/// 装饰（安装窗口是模态框、无处可最小化）。
///
/// 功能口径不变：状态机与装载器阶段一一对应（读取→校验→解
/// 包→注册→完成），阶段内不可量化，只按阶段数步进进度条 +
/// 当前动作中文文案，不编百分比；进行时可取消（令牌在阶段间
/// 检查，取消清 staging、不动旧版与登记行）；终态给成功/失败
/// 中文结果。批量：同一窗口逐包滚动，副行「第 x 个／共 y 个」，
/// 单包失败记原因、后续照常；总取消后当前包停、后续不再装。
/// 投放夹一路装成功后源文件被收走（removeSourceOnSuccess），
/// 汇总行如实写「源文件已移除」。
Future<List<ApkBatchItemResult>> showApkInstallWizard(
  BuildContext context,
  List<File> files, {
  bool removeSourceOnSuccess = false,
}) async {
  // 数据库包分流（2026-12-04 市场统一重写）：三路首装汇到本
  // 向导前先按包头分——女优库数据库包不走站点包装载器（那条
  // 路只把 .db.gz 落进插件数据目录、永不导入，装完假活），
  // 改走数据库导入任务（与市场一键路同一台任务机），并打开
  // 导入进度窗。分流只认包头 pluginId，不认文件名。
  var normalFiles = files;
  if (debugApkWizardBatchRunner == null && files.isNotEmpty) {
    final dbFiles = <(File, String)>[];
    final rest = <File>[];
    for (final file in files) {
      var isDb = false;
      try {
        final peek = await ApkPluginStations.instance.peekPackageHeader(file);
        isDb = peek.pluginId == ActressDbPackage.packageId;
        if (isDb) dbFiles.add((file, peek.name));
      } catch (_) {
        // 嗅探不出就按普通包走原路，原路会给中文原因。
      }
      if (!isDb) rest.add(file);
    }
    if (dbFiles.isNotEmpty) {
      if (!context.mounted) return const [];
      for (final (file, name) in dbFiles) {
        await ActressDbMarketImport.startFromLocalFile(
          file: file,
          displayName: name,
        );
      }
      if (!context.mounted) return const [];
      await showDbMarketImportWindow(context);
      if (rest.isEmpty) {
        return [
          for (final (file, name) in dbFiles)
            ApkBatchItemResult(file: file, ok: true, name: name),
        ];
      }
      normalFiles = rest;
    }
  }
  final results = await showDialog<List<ApkBatchItemResult>>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ApkInstallWizardDialog(
      files: normalFiles,
      removeSourceOnSuccess: removeSourceOnSuccess,
    ),
  );
  return results ?? const [];
}

/// 测试接缝：非 null 时向导用它代替装载器批量安装（组件测里
/// 真安装链的文件 IO 在假异步区无法推进，链本身由装载器单测
/// 覆盖；生产代码不设）。签名与 installPackagesBatch 对齐。
@visibleForTesting
Future<List<ApkBatchItemResult>> Function(
  List<File> files, {
  void Function(int index, int total, ApkInstallProgress progress)? onProgress,
  ApkInstallCancelToken? cancelToken,
})?
debugApkWizardBatchRunner;

const _phaseOrder = [
  ApkInstallPhase.reading,
  ApkInstallPhase.verifying,
  ApkInstallPhase.unpacking,
  ApkInstallPhase.registering,
];

// 经典 Windows 安装器配色（只用于本窗口）。
const _winBody = Color(0xFFECE9D8);
const _winFrame = Color(0xFF0846B4);
const _winText = Color(0xFF1B1B1B);
const _winMuted = Color(0xFF7A7668);
const _winBarBlue = Color(0xFF2B5CAB);
const _winDivider = Color(0xFFACA99B);

class _ApkInstallWizardDialog extends StatefulWidget {
  const _ApkInstallWizardDialog({
    required this.files,
    this.removeSourceOnSuccess = false,
  });

  final List<File> files;
  final bool removeSourceOnSuccess;

  @override
  State<_ApkInstallWizardDialog> createState() =>
      _ApkInstallWizardDialogState();
}

class _ApkInstallWizardDialogState extends State<_ApkInstallWizardDialog> {
  final _token = ApkInstallCancelToken();
  final List<ApkPackagePeek?> _peeks = [];
  final List<ApkBatchItemResult> _results = [];
  int _index = 0;
  ApkInstallPhase? _phase;
  String? _phaseDetail;
  bool _finished = false;
  bool _cancelled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_run());
  }

  Future<void> _run() async {
    final stations = ApkPluginStations.instance;
    final runner = debugApkWizardBatchRunner;
    if (runner == null) {
      for (final file in widget.files) {
        ApkPackagePeek? peek;
        try {
          peek = await stations.peekPackageHeader(file);
        } catch (_) {}
        _peeks.add(peek);
      }
    }
    if (!mounted) return;
    void handleProgress(int index, int total, ApkInstallProgress progress) {
      if (!mounted) return;
      setState(() {
        _index = index;
        _phase = progress.phase;
        _phaseDetail = progress.detail;
      });
    }

    final results = runner != null
        ? await runner(
            widget.files,
            cancelToken: _token,
            onProgress: handleProgress,
          )
        : await stations.installPackagesBatch(
            widget.files,
            cancelToken: _token,
            onProgress: handleProgress,
            removeSourceOnSuccess: widget.removeSourceOnSuccess,
          );
    if (!mounted) return;
    setState(() {
      _results.addAll(results);
      _finished = true;
      _cancelled = results.any((r) => r.cancelled || r.skipped);
      _phase = _cancelled
          ? ApkInstallPhase.cancelled
          : ApkInstallPhase.done;
    });
  }

  String _titleOf(int index) {
    if (index < _peeks.length && _peeks[index] != null) {
      final peek = _peeks[index]!;
      return '${peek.name} ${peek.version}';
    }
    if (index < widget.files.length) {
      return widget.files[index].path.split('/').last;
    }
    return '';
  }

  double get _progressValue {
    final totalUnits = widget.files.length * _phaseOrder.length;
    if (totalUnits == 0) return 0;
    var units = _results.length * _phaseOrder.length;
    if (!_finished && _phase != null) {
      final phaseIndex = _phaseOrder.indexOf(_phase!);
      if (phaseIndex >= 0) units += phaseIndex;
    }
    if (_finished) units = totalUnits;
    return (units / totalUnits).clamp(0.0, 1.0);
  }

  void _onCloseButton() {
    if (_finished) {
      Navigator.pop(context, _results);
    } else {
      _token.cancel();
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.files.length;
    final current = _finished ? total : _index + 1;
    final allOk = _finished && _results.every((r) => r.ok);
    final title = _finished
        ? (_cancelled
              ? '已取消安装'
              : allOk
              ? '安装完成'
              : '安装结束')
        : '正在安装 ${_titleOf(_index)}';
    return PopScope(
      canPop: _finished,
      child: Dialog(
        key: const ValueKey('apk-install-wizard'),
        backgroundColor: Colors.transparent,
        // 弹窗底材必须彻底中性，否则窗体四周露白边：M3 的 Dialog
        // 默认 elevation 24 会给底材叠一层 surfaceTint 半透明白膜
        // （只设 backgroundColor 透明挡不住），且默认形状是 28 半
        // 径圆角、与窗体 8 半径错位，白膜从四角与边缘漏出，还附带
        // 一层与窗体自绘 XP 阴影错位的默认阴影。elevation 归零 +
        // 着色关掉 + 形状对齐窗体圆角，收边完全由窗体自己的边框
        // 与 boxShadow 负责。
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 28, vertical: 24),
        child: Container(
          width: 360,
          decoration: BoxDecoration(
            color: _winBody,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: _winFrame, width: 2),
            boxShadow: const [
              BoxShadow(
                color: Colors.black45,
                blurRadius: 18,
                offset: Offset(3, 5),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _titleBar(title),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (total > 1)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            '第 $current 个／共 $total 个',
                            style: const TextStyle(
                              fontSize: 12,
                              color: _winMuted,
                            ),
                          ),
                        ),
                      _finished ? _summary() : _phaseList(),
                    ],
                  ),
                ),
                _buttonBar(allOk),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 蓝色渐变标题栏：软件图标 + 标题 + 最小化/还原/关闭窗框钮。
  Widget _titleBar(String title) {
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
              key: const ValueKey('apk-wizard-title'),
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
          _windowButton('–', onTap: null),
          const SizedBox(width: 2),
          _windowButton('▢', onTap: null, glyphSize: 9),
          const SizedBox(width: 2),
          _windowButton('✕', onTap: _onCloseButton, close: true),
        ],
      ),
    );
  }

  /// 标题栏窗框钮：最小化/还原是装饰（模态窗无处可去），关闭
  /// 钮红色渐变、真实可用（进行时＝取消、终态＝关窗）。
  Widget _windowButton(
    String glyph, {
    required VoidCallback? onTap,
    bool close = false,
    double glyphSize = 12,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 24,
        height: 21,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: close
                ? const [Color(0xFFF2A08E), Color(0xFFE0653F), Color(0xFFD14E26)]
                : const [Color(0xFF7DB4F5), Color(0xFF4A8FE8), Color(0xFF2B6CD4)],
          ),
          border: Border.all(color: Colors.white70, width: 1),
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          glyph,
          style: TextStyle(
            fontSize: glyphSize,
            fontWeight: FontWeight.w700,
            color: Colors.white,
            height: 1.0,
          ),
        ),
      ),
    );
  }

  /// 底部分隔线 + 右下经典按钮（进行时「取消」，终态「完成/关闭」）。
  Widget _buttonBar(bool allOk) {
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: _winDivider)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          if (!_finished)
            _classicButton(
              key: const ValueKey('apk-wizard-cancel'),
              label: '取消',
              onTap: () => _token.cancel(),
            )
          else
            _classicButton(
              key: const ValueKey('apk-wizard-done'),
              label: allOk ? '完成' : '关闭',
              onTap: () => Navigator.pop(context, _results),
            ),
        ],
      ),
    );
  }

  Widget _classicButton({
    required Key key,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: key,
      onTap: onTap,
      child: Container(
        constraints: const BoxConstraints(minWidth: 88),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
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
          style: const TextStyle(fontSize: 13, color: _winText),
        ),
      ),
    );
  }

  Widget _phaseList() {
    final activeIndex = _phase == null ? 0 : _phaseOrder.indexOf(_phase!);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _phaseOrder.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                if (i < activeIndex)
                  const Icon(Icons.check_circle, color: _winBarBlue, size: 18)
                else if (i == activeIndex)
                  const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _winBarBlue,
                    ),
                  )
                else
                  const Icon(
                    Icons.circle_outlined,
                    color: _winMuted,
                    size: 18,
                  ),
                const SizedBox(width: 10),
                Text(
                  _phaseOrder[i].label,
                  style: TextStyle(
                    fontSize: 14,
                    color: i <= activeIndex ? _winText : _winMuted,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 12),
        // 经典实心进度条：白轨 + 深蓝填充。
        Container(
          key: const ValueKey('apk-wizard-progress'),
          height: 18,
          decoration: BoxDecoration(
            color: Colors.white,
            border: Border.all(color: const Color(0xFF7F7B6E)),
          ),
          child: Align(
            alignment: Alignment.centerLeft,
            child: FractionallySizedBox(
              widthFactor: _progressValue,
              child: Container(color: _winBarBlue),
            ),
          ),
        ),
        if (_phaseDetail != null) ...[
          const SizedBox(height: 8),
          Text(
            _phaseDetail!,
            style: const TextStyle(fontSize: 12, color: _winMuted),
          ),
        ],
      ],
    );
  }

  Widget _summary() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _results.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  _results[i].ok
                      ? Icons.check_circle
                      : _results[i].cancelled || _results[i].skipped
                      ? Icons.remove_circle_outline
                      : Icons.error_outline,
                  color: _results[i].ok ? _winBarBlue : _winMuted,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _resultText(i),
                    style: const TextStyle(fontSize: 13, color: _winText),
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }

  String _resultText(int i) {
    final result = _results[i];
    final name = result.name ?? _titleOf(i);
    if (result.ok) {
      return result.sourceRemoved ? '$name：已装入，源文件已移除' : '$name：已装入';
    }
    if (result.cancelled) return '$name：已取消';
    if (result.skipped) return '$name：未安装';
    return '$name：${result.error ?? '安装失败，请稍后重试'}';
  }
}
