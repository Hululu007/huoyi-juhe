import 'dart:io';

import 'package:flutter/material.dart';

import 'actress_mytv_bind.dart';
import 'actress_neon.dart';

/// 仅供测试：flutter test 跑在宿主（非安卓）上时
/// [Platform.isAndroid] 恒 false，提醒永不触发；测试置 true
/// 验弹窗、置 false 验不弹，null 回落真平台（与 player_kernel
/// 的 debugPlatformIsAndroidOverride 同口径）。生产代码不许
/// 写它。
bool? debugAllFilesReminderIsAndroidOverride;

/// 「所有文件访问权限」主动提醒（2026-12-01 用户定版）：
/// 需要全部文件访问权限而未授予的场景，App 主动弹窗提醒，
/// 点「获取全部文件权限」直接跳手机系统设置页开权限——不
/// 只等用户自己去数据库管理页找常驻入口（管理页钮与本弹窗
/// 并存，两处调同一个 [ActressMytvBind.requestPermission]）。
///
/// 防骚扰口径：进程内只弹一次（本次启动弹过就不再弹）；下
/// 次启动再撞到缺权限场景可以再提醒。已弹标记在弹窗弹出前
/// 就置位，并发触发不会叠弹。
class AllFilesAccessReminder {
  AllFilesAccessReminder._();

  static bool _shownThisProcess = false;

  /// 本进程是否已弹过（界面/测试观察用）。
  static bool get shownThisProcess => _shownThisProcess;

  /// 仅供测试：重置进程级已弹标记。
  static void debugResetForTest() => _shownThisProcess = false;

  /// 条件满足才弹：安卓 + [needsPermission] 为真 + 本进程
  /// 未弹过。弹了回 true，没弹回 false。
  ///
  /// [requestPermission] 是跳设置页动作的注入接缝（测试用），
  /// 默认走 [ActressMytvBind.instance] 的 requestPermission。
  static Future<bool> maybeShow(
    BuildContext context, {
    required bool needsPermission,
    Future<bool> Function()? requestPermission,
  }) async {
    if (!needsPermission) return false;
    final isAndroid =
        debugAllFilesReminderIsAndroidOverride ?? Platform.isAndroid;
    if (!isAndroid) return false;
    if (_shownThisProcess) return false;
    _shownThisProcess = true;
    final request =
        requestPermission ?? ActressMytvBind.instance.requestPermission;
    var go = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: Neon.surface,
        title: const Text(
          '需要全部文件访问权限',
          style: TextStyle(color: Neon.text),
        ),
        content: const Text(
          '凡人影视还没有「全部文件访问权限」，读不到手机里的 '
          'MYTV/db 文件夹——外置女优库和挂载库都在那里。'
          '点「获取全部文件权限」会跳到手机系统设置页，'
          '给凡人影视打开这个权限后，MYTV/db 就能直接读，'
          '不用每次单独选文件夹授权。',
          style: TextStyle(color: Neon.textDim),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('暂不'),
          ),
          TextButton(
            key: const ValueKey('all-files-reminder-go'),
            onPressed: () {
              go = true;
              Navigator.of(dialogContext).pop();
            },
            child: const Text(
              '获取全部文件权限',
              style: TextStyle(color: Neon.cyan),
            ),
          ),
        ],
      ),
    );
    if (!go) return true;
    final opened = await request();
    if (!opened && context.mounted) {
      // 设置页打不开不许静默：给手动路径（与导入失败话术、
      // 管理页钮的打不开文案同口径）。
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            '系统设置页打不开：请手动到 系统设置 → 应用 → '
            '凡人影视 → 权限 里打开「所有文件访问权限」',
          ),
        ),
      );
    }
    return true;
  }
}
