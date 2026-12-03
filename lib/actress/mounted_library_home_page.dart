// 本地数据库页（2026-12-03 本地数据库持久化批）：演员库入
// 口行「排行榜」旁边的「本地数据库」入口落点——列出已挂载的
// 本地 .db（登记在 MountedLibraryStore 里），逐份标状态：
// 打开过且文件没变的是「已打开过 · 下次直接接上」（打开档
// 案在，下次打开不重探结构、不重数分类）；文件被移走/删掉
// 的明写「文件找不到了」并清掉它的打开档案（回未打开态，
// 不假装还在）。点一份能打开的进挂载库浏览页；添加/取消挂
// 载仍走数据库管理页同一套（本页不另起挂载流程）。
//
// 与女优库严格分开（挂载库定版）：这里的库只按分类/标题/
// 封面/播放链接简易浏览，不进演员库名单/排行/搜索。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import 'actress_adapter_repository.dart';
import 'actress_adapter_store.dart';
import 'actress_db_manage_page.dart';
import 'mounted_library.dart';
import 'mounted_library_page.dart';
import 'mounted_open_profile.dart';

/// 一份登记库在本页的状态判定结果。
enum LocalDbStatus {
  /// 打开过且文件戳没变：下次打开按档案直接接上。
  opened,

  /// 登记在，但还没成功打开过（或文件被换过，要重探一次）。
  notOpened,

  /// 文件已经不在了：档案已清，回未打开态。
  missing,
}

typedef LocalDbManagePageBuilder = Widget Function(BuildContext context);

class MountedLibraryHomePage extends StatefulWidget {
  const MountedLibraryHomePage({
    super.key,
    required this.repository,
    required this.store,
    this.mountStore,
    this.profileStore,
    this.managePageBuilder,
  });

  final AppRepository repository;
  final LocalStore store;

  // —— 测试注入口 ——
  final MountedLibraryStore? mountStore;
  final MountedOpenProfileStore? profileStore;

  /// 「添加/管理数据库」的落点（缺省推数据库管理页）。
  final LocalDbManagePageBuilder? managePageBuilder;

  @override
  State<MountedLibraryHomePage> createState() =>
      _MountedLibraryHomePageState();
}

class _MountedLibraryHomePageState extends State<MountedLibraryHomePage> {
  MountedLibraryStore get _mountStore =>
      widget.mountStore ?? MountedLibraryStore.instance;
  MountedOpenProfileStore get _profileStore =>
      widget.profileStore ?? MountedOpenProfileStore.instance;

  bool _loading = true;
  List<({MountedLibraryEntry entry, LocalDbStatus status})> _rows = const [];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  /// 逐份登记判定状态：文件不在 → 清档案、记 missing；文件
  /// 在且档案戳一致 → opened；其余 → notOpened。
  Future<void> _load() async {
    final entries = await _mountStore.load();
    final rows = <({MountedLibraryEntry entry, LocalDbStatus status})>[];
    for (final entry in entries) {
      final file = File(entry.path);
      if (!file.existsSync()) {
        await _profileStore.clear(entry.path);
        rows.add((entry: entry, status: LocalDbStatus.missing));
        continue;
      }
      var status = LocalDbStatus.notOpened;
      final profile = await _profileStore.read(entry.path);
      if (profile != null) {
        try {
          final stampOk = profile.stampMatches(
            sizeBytes: file.lengthSync(),
            mtimeMs: file.lastModifiedSync().millisecondsSinceEpoch,
          );
          if (stampOk) status = LocalDbStatus.opened;
        } catch (_) {
          status = LocalDbStatus.notOpened;
        }
      }
      rows.add((entry: entry, status: status));
    }
    if (!mounted) return;
    setState(() {
      _rows = rows;
      _loading = false;
    });
  }

  String _statusText(LocalDbStatus status) {
    return switch (status) {
      LocalDbStatus.opened => '已打开过 · 下次直接接上，不用重新加载',
      LocalDbStatus.notOpened => '还没打开过',
      LocalDbStatus.missing => '文件找不到了 · 已回到未打开状态',
    };
  }

  String _sizeText(int bytes) {
    if (bytes <= 0) return '';
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  void _openEntry(MountedLibraryEntry entry, LocalDbStatus status) {
    if (status == LocalDbStatus.missing) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '挂载的数据库文件找不到了：${p.basename(entry.path)}。'
            '这份库已回到未打开状态，可以在数据库管理页取消挂载后重新添加。',
          ),
        ),
      );
      return;
    }
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder: (_) => MountedLibraryPage(
                entry: entry,
                repository: widget.repository,
                store: widget.store,
              ),
            ),
          )
          .then((_) {
            if (mounted) unawaited(_load());
          }),
    );
  }

  void _openManagePage() {
    final builder = widget.managePageBuilder;
    unawaited(
      Navigator.of(context)
          .push(
            MaterialPageRoute<void>(
              builder:
                  builder ??
                  (_) => ActressDbManagePage(
                    repository: widget.repository,
                    store: widget.store,
                  ),
            ),
          )
          .then((_) {
            if (mounted) unawaited(_load());
          }),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('本地数据库'),
        actions: [
          TextButton(
            onPressed: _openManagePage,
            child: const Text('添加数据库'),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _rows.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '还没有本地数据库。\n'
                      '点右上角「添加数据库」选一份 .db 文件挂进来，'
                      '打开过一次之后，下次打开直接接上、不用重新加载。',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: _openManagePage,
                      child: const Text('添加数据库'),
                    ),
                  ],
                ),
              ),
            )
          : ListView.builder(
              itemCount: _rows.length,
              itemBuilder: (context, index) {
                final row = _rows[index];
                final missing = row.status == LocalDbStatus.missing;
                return ListTile(
                  key: ValueKey('localdb-entry-${row.entry.path}'),
                  leading: Icon(
                    missing
                        ? Icons.storage_outlined
                        : Icons.storage_rounded,
                    color: missing
                        ? Theme.of(context).colorScheme.error
                        : null,
                  ),
                  title: Text(row.entry.name),
                  subtitle: Text(
                    [
                      if (_sizeText(row.entry.sizeBytes).isNotEmpty)
                        _sizeText(row.entry.sizeBytes),
                      _statusText(row.status),
                    ].join(' · '),
                  ),
                  trailing: missing
                      ? null
                      : const Icon(Icons.chevron_right),
                  onTap: () => _openEntry(row.entry, row.status),
                );
              },
            ),
    );
  }
}
