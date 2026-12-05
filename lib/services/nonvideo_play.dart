import 'dart:convert';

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

/// 登记表里阅读三区的登记形态（调用方把 ContentType 映射到这里；
/// nonvideo_play 不反向依赖登记表，保持纯函数文件零服务依赖）。
enum RegisteredPlayType { novel, comic, audio }

bool _isBareHttpUrl(String value) =>
    (value.startsWith('http://') || value.startsWith('https://')) &&
    !value.contains(RegExp(r'\s'));

bool _isImageUrl(String value) {
  if (!_isBareHttpUrl(value)) return false;
  final path = value.split('?').first.split('#').first.toLowerCase();
  const extensions = ['.jpg', '.jpeg', '.png', '.webp', '.gif', '.bmp', '.avif'];
  return extensions.any(path.endsWith);
}

/// 漫画图址裸拼接拆分：按 `&&`/`#` 拆开后每一段都必须是带图片
/// 扩展名的 http(s) 图址才认；拆不开、混着非图址（比如登记成漫画
/// 却回了 mp4）一律返回 null，维持原判不硬组。
List<String>? splitComicImageUrls(String url) {
  final parts = url
      .split(RegExp(r'&&|#'))
      .map((part) => part.trim())
      .where((part) => part.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;
  if (!parts.every(_isImageUrl)) return null;
  return parts;
}

/// 按登记内容类型兜底分流：只收拾 [classifyPlayUrl] 判成 video 的
/// 地址——形态已明确的（novel:// / pics:// / 音频扩展名）原判不变，
/// 登记类型为空（核心站/未登记站）也原判不变。只有「登记明明是
/// 阅读三区、产物形态却判不准」的地址才按登记类型改判：
///
/// * novel：纯文本正文（FongMi 式回法把正文直接放在 url 里）包成
///   novel:// 载荷；裸 http(s) 单串（章节页地址）形态与视频地址
///   无法区分、需再抓一跳取正文，本函数不硬抓，维持 video（残留）。
/// * comic：图址裸拼接组 pics://（判定见 [splitComicImageUrls]）。
/// * audio：产物就是音频，不再靠扩展名猜——无扩展名的跳转/接口
///   流地址同走音频（治 legado 音频丢类型信息那一格）。
({PlayUrlKind kind, String url}) adaptPlayKindForEntry(
  String url, {
  required RegisteredPlayType? registeredType,
  String chapterTitle = '',
}) {
  final kind = classifyPlayUrl(url);
  if (kind != PlayUrlKind.video || registeredType == null) {
    return (kind: kind, url: url);
  }
  final trimmed = url.trim();
  switch (registeredType) {
    case RegisteredPlayType.audio:
      return (kind: PlayUrlKind.audio, url: url);
    case RegisteredPlayType.novel:
      if (trimmed.isEmpty || _isBareHttpUrl(trimmed)) {
        return (kind: PlayUrlKind.video, url: url);
      }
      final payload = jsonEncode({'title': chapterTitle, 'content': trimmed});
      return (kind: PlayUrlKind.novel, url: 'novel://$payload');
    case RegisteredPlayType.comic:
      final parts = splitComicImageUrls(trimmed);
      if (parts == null) return (kind: PlayUrlKind.video, url: url);
      return (kind: PlayUrlKind.pics, url: 'pics://${parts.join('&&')}');
  }
}
