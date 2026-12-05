import 'dart:async';

import 'package:flutter/material.dart';

import '../services/external_file_intake.dart';
import 'series_detail/moyi_detail_theme.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';

/// 外部打开导入的呈现协调（导入核查第二卷）：把原生层送来的
/// 文件（冷启动兜底取＋运行中推送两路）排队逐个交给
/// [ExternalFileIntakeService] 分流落账，并给用户一次中文结果
/// （进度框＋结果框，与切站弹窗导入流同款深色框面）。
///
/// 去重口径收在这里一处：同一个本地路径在本进程里只处理一次
/// （冷启动时推送与兜底取可能拿到同一份），处理完通知原生侧
/// 清待处理项。绑定在主程序根组件首帧后做一次（main.dart），
/// 绑定本身幂等，重复调用直接返回。
class ExternalIntakePresenter {
  ExternalIntakePresenter._();

  static final ExternalIntakePresenter instance =
      ExternalIntakePresenter._();

  GlobalKey<NavigatorState>? _navigatorKey;
  final Set<String> _handledKeys = <String>{};
  final List<Map<String, dynamic>> _queue = <Map<String, dynamic>>[];
  bool _draining = false;

  /// 绑定导航键并接上两路来源：原生推送（运行中点开文件）与
  /// 启动兜底取（冷启动点开文件拉起 App）。非安卓环境两路都
  /// 自然静默。
  void bind(GlobalKey<NavigatorState> navigatorKey) {
    if (_navigatorKey != null) return;
    _navigatorKey = navigatorKey;
    ExternalFileIntakeChannel.setPushHandler(_enqueue);
    unawaited(_takePending());
  }

  Future<void> _takePending() async {
    final payload = await ExternalFileIntakeChannel.takePendingFile();
    if (payload != null) _enqueue(payload);
  }

  void _enqueue(Map<String, dynamic> payload) {
    // 去重键：本地路径优先（同一文件两路送达时路径相同）；
    // 读取失败的推送没有路径，用原名＋错误兜底成键。
    final key =
        (payload['path'] as String?) ??
        'error:${payload['name'] ?? ''}:${payload['error'] ?? ''}';
    if (!_handledKeys.add(key)) return;
    _queue.add(payload);
    unawaited(_drain());
  }

  Future<void> _drain() async {
    if (_draining) return;
    _draining = true;
    try {
      while (_queue.isNotEmpty) {
        final payload = _queue.removeAt(0);
        try {
          await _present(payload);
        } finally {
          await ExternalFileIntakeChannel.clearPendingFile();
        }
      }
    } finally {
      _draining = false;
    }
  }

  Future<void> _present(Map<String, dynamic> payload) async {
    final context = await _waitForContext();
    if (context == null) return;
    final name = (payload['name'] as String?) ?? '外部文件';
    final path = payload['path'] as String?;
    final readError = payload['error'] as String?;
    final ExternalIntakeResult result;
    if (path == null || readError != null) {
      result = ExternalIntakeResult(
        fileName: name,
        ok: false,
        message: readError ?? '读取外部文件失败',
      );
    } else {
      final navigator = Navigator.of(context);
      unawaited(
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => XpAlertDialog(
            key: const ValueKey('external-intake-progress-dialog'),
            backgroundColor: moyiSheetFill,
            content: Row(
              children: [
                const CircularProgressIndicator(color: moyiCyan),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    '正在导入：$name',
                    style: const TextStyle(color: Colors.white, fontSize: 14),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      try {
        result = await ExternalFileIntakeService.instance.importFile(
          name: name,
          path: path,
        );
      } finally {
        navigator.pop();
      }
    }
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('external-intake-result-dialog'),
        backgroundColor: moyiSheetFill,
        title: Text(
          result.ok ? '导入完成' : '导入失败',
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Text(
          '文件：${result.fileName}\n${result.message}',
          style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
        ),
        actions: [
          TextButton(
            key: const ValueKey('external-intake-result-ok'),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了', style: TextStyle(color: moyiGold)),
          ),
        ],
      ),
    );
  }

  /// 等导航键有上下文（冷启动首帧前后推送可能先到）：最多
  /// 等约 10 秒，等不到就放弃这次呈现（文件不重复处理，
  /// 待处理项仍会被清掉，避免下次启动又弹同一份）。
  Future<BuildContext?> _waitForContext() async {
    for (var i = 0; i < 50; i++) {
      final context = _navigatorKey?.currentContext;
      if (context != null) return context;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return null;
  }
}
