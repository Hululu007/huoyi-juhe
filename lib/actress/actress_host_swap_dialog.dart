// 「更换播放源码链接」对话框（挂载库与导入工作库共用）：盘点
// 库里 URL 列的域名给用户看清来源，只给 who's 老域名一条换
// 的路——其余域名是别家来源/CDN、只展示不给换（用户
// 2026-12-05 14:37 定版）。替换覆盖全部字段：URL 列之外其他
// 字段里藏的老域名（盘点清单不列它们）替换时一并清掉、单独
// 一行报数。换完不关窗：清单就地刷新、结果按列报数（播放/
// 封面/头像＋其他字段），可接着再换。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sqflite/sqflite.dart';

import '../widgets/xp/xp_dialog.dart';
import 'actress_host_swap.dart';
import 'actress_neon.dart';

/// 打开换域名对话框。[dbPath] 是目标库文件（挂载 .db 或导入
/// 工作库）；返回 true 表示这次打开期间真换过（调用方据此刷
/// 新列表）。[opener]/[backupDirResolver] 是测试接缝。
Future<bool> showHostSwapDialog(
  BuildContext context, {
  required String dbPath,
  required String libraryName,
  HostSwapDbOpener? opener,
  Future<Directory> Function()? backupDirResolver,
}) async {
  final changed = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _HostSwapDialog(
      dbPath: dbPath,
      libraryName: libraryName,
      opener: opener,
      backupDirResolver: backupDirResolver,
    ),
  );
  return changed ?? false;
}

class _HostSwapDialog extends StatefulWidget {
  const _HostSwapDialog({
    required this.dbPath,
    required this.libraryName,
    this.opener,
    this.backupDirResolver,
  });

  final String dbPath;
  final String libraryName;
  final HostSwapDbOpener? opener;
  final Future<Directory> Function()? backupDirResolver;

  @override
  State<_HostSwapDialog> createState() => _HostSwapDialogState();
}

class _HostSwapDialogState extends State<_HostSwapDialog> {
  final _newHostController = TextEditingController(
    text: whosCurrentPlayHost,
  );
  List<HostSwapStat>? _stats;

  /// 全列扫描预筛命中（「表.列」→ 候选行数）：URL 列盘点里没
  /// 有老域名时才查——老域名只藏在其他字段里也算有、可换。
  Map<String, int> _scanHits = const {};
  String? _loadError;
  var _busy = false;
  var _changedAny = false;
  String? _resultLine;
  String? _otherLine;
  String? _errorLine;

  @override
  void initState() {
    super.initState();
    _newHostController.addListener(() => setState(() {}));
    _reloadHosts();
  }

  @override
  void dispose() {
    _newHostController.dispose();
    super.dispose();
  }

  Future<Database> _open(String dbPath, {required bool readOnly}) {
    final opener = widget.opener;
    if (opener != null) return opener(dbPath, readOnly: readOnly);
    return openDatabase(dbPath, readOnly: readOnly, singleInstance: false);
  }

  /// 盘点（只读）：URL 列按域名分组出展示清单；清单里没有老
  /// 域名时再全列预筛一遍——老域名只藏在其他字段里（如
  /// tasks.url）也算有、可换，命中字段记下来给用户看。换完
  /// 也走这里就地刷新清单，窗不关。
  Future<void> _reloadHosts() async {
    try {
      final db = await _open(widget.dbPath, readOnly: true);
      try {
        final columns = await discoverHostSwapColumns(db);
        final scanColumns = await discoverHostSwapScanColumns(db, columns);
        final stats = columns.isEmpty
            ? const <HostSwapStat>[]
            : await inventoryHostSwap(db, columns);
        var scanHits = const <String, int>{};
        if (hostSwapSourceOf(stats) == null && scanColumns.isNotEmpty) {
          scanHits = await prescreenHostInFields(
            db,
            scanColumns,
            fromKey: whosLegacyPlayHost,
          );
        }
        if (!mounted) return;
        setState(() {
          _stats = stats;
          _scanHits = scanHits;
          _loadError = columns.isEmpty && scanColumns.isEmpty
              ? '这个库没有认得出的链接字段，换不了域名'
              : null;
        });
      } finally {
        await db.close();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadError = '打开库失败：$e');
    }
  }

  bool get _hasLegacy =>
      _stats != null &&
      (hostSwapSourceOf(_stats!) != null || _scanHits.isNotEmpty);

  int get _scanHitTotal =>
      _scanHits.values.fold(0, (sum, n) => sum + n);

  /// 换不了的原因（按钮上方明示；为空 = 可以换）。
  String? get _blockReason {
    if (_stats == null || _loadError != null) return null;
    if (!_hasLegacy) {
      return '这个库没有 who\'s 老域名（$whosLegacyPlayHost），不用换';
    }
    final target = normalizeHostInput(_newHostController.text);
    final invalid = validateNewHostInput(target);
    if (invalid != null) return invalid;
    if (target == whosLegacyPlayHost) return '新域名就是 who\'s 老域名，不用换';
    return null;
  }

  Future<void> _swap() async {
    if (_busy || _blockReason != null) return;
    setState(() {
      _busy = true;
      _resultLine = null;
      _otherLine = null;
      _errorLine = null;
    });
    final outcome = await rewriteWhosHostInDbFile(
      widget.dbPath,
      toHost: _newHostController.text,
      opener: widget.opener,
      backupDirResolver: widget.backupDirResolver,
    );
    if (!mounted) return;
    if (outcome.error != null) {
      setState(() {
        _busy = false;
        _errorLine = outcome.error;
      });
      return;
    }
    if (outcome.noLegacy) {
      setState(() {
        _busy = false;
        _errorLine = '这个库没有 who\'s 老域名（$whosLegacyPlayHost），不用换';
      });
      await _reloadHosts();
      return;
    }
    final parts = [
      for (final role in [hostSwapRolePlay, hostSwapRoleCover, hostSwapRoleAvatar])
        if ((outcome.rowsByColumn[role] ?? 0) > 0)
          '${hostSwapRoleLabel(role)} ${outcome.rowsByColumn[role]} 条',
    ];
    // 映射外字段（全列扫描兜底换到的）单独一行：字段多时只列
    // 前几名＋总数，别把窗撑爆。
    String? otherLine;
    if (outcome.rowsByOtherField.isNotEmpty) {
      final fields = outcome.rowsByOtherField.entries.toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      final shown = fields.take(5).map((e) => '${e.key} ${e.value} 条');
      otherLine = '其他字段也换了：${shown.join('、')}'
          '${fields.length > 5 ? '，等 ${fields.length} 个字段' : ''}';
    }
    setState(() {
      _busy = false;
      _changedAny = true;
      _resultLine = '已换 ${outcome.rowsChanged} 条：'
          '$whosLegacyPlayHost → ${outcome.toHost}'
          '${parts.isEmpty ? '' : '（${parts.join('、')}）'}'
          '${outcome.backupPath == null ? '' : '；原库已备份'}';
      _otherLine = otherLine;
    });
    // 换完不关窗：清单就地刷新（老域名消失后自动落到不用换态）。
    await _reloadHosts();
  }

  @override
  Widget build(BuildContext context) {
    final stats = _stats;
    return XpAlertDialog(
      title: Text('更换播放源码链接（${widget.libraryName}）'),
      content: SizedBox(
        width: double.maxFinite,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '只换 who\'s 老域名 $whosLegacyPlayHost 一个（播放、封面、'
              '头像以及其他任何字段里含它的都换）；'
              '其他域名是别家来源、只看不换。换前会自动备份原库。',
              style: TextStyle(color: Neon.textDim, fontSize: 12),
            ),
            const SizedBox(height: 10),
            if (_loadError != null)
              Text(
                _loadError!,
                style: const TextStyle(color: Neon.pink, fontSize: 13),
              )
            else if (stats == null)
              const Center(child: CircularProgressIndicator())
            else if (stats.isEmpty && _scanHits.isEmpty)
              const Text(
                '这个库里没有带域名的链接，不用换',
                style: TextStyle(color: Neon.textDim, fontSize: 13),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final stat in stats)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            Icon(
                              stat.host == whosLegacyPlayHost
                                  ? Icons.swap_horiz
                                  : Icons.lock_outline,
                              size: 15,
                              color: stat.host == whosLegacyPlayHost
                                  ? Neon.cyan
                                  : Neon.textFaint,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                stat.host,
                                style: TextStyle(
                                  color: stat.host == whosLegacyPlayHost
                                      ? Neon.text
                                      : Neon.textDim,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                            Text(
                              '${stat.count} 条',
                              style: const TextStyle(
                                color: Neon.textDim,
                                fontSize: 12,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              stat.host == whosLegacyPlayHost
                                  ? '（who\'s 老域名，可换）'
                                  : '（别家来源，不换）',
                              style: TextStyle(
                                color: stat.host == whosLegacyPlayHost
                                    ? Neon.cyan
                                    : Neon.textFaint,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            if (_scanHits.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '另外在其他字段里也查到 who\'s 老域名共 $_scanHitTotal 条'
                '（${_scanHits.keys.take(3).join('、')}'
                '${_scanHits.length > 3 ? ' 等' : ''}），'
                '批量替换时会一并换掉。',
                style: const TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ],
            const SizedBox(height: 12),
            TextField(
              controller: _newHostController,
              enabled: !_busy && _hasLegacy,
              decoration: const InputDecoration(
                labelText: '新域名（who\'s 现在用的）',
                hintText: whosCurrentPlayHost,
                isDense: true,
              ),
              style: const TextStyle(fontSize: 14),
            ),
            if (_blockReason != null) ...[
              const SizedBox(height: 8),
              Text(
                _blockReason!,
                style: const TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ],
            if (_resultLine != null) ...[
              const SizedBox(height: 8),
              Text(
                _resultLine!,
                style: const TextStyle(color: Neon.cyan, fontSize: 13),
              ),
            ],
            if (_otherLine != null) ...[
              const SizedBox(height: 4),
              Text(
                _otherLine!,
                style: const TextStyle(color: Neon.cyan, fontSize: 12),
              ),
            ],
            if (_errorLine != null) ...[
              const SizedBox(height: 8),
              Text(
                _errorLine!,
                style: const TextStyle(color: Neon.pink, fontSize: 13),
              ),
            ],
            if (_busy) ...[
              const SizedBox(height: 10),
              const LinearProgressIndicator(),
              const SizedBox(height: 4),
              const Text(
                '正在备份并替换…（大库要等一会儿）',
                style: TextStyle(color: Neon.textDim, fontSize: 12),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy
              ? null
              : () => Navigator.of(context).pop(_changedAny),
          child: const Text('关闭'),
        ),
        TextButton(
          onPressed: _busy || _blockReason != null ? null : _swap,
          child: const Text('批量替换'),
        ),
      ],
    );
  }
}
