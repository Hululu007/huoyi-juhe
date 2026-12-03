/// 女优库数据库分发包口径（2026-12-03 数据库市场一键下载导入批）。
///
/// 官方瘦身库（slim3）打成 data 类数据包上架插件仓库，市场里
/// 点一下就后台下载＋自动导入，不再经 TG 拿文件、手动选文件。
/// 本文件只放常量：装载器白名单（apk_plugin_stations）与市场
/// 任务（actress_db_market）共用，单独成文免得两边互相 import
/// 成环。
class ActressDbPackage {
  ActressDbPackage._();

  /// 数据包 id（与女优库索引数据包 com.fanren.plugin.data.
  /// actress_index 并列、类目分开：那个是「数据」，这个是
  /// 「数据库」）。
  static const String packageId = 'com.fanren.plugin.data.actress_db';

  /// 包内载荷文件名：slim3 的 .db.gz 原名（导入分发按 .db.gz
  /// 认库，名字不影响判定、留原名便于对账）。
  static const String payloadFileName = 'actress_library_slim.db.gz';

  /// 本包内库自报的 library_version（schema_meta）：市场卡面
  /// 的「已导入」判定拿激活记录里的这个值与索引条目 version
  /// 对照。
  static const String libraryVersion = '20261129slim3';
}
