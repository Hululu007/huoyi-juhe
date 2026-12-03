import 'dart:convert';
import 'dart:io';

import 'file_text_picker.dart';
import 'live_subscriptions.dart';
import 'local_file_import.dart';

/// 非插件包文件的 intake 分流（2026-12-02 用户令「要支持所有 py
/// 能导入」+「检查所有导入格式能不能导入、外部打开支不支持」）。
///
/// 背景断点：文件关联（MainActivity intake）与安装向导此前只认
/// FXPK 插件包——用户在电报里点开一个 .py 蜘蛛文件，intake 把它
/// 改名 intake_<毫秒>.exe 后拿包解析器拒掉，报「不是站点插件包
/// 格式」。实际上 py/js/JSON/HTML 的落账机制在站源管理「批量导入
/// 本地文件」（[LocalFileImportService]）里早就齐全，缺的只是
/// intake 这一头的**内容嗅探分流总闸**：包归包、源文件归源文件、
/// 播放列表归直播订阅，各回各路。
///
/// 分流判据（钉死）：先看魔数——`FXPK` 与 `PK\x03\x04` 一律回
/// null 归装载器原路（[ApkPluginStations.installFromFile]，含包
/// 损坏时的精确中文原因）；含 NUL 的二进制（如真 MZ .exe）回
/// null，让装载器给「不是凡人站点包」；其余按文本处理：m3u 标记
/// 优先走直播订阅，剩下交给既有分类器
/// [classifyLocalImportFile] 与 [LocalFileImportService] 落账；
/// 分类器认不出的文本也走导入服务拿它带文件名的精确报错，不再
/// 被包解析器的泛化文案吞掉。
enum RoutedFileKind { py, js, json, html, m3u }

/// 一次分流导入的结果：成功给人话名（站名/订阅名），失败给中文
/// 原因（带文件名口径，与站源管理批量导入汇总一致）。
class RoutedImportOutcome {
  const RoutedImportOutcome({
    required this.ok,
    required this.name,
    required this.kind,
    this.error,
  });

  final bool ok;
  final String name;
  final RoutedFileKind kind;
  final String? error;
}

RoutedFileKind _kindOf(LocalImportKind kind) => switch (kind) {
  LocalImportKind.py => RoutedFileKind.py,
  LocalImportKind.js => RoutedFileKind.js,
  LocalImportKind.jsonLegado ||
  LocalImportKind.jsonTvbox ||
  LocalImportKind.jsonXbpq => RoutedFileKind.json,
  LocalImportKind.html => RoutedFileKind.html,
};

String _fileBase(String name) {
  final base = name.split('/').last.split('\\').last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}

/// 是不是 m3u/TXT 直播列表文本（与 LiveSubscriptionStore 的解析
/// 口径同源：#EXTM3U 头或 #EXTINF 行）。
bool looksLikePlaylistText(String text) {
  final trimmed = text.trimLeft();
  return trimmed.startsWith('#EXTM3U') || trimmed.contains('#EXTINF');
}

/// DS 直播配置包的订阅地址清单：JSON 对象带 `lives` 数组、
/// 至少一条带 http(s) url 才算（DS 应用插件适配第三件，
/// 2026-12-03）。认不出/没 url 条目回空——调用方照旧走原
/// 分类器，legado/tvbox 等其它 JSON 格式不受影响。
List<String> dsLivesUrlsOf(String text) {
  final trimmed = text.trimLeft();
  if (!trimmed.startsWith('{')) return const [];
  final Object? decoded;
  try {
    decoded = jsonDecode(trimmed);
  } catch (_) {
    return const [];
  }
  if (decoded is! Map) return const [];
  final lives = decoded['lives'];
  if (lives is! List) return const [];
  return [
    for (final raw in lives)
      if (raw is Map && '${raw['url'] ?? ''}'.trim().startsWith('http'))
        '${raw['url']}'.trim(),
  ];
}

/// 文件若属于分流格式则导入并回结果；属于插件包/二进制则回
/// null，调用方走装载器原路。IO 异常不吞：原样抛给调用方按各自
/// 口径处理（向导记失败行、intake 兜底文案）。
Future<RoutedImportOutcome?> importRoutedFile(File file) async {
  final raf = await file.open();
  final List<int> head;
  try {
    head = await raf.read(8192);
  } finally {
    await raf.close();
  }
  if (head.length >= 4) {
    final isFxp =
        head[0] == 0x46 && head[1] == 0x58 && head[2] == 0x50 && head[3] == 0x4B;
    final isZip =
        head[0] == 0x50 && head[1] == 0x4B && head[2] == 0x03 && head[3] == 0x04;
    if (isFxp || isZip) return null;
  }
  // 二进制（头 8KB 内含 NUL，如真 Windows .exe）不走文本分流。
  if (head.contains(0)) return null;

  final bytes = await file.readAsBytes();
  final name = file.path.split('/').last;
  final text = decodePickedText(bytes);

  if (looksLikePlaylistText(text)) {
    try {
      final sub = await LiveSubscriptionStore.instance.addLocal(
        name: _fileBase(name),
        content: text,
        fileName: name,
      );
      return RoutedImportOutcome(
        ok: true,
        name: sub.name,
        kind: RoutedFileKind.m3u,
      );
    } catch (error) {
      return RoutedImportOutcome(
        ok: false,
        name: name,
        kind: RoutedFileKind.m3u,
        error: error is StateError ? error.message : '直播列表导入失败：$error',
      );
    }
  }

  // DS 直播配置包（{"lives":[...]} 形）：在分类器之前拦下，
  // 逐条走与手动加 m3u 订阅完全相同的一条路（addRemote 同账
  // 同落点），至少一条成功算导入成功；全灭回失败与首条原因。
  final livesUrls = dsLivesUrlsOf(text);
  if (livesUrls.isNotEmpty) {
    String? firstName;
    Object? firstError;
    var imported = 0;
    for (final url in livesUrls) {
      try {
        final sub = await LiveSubscriptionStore.instance.addRemote(url);
        firstName ??= sub.name;
        imported++;
      } catch (error) {
        firstError ??= error;
      }
    }
    if (imported > 0) {
      return RoutedImportOutcome(
        ok: true,
        name: firstName ?? name,
        kind: RoutedFileKind.m3u,
      );
    }
    return RoutedImportOutcome(
      ok: false,
      name: name,
      kind: RoutedFileKind.m3u,
      error: '直播源包里的订阅都没导入成功：'
          '${firstError is StateError ? firstError.message : firstError}',
    );
  }

  // 分类器先行定 kind；认不出也照样走导入服务——它的逐文件结果
  // 带文件名与具体原因（JSON 无法识别/文件类型无法识别），比包
  // 解析器的泛化文案准确。py 单独加一道内容门：分类器对 .py
  // 扩展名是无条件认 py 的，Spider 校验原本只靠 addPyImport 里
  // 的引擎桥（桥不在位时校验跳过、怪文件直接落账）；分流闸按
  // 宿主 validate_source 同口径（须有名为 Spider 的类）先钉一
  // 道，给蜘蛛口径的明确报错。
  LocalImportKind? kind;
  try {
    kind = classifyLocalImportFile(name, text);
  } on StateError {
    kind = null;
  }
  final isPy = kind == LocalImportKind.py ||
      (kind == null && name.toLowerCase().endsWith('.py'));
  if (isPy && !RegExp(r'class\s+Spider\b').hasMatch(text)) {
    return RoutedImportOutcome(
      ok: false,
      name: name,
      kind: RoutedFileKind.py,
      error: '$name：无法识别的 py 文件（没有找到 class Spider 蜘蛛类）',
    );
  }
  final batch = await LocalFileImportService.instance.importPickedFiles([
    (name: name, bytes: bytes, error: null),
  ]);
  final result = batch.results.single;
  final routedKind = kind == null ? RoutedFileKind.py : _kindOf(kind);
  if (result.ok) {
    return RoutedImportOutcome(
      ok: true,
      name: result.sites.isNotEmpty ? result.sites.first.name : name,
      kind: routedKind,
    );
  }
  return RoutedImportOutcome(
    ok: false,
    name: name,
    kind: routedKind,
    error: result.error,
  );
}

/// 投放夹扫描用的轻量 py 判定：只认扩展名（内容校验在点装时由
/// addPyImport 的 PyBridge.validate 与本分流的 class Spider 门
/// 完成），不读文件、不起桥，扫描保持 fail-soft 与低开销。
bool hasPyExtension(String fileName) =>
    fileName.toLowerCase().endsWith('.py');
