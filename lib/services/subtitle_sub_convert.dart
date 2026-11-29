// .sub 字幕支持（Yumilo 逆向 B 档吸收）：凡人宿主是 ExoPlayer
// （Media3），没有 MicroDVD／SubViewer 解析器、更没有 VobSub
// 解析器，所以文本 .sub 在 Dart 侧解析转 SRT、落缓存文件后走
// 现行 srt 外挂挂载口；VobSub 只识别、只给结论，不硬塞。
//
// 分层：纯逻辑（识别／解析／转 SRT／同名配对判定）不碰 IO，
// 可单测；IO 胶水（取字节／写缓存／扫同目录）在文件后半段，
// 全程 best-effort，任何失败都不挡播放。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'gbk_codec.dart';
import 'player_tracks.dart';

/// 一条字幕 cue（解析中间形）。
class SubCue {
  const SubCue({required this.start, required this.end, required this.text});

  final Duration start;
  final Duration end;
  final String text;
}

enum SubFileKind {
  /// MicroDVD：{帧起}{帧止}台词。
  microDvd,

  /// SubViewer：时间戳行＋台词行。
  subViewer,

  /// VobSub：.sub 本体是 MPEG-PS 位图字幕流（配 .idx）。
  vobSub,

  unknown,
}

/// 转换结果：成功时 [srt] 非空；失败时 [errorZh] 是中文原因。
class SubConvertResult {
  const SubConvertResult({required this.kind, this.srt, this.errorZh});

  final SubFileKind kind;
  final String? srt;
  final String? errorZh;

  bool get ok => srt != null;
}

const String vobSubUnsupportedZh =
    '这是 VobSub 位图字幕（.idx+.sub），当前播放器无法直接解码';
const String unknownSubZh = '字幕文件格式无法识别';
const String emptySubZh = '字幕文件里没有可用的字幕条目';

/// 文本解码：严格 UTF-8 优先，失败回落 GBK（中文 .sub 常见
/// GBK 且不带声明）；再不行宽容 UTF-8 兜底，不抛。
String decodeSubText(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    try {
      return gbkDecode(bytes);
    } catch (_) {
      return utf8.decode(bytes, allowMalformed: true);
    }
  }
}

bool _startsWithPackHeader(List<int> bytes) {
  if (bytes.length < 4) return false;
  // MPEG-PS pack header 00 00 01 BA 或私有流 00 00 01 BD。
  return bytes[0] == 0 &&
      bytes[1] == 0 &&
      bytes[2] == 1 &&
      (bytes[3] == 0xBA || bytes[3] == 0xBD);
}

final RegExp _microDvdLine = RegExp(r'^\{(\d+)\}\{(\d+)\}(.*)$');
final RegExp _subViewerStamp = RegExp(
  r'^(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})\s*,\s*'
  r'(\d{1,2}):(\d{2}):(\d{2})[.,](\d{1,3})\s*$',
);

/// 只看内容判型，不看扩展名：VobSub 靠二进制头，文本两式靠
/// 首个有效行的形状。
SubFileKind detectSubFileKind(List<int> bytes) {
  if (_startsWithPackHeader(bytes)) return SubFileKind.vobSub;
  final text = decodeSubText(bytes);
  for (final raw in text.split(RegExp(r'\r\n|\r|\n'))) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (_microDvdLine.hasMatch(line)) return SubFileKind.microDvd;
    if (_subViewerStamp.hasMatch(line)) return SubFileKind.subViewer;
    // 头几行是 SubViewer 的 [INFORMATION] 块时继续往下找时间戳行。
    if (line.startsWith('[')) continue;
    return SubFileKind.unknown;
  }
  return SubFileKind.unknown;
}

/// MicroDVD 帧号转时间用的帧率：文件首行 {1}{1}25.000 式声明
/// 优先，否则 [defaultFps]（25 是 MicroDVD 生态的通行缺省）。
List<SubCue> parseMicroDvdSub(String text, {double defaultFps = 25}) {
  var fps = defaultFps;
  final cues = <SubCue>[];
  for (final raw in text.split(RegExp(r'\r\n|\r|\n'))) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    final match = _microDvdLine.firstMatch(line);
    if (match == null) continue;
    final startFrame = int.parse(match.group(1)!);
    final endFrame = int.parse(match.group(2)!);
    var body = match.group(3)!;
    // {1}{1}fps 声明行：起止都是 1 且正文是纯数字。
    if (startFrame == 1 && endFrame == 1) {
      final declared = double.tryParse(body.trim());
      if (declared != null && declared > 0) {
        fps = declared;
        continue;
      }
    }
    body = _microDvdText(body);
    if (body.isEmpty) continue;
    cues.add(
      SubCue(
        start: _framesToDuration(startFrame, fps),
        end: _framesToDuration(endFrame, fps),
        text: body,
      ),
    );
  }
  return cues;
}

Duration _framesToDuration(int frames, double fps) =>
    Duration(milliseconds: (frames * 1000 / fps).round());

/// MicroDVD 行内样式：{y:i} 斜体、{y:b} 粗体作用于整行正文，
/// 其余 {…} 控制码剥掉；`|` 是换行。
String _microDvdText(String body) {
  var italic = false;
  var bold = false;
  var text = body.replaceAllMapped(RegExp(r'\{([^}]*)\}'), (match) {
    final code = match.group(1)!.toLowerCase();
    if (code == 'y:i') italic = true;
    if (code == 'y:b') bold = true;
    return '';
  });
  text = text.replaceAll('|', '\n').trim();
  if (text.isEmpty) return '';
  if (bold) text = '<b>$text</b>';
  if (italic) text = '<i>$text</i>';
  return text;
}

/// SubViewer：跳过 [INFORMATION]／[SUBTITLE] 头块，时间戳行
/// 之后到空行（或下一时间戳行）为止的文本行是台词，[br] 换行。
List<SubCue> parseSubViewerSub(String text) {
  final cues = <SubCue>[];
  final lines = text.split(RegExp(r'\r\n|\r|\n'));
  var i = 0;
  while (i < lines.length) {
    final match = _subViewerStamp.firstMatch(lines[i].trim());
    if (match == null) {
      i++;
      continue;
    }
    final start = _stampDuration(match, 1);
    final end = _stampDuration(match, 5);
    final body = <String>[];
    i++;
    while (i < lines.length) {
      final line = lines[i];
      if (line.trim().isEmpty) {
        i++;
        break;
      }
      if (_subViewerStamp.hasMatch(line.trim())) break;
      body.add(line.trim());
      i++;
    }
    final joined = body
        .join('\n')
        .replaceAll(RegExp(r'\[br\]', caseSensitive: false), '\n')
        .trim();
    if (joined.isNotEmpty) {
      cues.add(SubCue(start: start, end: end, text: joined));
    }
  }
  return cues;
}

Duration _stampDuration(RegExpMatch match, int firstGroup) {
  int part(int offset) => int.parse(match.group(firstGroup + offset)!);
  final fraction = match.group(firstGroup + 3)!.padRight(3, '0');
  return Duration(
    hours: part(0),
    minutes: part(1),
    seconds: part(2),
    milliseconds: int.parse(fraction),
  );
}

/// cues → SRT 文本：序号从 1 起，时间 HH:MM:SS,mmm；end 不晚于
/// start 的条目把 end 顺延 500ms（不丢条目），文本为空的跳过。
String subCuesToSrt(List<SubCue> cues) {
  final out = StringBuffer();
  var index = 0;
  for (final cue in cues) {
    final text = cue.text.trim();
    if (text.isEmpty) continue;
    var end = cue.end;
    if (end <= cue.start) end = cue.start + const Duration(milliseconds: 500);
    index++;
    out
      ..writeln(index)
      ..writeln('${_srtStamp(cue.start)} --> ${_srtStamp(end)}')
      ..writeln(text)
      ..writeln();
  }
  return out.toString();
}

String _srtStamp(Duration d) {
  String two(int v) => v.toString().padLeft(2, '0');
  final ms = d.inMilliseconds % 1000;
  return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)},'
      '${ms.toString().padLeft(3, '0')}';
}

/// 字节 → SRT 全链：判型 → 解析 → 转写。全程不抛，失败给中文
/// 原因（VobSub 明确告知解不了，不假装成功）。
SubConvertResult convertSubBytesToSrt(List<int> bytes) {
  final kind = detectSubFileKind(bytes);
  switch (kind) {
    case SubFileKind.vobSub:
      return const SubConvertResult(
        kind: SubFileKind.vobSub,
        errorZh: vobSubUnsupportedZh,
      );
    case SubFileKind.unknown:
      return const SubConvertResult(
        kind: SubFileKind.unknown,
        errorZh: unknownSubZh,
      );
    case SubFileKind.microDvd:
      final cues = parseMicroDvdSub(decodeSubText(bytes));
      return _finish(SubFileKind.microDvd, cues);
    case SubFileKind.subViewer:
      final cues = parseSubViewerSub(decodeSubText(bytes));
      return _finish(SubFileKind.subViewer, cues);
  }
}

SubConvertResult _finish(SubFileKind kind, List<SubCue> cues) {
  if (cues.isEmpty) {
    return SubConvertResult(kind: kind, errorZh: emptySubZh);
  }
  return SubConvertResult(kind: kind, srt: subCuesToSrt(cues));
}

// ── 同名配对（纯判定） ──────────────────────────────────────

/// 可配对的字幕扩展名（与外挂白名单同口径，含本批新增 sub）。
const Set<String> pairedSubtitleExtensions = <String>{
  'sub',
  'srt',
  'ass',
  'ssa',
  'vtt',
  'ttml',
};

/// 语言段认这些（剥掉后与视频基名比对）：双三字母码与常见
/// 中文写法。发布标签式文件名满是点号，所以只剥「最后一段」
/// 且必须在此表内，不会误伤 `Movie.2024.WEB-DL` 的基名。
const Set<String> _subtitleLangSegments = <String>{
  'zh', 'chi', 'zho', 'chs', 'cht', 'cn', 'sc', 'tc', 'en', 'eng',
  'ja', 'jpn', 'ko', 'kor',
  '简体', '繁体', '中文', '中字', '简中', '繁中', '双语',
};

String _fileNameOf(String path) {
  final normalized = path.replaceAll('\\', '/');
  final slash = normalized.lastIndexOf('/');
  return slash >= 0 ? normalized.substring(slash + 1) : normalized;
}

String _stripExtension(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot > 0 ? fileName.substring(0, dot) : fileName;
}

String _extensionOf(String fileName) {
  final dot = fileName.lastIndexOf('.');
  return dot > 0 && dot < fileName.length - 1
      ? fileName.substring(dot + 1).toLowerCase()
      : '';
}

/// 字幕基名归一：剥扩展名，再剥一段语言后缀（若有）。
String subtitleBaseKey(String fileName) {
  var base = _stripExtension(fileName);
  final dot = base.lastIndexOf('.');
  if (dot > 0) {
    final segment = base.substring(dot + 1).toLowerCase();
    if (_subtitleLangSegments.contains(segment)) {
      base = base.substring(0, dot);
    }
  }
  return base.toLowerCase();
}

/// 视频基名（只剥扩展名）。
String videoBaseKey(String fileName) => _stripExtension(fileName).toLowerCase();

/// 同目录配对判定：[siblingNames] 里与 [videoFileName] 同基名
/// （字幕侧容忍一段语言后缀）的字幕文件名，保输入序返回。
List<String> pairedSubtitleFileNames(
  String videoFileName,
  Iterable<String> siblingNames,
) {
  final videoKey = videoBaseKey(videoFileName);
  final out = <String>[];
  for (final name in siblingNames) {
    if (!pairedSubtitleExtensions.contains(_extensionOf(name))) continue;
    if (subtitleBaseKey(name) == videoKey) out.add(name);
  }
  return out;
}

/// 配对字幕的语言猜测（只给默认挂载偏好用）：语言段在表内时
/// 中文类归 zh，其余原样；没有语言段返回空串。
String pairedSubtitleLang(String fileName) {
  final base = _stripExtension(fileName);
  final dot = base.lastIndexOf('.');
  if (dot <= 0) return '';
  final segment = base.substring(dot + 1).toLowerCase();
  if (!_subtitleLangSegments.contains(segment)) return '';
  const zhSegments = <String>{
    'zh', 'chi', 'zho', 'chs', 'cht', 'cn', 'sc', 'tc',
    '简体', '繁体', '中文', '中字', '简中', '繁中', '双语',
  };
  return zhSegments.contains(segment) ? 'zh' : segment;
}

// ── IO 胶水：转换落缓存＋同名配对，起播前预处理 ────────────

/// 起播前字幕预处理：①subs 里的文本 .sub 取回字节、转 SRT 落
/// 缓存、以 srt 挂载（VobSub／坏文件丢弃并记 [onNote]）；
/// ②[videoUrl] 是本地文件时扫同目录同名字幕自动配对追加。
/// 全程 best-effort：整体失败原样返回 [subs]，不挡播放。
/// 不做跨调用记忆化：调用方（取源层）本身有缓存，且挂起的
/// future 跨测试／跨页面复用有悬挂风险，转换本身开销不大。
Future<List<ExternalSubtitle>> prepareExternalSubtitles(
  List<ExternalSubtitle> subs, {
  String? videoUrl,
  void Function(String note)? onNote,
}) => _prepareExternalSubtitles(subs, videoUrl, onNote);

Future<List<ExternalSubtitle>> _prepareExternalSubtitles(
  List<ExternalSubtitle> subs,
  String? videoUrl,
  void Function(String note)? onNote,
) async {
  try {
    final out = <ExternalSubtitle>[];
    final seen = <String>{};
    for (final sub in subs) {
      final resolved = sub.format.toLowerCase() == 'sub'
          ? await _convertOne(sub, onNote)
          : sub;
      if (resolved != null && seen.add(resolved.url)) out.add(resolved);
    }
    final localPath = _localFilePath(videoUrl);
    if (localPath != null) {
      for (final sibling in await _siblingSubtitles(localPath, onNote)) {
        if (seen.add(sibling.url)) out.add(sibling);
      }
    }
    return out;
  } catch (_) {
    return subs;
  }
}

String? _localFilePath(String? url) {
  if (url == null || url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri != null && uri.scheme == 'file') {
    try {
      return uri.toFilePath();
    } catch (_) {
      return null;
    }
  }
  if (uri != null && uri.scheme.isEmpty && url.startsWith('/')) return url;
  return null;
}

Future<List<int>?> _readSubtitleBytes(String url) async {
  final local = _localFilePath(url);
  if (local != null) {
    final file = File(local);
    return await file.exists() ? file.readAsBytes() : null;
  }
  final uri = Uri.tryParse(url);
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
    client.close(force: true);
  }
}

Future<Directory> _subtitleCacheDir() async {
  final temp = await getTemporaryDirectory();
  final dir = Directory('${temp.path}/subtitles_srt');
  if (!await dir.exists()) await dir.create(recursive: true);
  return dir;
}

/// 一条 .sub → 缓存 SRT 的 ExternalSubtitle；解不了返回 null
/// 并把中文原因交给 [onNote]（调用方决定是否给用户看）。
Future<ExternalSubtitle?> _convertOne(
  ExternalSubtitle sub,
  void Function(String note)? onNote,
) async {
  try {
    final bytes = await _readSubtitleBytes(sub.url);
    if (bytes == null) {
      onNote?.call('字幕下载失败，已跳过：${sub.label}');
      return null;
    }
    final result = convertSubBytesToSrt(bytes);
    if (!result.ok) {
      onNote?.call('${sub.label}：${result.errorZh}');
      return null;
    }
    final dir = await _subtitleCacheDir();
    final name = 'sub_${sub.url.hashCode.toUnsigned(32).toRadixString(16)}'
        '_${bytes.length}.srt';
    final file = File('${dir.path}/$name');
    if (!await file.exists()) await file.writeAsString(result.srt!);
    return ExternalSubtitle(
      url: Uri.file(file.path).toString(),
      name: sub.name,
      lang: sub.lang,
      format: 'srt',
    );
  } catch (_) {
    onNote?.call('字幕处理失败，已跳过：${sub.label}');
    return null;
  }
}

/// 本地视频同目录同名字幕：.sub 走转换，其余格式直接挂载。
Future<List<ExternalSubtitle>> _siblingSubtitles(
  String videoPath,
  void Function(String note)? onNote,
) async {
  final out = <ExternalSubtitle>[];
  try {
    final videoFile = File(videoPath);
    if (!await videoFile.exists()) return out;
    final dir = videoFile.parent;
    final names = <String>[];
    await for (final entity in dir.list()) {
      if (entity is File) names.add(_fileNameOf(entity.path));
    }
    final videoName = _fileNameOf(videoPath);
    for (final name in pairedSubtitleFileNames(videoName, names)) {
      final path = '${dir.path}/$name';
      final format = _extensionOf(name);
      final lang = pairedSubtitleLang(name);
      if (format == 'sub') {
        final converted = await _convertOne(
          ExternalSubtitle(
            url: Uri.file(path).toString(),
            name: name,
            lang: lang,
            format: 'sub',
          ),
          onNote,
        );
        if (converted != null) out.add(converted);
      } else {
        out.add(
          ExternalSubtitle(
            url: Uri.file(path).toString(),
            name: name,
            lang: lang,
            format: format,
          ),
        );
      }
    }
  } catch (_) {
    // 配对是锦上添花，扫目录失败静默。
  }
  return out;
}
