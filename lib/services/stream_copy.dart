import 'dart:io';

/// 流式拷贝被取消（调用方置了取消口径）：目标半截文件已删，
/// 调用方按「已取消」收尾，不当失败报错。
class StreamCopyCancelled implements Exception {
  const StreamCopyCancelled();
}

/// 流式分块拷贝（导入落槽专用，2026-12-01 导入闪退修复批）：
/// 源文件再大也只按块过——源流给的块若超过 [chunkSize] 再切
/// 细，保证单次驻留内存有界，整文件永不入内存（对照旧路：
/// file_selector 选文件时整本读入、GB 级文件点选即撑死进
/// 程，见 actress_db_import 的类注释实证）。
///
/// - [onProgress] 每过一块报一次累计字节（增量恒 ≤
///   [chunkSize]，测试据此断言读取有界）；
/// - [isCancelled] 在块间检查，取消即关流、删半截目标、抛
///   [StreamCopyCancelled]；
/// - 任何失败同样删半截目标再抛原异常：落槽目录里不留残件。
Future<int> copyFileStreaming(
  String sourcePath,
  String destPath, {
  int chunkSize = 1024 * 1024,
  void Function(int copiedBytes)? onProgress,
  bool Function()? isCancelled,
}) async {
  final source = File(sourcePath);
  final dest = File(destPath);
  await dest.parent.create(recursive: true);
  final sink = dest.openWrite();
  var total = 0;
  try {
    await for (final chunk in source.openRead()) {
      var offset = 0;
      while (offset < chunk.length) {
        if (isCancelled?.call() == true) {
          throw const StreamCopyCancelled();
        }
        final end = offset + chunkSize > chunk.length
            ? chunk.length
            : offset + chunkSize;
        sink.add(chunk.sublist(offset, end));
        total += end - offset;
        offset = end;
        onProgress?.call(total);
      }
    }
    await sink.flush();
    await sink.close();
  } catch (_) {
    try {
      await sink.close();
    } catch (_) {}
    try {
      if (await dest.exists()) await dest.delete();
    } catch (_) {}
    rethrow;
  }
  return total;
}
