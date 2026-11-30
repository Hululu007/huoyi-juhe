import 'dart:io';

import 'episode_source_cache.dart';
import 'player_tracks.dart';
import 'subtitle_sub_convert.dart';

/// MPV 内核的外挂字幕递交（多内核批）：与 EXO 的「文本 .sub 转
/// SRT 再挂载」（见 subtitle_sub_convert 的 prepareExternalSubtitles）
/// 分流——MPV／libass 自带 MicroDVD／SubViewer／VobSub 解码，字幕
/// 原样递交即可，只做 VobSub 的 .idx 配对改写（与火蚁一期同法）：
/// 本地 .sub 若同目录有同名 .idx，它是 VobSub 位图字幕，递交
/// .idx（mpv 按 idx 索引找同名 .sub 图像流）；没有 .idx 的 .sub
/// 是文本字幕，mpv 自己按内容认格式，原样递交。
///
/// 本地路径判定与 subtitle_sub_convert 的 _localFilePath 同口径。
String? mpvLocalPathOf(String? url) {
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

String _extensionOfUrl(String url) {
  final clean = url.split('?').first.split('#').first;
  final dot = clean.lastIndexOf('.');
  if (dot < 0 || dot == clean.length - 1) return '';
  final slash = clean.lastIndexOf('/');
  if (dot < slash) return '';
  return clean.substring(dot + 1).toLowerCase();
}

/// 一条字幕的生效格式：format 字段优先，空时按地址扩展名认。
String mpvSubtitleFormatOf(ExternalSubtitle sub) {
  final declared = sub.format.trim().toLowerCase();
  if (declared.isNotEmpty) return declared;
  return _extensionOfUrl(sub.url);
}

/// 一条字幕在 MPV 下的递交地址（纯函数，[fileExists] 可注入以便
/// 测试）：本地 .sub 且同名 .idx 在盘上 → 返回 .idx 的 file://
/// 地址；其余（远程 .sub、非 .sub、idx 不在）原样返回。
String mpvSubtitleDeliveryUrl(
  ExternalSubtitle sub, {
  bool Function(String path)? fileExists,
}) {
  if (mpvSubtitleFormatOf(sub) != 'sub') return sub.url;
  final path = mpvLocalPathOf(sub.url);
  if (path == null) return sub.url;
  final idxPath = '${path.substring(0, path.length - 3)}idx';
  final exists = fileExists ?? ((p) => File(p).existsSync());
  if (!exists(idxPath)) return sub.url;
  return Uri.file(idxPath).toString();
}

/// MPV 起播前字幕准备：源自带 subs 逐条做递交改写；视频是本地
/// 文件时扫同目录同名字幕追加（复用 .sub 批的配对判定，.sub
/// 追加项同样过配对改写）。全程 best-effort：任何失败原样返回
/// 源字幕，不挡播放。与 EXO 的 prepareExternalSubtitles 并列，
/// 互不调用——EXO 递交前转 SRT，MPV 递交原文。
Future<List<ExternalSubtitle>> prepareMpvSubtitles(
  EpisodeSource source,
) async {
  try {
    final out = <ExternalSubtitle>[];
    final seen = <String>{};
    for (final sub in source.subs) {
      final delivered = mpvSubtitleDeliveryUrl(sub);
      if (seen.add(delivered)) {
        out.add(
          delivered == sub.url
              ? sub
              : ExternalSubtitle(
                  url: delivered,
                  name: sub.name,
                  lang: sub.lang,
                  format: 'idx',
                ),
        );
      }
    }
    final videoPath = mpvLocalPathOf(source.url);
    if (videoPath != null) {
      for (final sibling in await _mpvSiblingSubtitles(videoPath)) {
        if (seen.add(sibling.url)) out.add(sibling);
      }
    }
    return out;
  } catch (_) {
    return source.subs;
  }
}

Future<List<ExternalSubtitle>> _mpvSiblingSubtitles(String videoPath) async {
  final file = File(videoPath);
  final dir = file.parent;
  if (!await dir.exists()) return const [];
  final names = <String>[];
  await for (final entity in dir.list()) {
    if (entity is File) names.add(entity.path.split('/').last);
  }
  final videoName = videoPath.split('/').last;
  final paired = pairedSubtitleFileNames(videoName, names);
  final out = <ExternalSubtitle>[];
  for (final name in paired) {
    final path = '${dir.path}/$name';
    final sub = ExternalSubtitle(
      url: Uri.file(path).toString(),
      lang: pairedSubtitleLang(name),
      format: name.split('.').last.toLowerCase(),
    );
    final delivered = mpvSubtitleDeliveryUrl(sub);
    out.add(
      delivered == sub.url
          ? sub
          : ExternalSubtitle(url: delivered, lang: sub.lang, format: 'idx'),
    );
  }
  return out;
}
