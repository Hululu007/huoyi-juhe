import 'dart:io';

import 'public_folder.dart';

/// 站点打开失败的真机定点日志（2026-11-30 真机三报修复批）。
///
/// 背景：内置站「该站源当前不可用」在真机（鸿蒙容器）反复出
/// 现、桌面全链却通过，失败卡只给一句兜底话，靠截图定不了
/// 点。本日志把每次「客户端取不到」的具体原因（哪一道门拒
/// 绝、站名、站 id、登记形态、缺失字段/文件）追加写到公开目
/// 录 MYTV/db/site_open_debug.log，用户下次截图或把文件发回
/// 来就能定点。与 [ImportDebugLog] 同口径：写日志永不抛错、
/// 永不挡打开主流程；追加式（不清空），单文件超过约 256KB
/// 时从头重写，防长期膨胀。
class SiteOpenDebugLog {
  SiteOpenDebugLog._();

  /// 日志文件名（MYTV/db 下）。
  static const fileName = 'site_open_debug.log';

  /// 给用户看的路径提示（失败卡/文案用）。
  static const pathHintZh = 'MYTV/db/site_open_debug.log';

  /// MYTV/db 目录解析（测试可注入；生产走 PublicFolder 根目
  /// 录下 MYTV/db，与 ImportDebugLog 同口径）。
  static Future<Directory> Function()? directoryResolver;

  static Future<File?> _file() async {
    try {
      final resolver = directoryResolver;
      final dir = resolver != null
          ? await resolver()
          : Directory('${await PublicFolder.publicRoot()}/MYTV/db');
      await dir.create(recursive: true);
      return File('${dir.path}/$fileName');
    } catch (_) {
      return null;
    }
  }

  /// 记一条打开失败：时间、站 id、站名、具体中文原因。
  static Future<void> record({
    required String siteId,
    required String siteName,
    required String reasonZh,
  }) async {
    final file = await _file();
    if (file == null) return;
    try {
      final line =
          '${DateTime.now().toIso8601String()} 站点打开失败 '
          'id=$siteId 名称=$siteName 原因=$reasonZh\n';
      var append = true;
      try {
        if (await file.exists() && await file.length() > 256 * 1024) {
          append = false;
        }
      } catch (_) {}
      if (append) {
        await file.writeAsString(line, mode: FileMode.append);
      } else {
        await file.writeAsString(
          '凡人修仙站点打开失败定点日志（超限重写）\n$line',
        );
      }
    } catch (_) {}
  }
}
