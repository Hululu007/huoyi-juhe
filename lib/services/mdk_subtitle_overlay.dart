import 'dart:io';

import 'player_tracks.dart';
import 'subtitle_sub_convert.dart';

/// MDK 页的外挂字幕叠加（第三内核批）：video_player 播放面不暴露
/// 外挂字幕挂载口，MDK 页改走「页内叠加渲染」——起播前用与 EXO
/// 同一条预处理链（prepareExternalSubtitles：文本 .sub 转 SRT、
/// 本地同名配对）拿到字幕，再把 SRT／WebVTT 解析成时间条，按播
/// 放位置在画面底部叠加当前台词。ASS／SSA／TTML 的样式化字幕这
/// 条路渲染不了，选单里会如实提示、建议切 EXO／MPV（见报告能
/// 力差表）；内嵌字幕轨 video_player 不枚举，同样不在本页范围。

/// 这条叠加路能渲染的格式（预处理后 .sub 已变 srt，按 format
/// 字段判、缺失时按扩展名兜底）。
bool mdkOverlaySubtitleSupported(ExternalSubtitle sub) {
  final format = sub.format.toLowerCase();
  if (format.isNotEmpty) return format == 'srt' || format == 'vtt';
  final url = sub.url.toLowerCase();
  return url.endsWith('.srt') || url.endsWith('.vtt');
}

final RegExp _stampPattern = RegExp(
  r'(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{1,3})',
);

Duration? _parseStamp(String text) {
  final match = _stampPattern.firstMatch(text.trim());
  if (match == null) return null;
  final hours = int.parse(match.group(1) ?? '0');
  final minutes = int.parse(match.group(2)!);
  final seconds = int.parse(match.group(3)!);
  final fraction = match.group(4)!.padRight(3, '0');
  return Duration(
    hours: hours,
    minutes: minutes,
    seconds: seconds,
    milliseconds: int.parse(fraction),
  );
}

/// SRT／WebVTT 文本 → 时间条：按空行分块，块内找 `-->` 时间行，
/// 其余行拼台词（去掉 HTML 样式标签）。全程宽容：坏块跳过、不抛。
List<SubCue> parseTimedTextCues(String content) {
  final normalized = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  final cues = <SubCue>[];
  for (final block in normalized.split('\n\n')) {
    final lines = block
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList();
    if (lines.isEmpty) continue;
    final stampIndex = lines.indexWhere((line) => line.contains('-->'));
    if (stampIndex < 0) continue;
    final parts = lines[stampIndex].split('-->');
    if (parts.length < 2) continue;
    final start = _parseStamp(parts[0]);
    // VTT 的结束戳后面可能跟位置参数（如 position:50%），只取首段。
    final end = _parseStamp(parts[1].trim().split(RegExp(r'\s+')).first);
    if (start == null || end == null || end <= start) continue;
    final text = lines
        .sublist(stampIndex + 1)
        .join('\n')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .trim();
    if (text.isEmpty) continue;
    cues.add(SubCue(start: start, end: end, text: text));
  }
  cues.sort((a, b) => a.start.compareTo(b.start));
  return cues;
}

/// 当前时刻命中的台词（二分查已排序的时间条）；无命中回 null。
SubCue? subtitleCueAt(List<SubCue> cues, Duration position) {
  var lo = 0;
  var hi = cues.length - 1;
  var candidate = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (cues[mid].start <= position) {
      candidate = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }
  if (candidate < 0) return null;
  final cue = cues[candidate];
  return position < cue.end ? cue : null;
}

/// 取回一条字幕并解析成时间条：本地文件直读、远程走 HTTP；解码
/// 与 .sub 转换同一套（UTF-8 优先、GBK 回落）。失败回 null，不抛。
Future<List<SubCue>?> loadMdkOverlayCues(ExternalSubtitle sub) async {
  try {
    final bytes = await _readSubtitleBytes(sub.url);
    if (bytes == null || bytes.isEmpty) return null;
    final cues = parseTimedTextCues(decodeSubText(bytes));
    return cues.isEmpty ? null : cues;
  } catch (_) {
    return null;
  }
}

Future<List<int>?> _readSubtitleBytes(String url) async {
  String? localPath;
  final uri = Uri.tryParse(url);
  if (uri != null && uri.scheme == 'file') {
    try {
      localPath = uri.toFilePath();
    } catch (_) {
      localPath = null;
    }
  } else if (uri != null && uri.scheme.isEmpty && url.startsWith('/')) {
    localPath = url;
  }
  if (localPath != null) {
    final file = File(localPath);
    return await file.exists() ? file.readAsBytes() : null;
  }
  if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
    return null;
  }
  final client = HttpClient();
  try {
    final request = await client.getUrl(uri);
    final response = await request.close();
    if (response.statusCode < 200 || response.statusCode >= 300) return null;
    return await response.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
  } finally {
    client.close();
  }
}
