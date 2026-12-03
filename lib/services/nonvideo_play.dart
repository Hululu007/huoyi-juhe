import 'dart:convert';

import 'package:http/http.dart' as http;

enum PlayUrlKind { video, novel, pics, audio }

class NovelPayload {
  const NovelPayload({required this.title, required this.content});

  final String title;
  final String content;
}

PlayUrlKind classifyPlayUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.startsWith('novel://')) return PlayUrlKind.novel;
  if (trimmed.startsWith('pics://')) return PlayUrlKind.pics;
  if (isAudioUrl(trimmed)) return PlayUrlKind.audio;
  return PlayUrlKind.video;
}

bool isAudioUrl(String url) {
  final path = url.split('?').first.split('#').first.toLowerCase();
  const extensions = ['.mp3', '.m4a', '.aac', '.flac', '.ogg', '.opus', '.wav'];
  return extensions.any(path.endsWith);
}

NovelPayload parseNovelPayload(String url) {
  final raw = url.trim().substring('novel://'.length);
  final decoded = jsonDecode(raw);
  if (decoded is! Map<String, dynamic>) {
    throw StateError('小说内容不是合法的 JSON 对象');
  }
  return NovelPayload(
    title: '${decoded['title'] ?? ''}',
    content: '${decoded['content'] ?? ''}',
  );
}

List<String> parsePicsUrls(String url) {
  final raw = url.trim().substring('pics://'.length);
  return raw.split('&&').map((part) => part.trim()).where((part) => part.isNotEmpty).toList();
}

/// 声明类型感知分流（2026-12-03 三区第三方源适配）：站点登记类型
/// （登记行 contentType 或核心阅读站类型，'novel'/'comic'/'audio'）
/// 已知时优先于地址形态——听书站回 m3u8/无扩展名直链、小说站回
/// http 正文、漫画站回图片列时，只看地址形态会被判成 video 送进
/// 视频播放器，原生阅读/播放面进不去。显式契约形态（novel://、
/// pics://）恒优先于声明（数据自带类型标记，不被登记覆盖）；
/// 声明为空（mixed/视频/未知站）时与 [classifyPlayUrl] 完全一致。
PlayUrlKind classifyPlayForDeclaredKind(String url, String? declaredKind) {
  final trimmed = url.trim();
  if (trimmed.startsWith('novel://')) return PlayUrlKind.novel;
  if (trimmed.startsWith('pics://')) return PlayUrlKind.pics;
  switch (declaredKind) {
    case 'audio':
      return PlayUrlKind.audio;
    case 'novel':
      return PlayUrlKind.novel;
    case 'comic':
      return PlayUrlKind.pics;
  }
  return classifyPlayUrl(trimmed);
}

/// 小说章节正文归一（声明小说站回 http 正文页/纯文本时的适配）：
/// JSON 对象取 content/text 字段；HTML 文档剥标签取文本（脚本与
/// 样式整段丢弃、块级标签转行、常见实体解码）；其余原样当纯文本。
/// 归一后为空抛 StateError（诚实失败，不给阅读器喂空章）。
String novelContentFromBody(String body) {
  var text = body.trim();
  if (text.startsWith('{')) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) {
        final content = decoded['content'] ?? decoded['text'];
        if (content is String && content.trim().isNotEmpty) {
          text = content.trim();
        }
      }
    } catch (_) {
      // 不是 JSON 就按文本/HTML 继续归一。
    }
  }
  if (text.contains('<')) {
    text = stripHtmlToText(text);
  }
  text = text.replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
  if (text.isEmpty) {
    throw StateError('该章节正文为空');
  }
  return text;
}

/// 轻量 HTML 转文本：只服务于章节正文页这类以文本为主的文档，
/// 不做版式还原。先整段去掉 script/style，再把块级收尾标签与
/// <br> 换成换行，其余标签剥掉，最后解码常见 HTML 实体。
String stripHtmlToText(String html) {
  var text = html.replaceAll(
    RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false),
    '',
  );
  text = text.replaceAll(
    RegExp(r'<br\s*/?>|</(p|div|li|tr|h[1-6])>', caseSensitive: false),
    '\n',
  );
  text = text.replaceAll(RegExp(r'<[^>]+>'), '');
  return text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&amp;', '&');
}

/// 取小说章节正文（阅读器 chapterLoader 用）：novel:// 契约形态
/// 直接解包；http(s) 地址取回正文再归一（地址已经过宿主代理映射，
/// 需要请求头的源头信息随代理会话带上）；无 scheme 的串按蜘蛛
/// 直回正文文本处理（部分蜘蛛把正文直接放 url 字段）。
Future<String> novelChapterText(String url, {http.Client? client}) async {
  final trimmed = url.trim();
  if (trimmed.startsWith('novel://')) {
    return parseNovelPayload(trimmed).content;
  }
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    final response = await (client?.get(Uri.parse(trimmed)) ??
        http.get(Uri.parse(trimmed)));
    if (response.statusCode != 200) {
      throw StateError('章节正文取回失败（HTTP ${response.statusCode}）');
    }
    // 正文按 UTF-8 解（不依赖响应头 charset 声明，缺声明时
    // http 包的默认解码不可靠）；GBK 老站属契约外形态，本适配
    // 不覆盖，源站应走 novel:// 契约形态回正文。
    return novelContentFromBody(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
  }
  if (!trimmed.contains('://')) {
    return novelContentFromBody(trimmed);
  }
  throw StateError('该章节地址形态不支持阅读');
}

/// 漫画章节图片列归一（声明漫画站未回 pics:// 契约形态时）：
/// pics:// 走既有解析；JSON 数组串取其中地址；&& 拼接串拆分；
/// 单个图片地址（常见图片扩展名）作单图一章。其余形态回空表，
/// 调用方据此给诚实报错，不猜图。
List<String> picsUrlsForChapter(String url) {
  final trimmed = url.trim();
  if (trimmed.startsWith('pics://')) return parsePicsUrls(trimmed);
  if (trimmed.startsWith('[')) {
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is List) {
        return [
          for (final entry in decoded)
            if (entry != null && '$entry'.trim().isNotEmpty) '$entry'.trim(),
        ];
      }
    } catch (_) {
      return const [];
    }
    return const [];
  }
  if (trimmed.contains('&&')) {
    return trimmed
        .split('&&')
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty)
        .toList();
  }
  final path = trimmed.split('?').first.split('#').first.toLowerCase();
  const imageExtensions = ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.avif'];
  if (imageExtensions.any(path.endsWith)) return [trimmed];
  return const [];
}
