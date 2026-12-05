import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'package:fqapp/widgets/xp/xp_dialog.dart';

import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/site_grid_dialog.dart';
import 'haikuo_clipboard.dart';
import 'haikuo_codec.dart';
import 'haikuo_program.dart';
import 'haikuo_runner_page.dart';
import 'haikuo_store.dart';

/// 番茄侧海阔站接线（2026-12-05 海阔移植一期）：
///
/// 海阔不建独立区域——规则仓库就是核心里的一个站源仓库，海阔站
/// 以普通条目形态进影视区站点列表的「插件区」，与 idj 插件站
/// 共用一个区（条目 id 带 `hiker:` 前缀作类型标记，点击走运行页、
/// 长按走卸载/分享，与插件站各走各路、互不干扰）。
///
/// 本文件集中放：共用仓库实例、条目映射、打开运行页、长按卸载、
/// 长按分享（编口令）、剪切板口令检测弹窗。

/// 全 App 共用一份海阔规则仓库（文件落盘存储，多实例同文件，
/// 用一份只是省去重复装载）。
final HaikuoStore haikuoStore = HaikuoStore();

/// 海阔站在站点列表里的 id 前缀（类型标记）。
const String hikerSiteIdPrefix = 'hiker:';

String hikerSiteIdOf(HaikuoProgram program) =>
    '$hikerSiteIdPrefix${program.id}';

bool isHikerSiteId(String? id) =>
    id != null && id.startsWith(hikerSiteIdPrefix);

String hikerProgramIdOf(String siteId) =>
    siteId.substring(hikerSiteIdPrefix.length);

/// 海阔站 → 插件区条目（组沿影视区插件站老口径进「视频」组）。
Future<List<SiteGridEntry>> hikerPluginZoneEntries({
  HaikuoStore? store,
}) async {
  final programs = await (store ?? haikuoStore).list();
  return [
    for (final program in programs)
      (
        id: hikerSiteIdOf(program),
        name: program.name,
        zone: SiteGridZone.plugin,
        group: SiteGridGroup.video,
      ),
  ];
}

Future<HaikuoProgram?> hikerProgramForSiteId(
  String siteId, {
  HaikuoStore? store,
}) async {
  if (!isHikerSiteId(siteId)) return null;
  final targetId = hikerProgramIdOf(siteId);
  final programs = await (store ?? haikuoStore).list();
  for (final program in programs) {
    if (program.id == targetId) return program;
  }
  return null;
}

/// 长按卸载：真删仓库里该条规则（programs.json 落盘删除，重启
/// 不复活）。删完回 true；条目本就不存在回 false。
Future<bool> uninstallHikerSite(String siteId, {HaikuoStore? store}) async {
  final s = store ?? haikuoStore;
  final program = await hikerProgramForSiteId(siteId, store: s);
  if (program == null) return false;
  await s.remove(program.id);
  return true;
}

/// 长按分享：把该条规则编成海阔官方口令（导入链认的同一种
/// ￥ 口令）。条目不存在回 null。
Future<String?> hikerShareCodeForSite(
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null) return null;
  return HaikuoCodec.buildShareCode(program);
}

/// 点开海阔站：直达该站运行页（规则作者排版的 WebView 页，
/// 播放时转交影视区播放器，见 haikuo_play_bridge）。
Future<void> openHikerSite(
  BuildContext context,
  String siteId, {
  HaikuoStore? store,
}) async {
  final program = await hikerProgramForSiteId(siteId, store: store);
  if (program == null || !context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(
      builder: (_) => HaikuoRunnerPage(program: program),
    ),
  );
}

/// 剪切板口令检测（火蚁同款口径搬运）：读剪切板 → 识别候选 →
/// 摘要去重（同一内容只弹一次，取消也算处理过）→ 弹窗确认 →
/// 走仓库同一条导入链。触发点绑影视区：打开影视区站点列表时、
/// App 回前台且影视页在栈顶时各查一次（见 video_page 接线）。
/// 安卓只允许前台读剪切板，本函数也只在前台被调用。
///
/// 返回 true 表示本次有新站导入成功。
Future<bool> maybePromptHaikuoClipboardImport(
  BuildContext context, {
  HaikuoStore? store,
  HaikuoClipboardSeenStore? seenStore,
}) async {
  final seen = seenStore ?? SharedPrefsHaikuoClipboardSeenStore();
  String? text;
  try {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    text = data?.text;
  } catch (_) {
    return false;
  }
  if (text == null || text.trim().isEmpty) return false;
  final candidates = HaikuoClipboardScan.extract(text);
  final digest = HaikuoClipboardScan.digestOf(text);
  if (await seen.readDigest() == digest) return false;
  // 先落摘要：无论导入与否、含取消，本内容都不再重复弹。
  await seen.writeDigest(digest);
  if (candidates.isEmpty) return false;
  if (!context.mounted) return false;

  List<HaikuoClipboardCandidate> chosen;
  if (candidates.length == 1) {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-confirm'),
        backgroundColor: moyiSheetFill,
        title: const Text(
          '温馨提示',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Text(
          '剪贴板检测到小程序规则「${candidates.first.label}」，是否立即导入？',
          style: const TextStyle(fontSize: 14, color: moyiBodyOnDark),
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-cancel'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-confirm-ok'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('立即导入', style: TextStyle(color: moyiGold)),
          ),
        ],
      ),
    );
    if (confirmed != true) return false;
    chosen = candidates;
  } else {
    final picked = await showDialog<List<HaikuoClipboardCandidate>>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        key: const ValueKey('hiker-clipboard-list'),
        backgroundColor: moyiSheetFill,
        title: const Text(
          '检测到多条小程序规则',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Colors.white,
          ),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final candidate in candidates)
              ListTile(
                key: ValueKey('hiker-clipboard-item-${candidate.text.hashCode}'),
                title: Text(
                  candidate.label,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                ),
                trailing: const Icon(Icons.download, color: moyiCyan, size: 18),
                onTap: () => Navigator.pop(dialogContext, [candidate]),
              ),
          ],
        ),
        actions: [
          TextButton(
            key: const ValueKey('hiker-clipboard-list-cancel'),
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('取消'),
          ),
          TextButton(
            key: const ValueKey('hiker-clipboard-list-all'),
            onPressed: () => Navigator.pop(dialogContext, candidates),
            child: const Text('全部导入', style: TextStyle(color: moyiGold)),
          ),
        ],
      ),
    );
    if (picked == null || picked.isEmpty) return false;
    chosen = picked;
  }
  if (!context.mounted) return false;

  final s = store ?? haikuoStore;
  var imported = 0;
  String? failure;
  for (final candidate in chosen) {
    try {
      final result = await s.importText(candidate.text, origin: '剪贴板');
      imported += result.total;
      if (result.total == 0 && failure == null) {
        failure = result.summary;
      }
    } catch (e) {
      failure ??= e is HaikuoFormatException ? e.message : '导入失败';
    }
  }
  if (!context.mounted) return imported > 0;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (imported > 0) {
    messenger?.showSnackBar(
      SnackBar(content: Text('已导入 $imported 个海阔站，在站点列表「插件区」里')),
    );
  } else if (failure != null) {
    messenger?.showSnackBar(SnackBar(content: Text(failure)));
  }
  return imported > 0;
}
