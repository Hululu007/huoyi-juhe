import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

import 'actress_mytv_bind.dart' show ActressMytvBind, iosActressDirName;

/// 演员库内部工作库文件名（2026-11-25 用户令：只留.sql 导入）。
///
/// 文件名沿用老的 `女优库.db`。
const actressWorkingDbFileName = '女优库.db';

/// 内部工作库路径：导入落点与全部读库方的唯一共同出处。
///
/// 此前本函数返回 documents
/// 根目录下的 `女优库.db`，而导入链（ActressDbImport 经
/// ActressDbSource.importedDbPath）一直把库落到 documents 的
/// `actress/` 子目录里（即 [ActressMytvBind.iosDbPath]，导入槽
/// 的固定落点）——导入写一处、读库找另一处：管理页按导入槽
/// 报「导入成功 510653 部」，读库层却在根目录找不到文件，名
/// 单/详情/女优库主页一律报「还没有导入数据库」，女优库本地
/// 列表恒空（真机三报第 2/4 件的共同根因）。整搬前读库层走
/// ActressDbSource.effectiveDbPath（即导入槽路径），整搬时新
/// 造本函数漏了 `actress/` 子目录。此后本函数直接委托导入槽
/// 的同一解析，两边永远同路，不许再各算各的。
Future<String> actressWorkingDbPath() async {
try {
return await ActressMytvBind.instance.iosDbPath();
} catch (_) {
// 绑定层异常时的兜底：按同一口径手工拼（documents/actress/
// 女优库.db），目录建好；再失败回系统临时目录同相对路径，
// 只作路径兜底，导入器会在换库前校验、写不进去会报换库
// 失败，不会静默落错地方。
try {
final docs = await getApplicationDocumentsDirectory();
final dir = Directory(path.join(docs.path, iosActressDirName));
await dir.create(recursive: true);
return path.join(dir.path, actressWorkingDbFileName);
} catch (_) {
return path.join(
Directory.systemTemp.path,
iosActressDirName,
actressWorkingDbFileName,
);
}
}
}
