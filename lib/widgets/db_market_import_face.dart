import 'package:flutter/material.dart';

import '../actress/actress_adapter_neon.dart';
import '../actress/import_job_service.dart';
import 'series_detail/moyi_detail_theme.dart';

/// 数据库市场导入的进度面（2026-12-03 用户令「后台下载、
/// 后台自动导入、窗口小化」）：任务本体在 [ImportJobService]
/// 里跑，与窗口解耦——本文件只有两个订阅面：
/// ① 进度窗（点市场条目后打开，可最小化、可真取消）；
/// ② 悬浮小条（最小化后挂在壳层，点开还原续看，终局变
///    「已导入/失败」提示，点 × 关掉）。
/// 文案与进度条口径照女优库管理页的现行导入面，不另起一套。
class DbMarketImportFace {
  DbMarketImportFace._();

  /// 进度面是否处于最小化（小条）形态。
  static final ValueNotifier<bool> minimized = ValueNotifier<bool>(false);
}

/// 打开进度窗（还原形态）：小条收起、窗体接管显示。
Future<void> showDbMarketImportWindow(BuildContext context) {
  DbMarketImportFace.minimized.value = false;
  return showDialog<void>(
    context: context,
    builder: (_) => const DbMarketImportDialog(),
  );
}

String _progressLine(ImportJobState state) {
  final progress = state.progress;
  if (progress == null) return '正在准备…';
  if (progress.kind == 'sniff') return '正在认这份文件是什么库…';
  if (progress.kind == 'download') {
    final mb = (progress.statements / 1048576).toStringAsFixed(1);
    return '${progress.phaseLabel}…已下载 $mb MB'
        '（${(progress.fraction * 100).round()}%）';
  }
  return '${progress.phaseLabel}…已处理 ${progress.statements} 条';
}

/// 进度窗：订阅导入任务状态，任务跑完窗不关（显结果），
/// 用户点「最小化」窗收成小条、任务照跑；点「取消」走服务
/// 的真取消（停下载/停导入、半成品不生效）。
class DbMarketImportDialog extends StatelessWidget {
  const DbMarketImportDialog({super.key});

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('db-market-import-dialog'),
      title: const Text('数据库导入'),
      content: ValueListenableBuilder<ImportJobState>(
        valueListenable: ImportJobService.instance.state,
        builder: (context, state, _) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (state.sourceName != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text(
                    state.sourceName!,
                    style: const TextStyle(fontSize: 13, color: Neon.textDim),
                  ),
                ),
              if (state.running) ...[
                LinearProgressIndicator(
                  value:
                      state.progress == null ||
                          state.progress!.kind == 'sniff'
                      ? null
                      : state.progress!.fraction.clamp(0, 1),
                  color: Neon.cyan,
                  backgroundColor: Neon.surfaceHigh,
                ),
                const SizedBox(height: 8),
                Text(
                  _progressLine(state),
                  style: const TextStyle(fontSize: 12, color: Neon.textDim),
                ),
                const SizedBox(height: 4),
                const Text(
                  '可以最小化到后台继续，关掉这个窗也不会中断',
                  style: TextStyle(fontSize: 12, color: Neon.textDim),
                ),
              ] else if (state.phase == ImportJobPhase.succeeded) ...[
                Text(
                  state.message ?? '导入成功',
                  style: const TextStyle(fontSize: 13),
                ),
              ] else if (state.phase == ImportJobPhase.failed) ...[
                Text(
                  state.error ?? '导入失败',
                  style: const TextStyle(fontSize: 13, color: Neon.pink),
                ),
              ] else if (state.phase == ImportJobPhase.interrupted) ...[
                const Text(
                  ImportJobService.interruptedHintZh,
                  style: TextStyle(fontSize: 13, color: Neon.pink),
                ),
              ] else ...[
                const Text(
                  '没有正在进行的导入',
                  style: TextStyle(fontSize: 13, color: Neon.textDim),
                ),
              ],
            ],
          );
        },
      ),
      actions: [
        ValueListenableBuilder<ImportJobState>(
          valueListenable: ImportJobService.instance.state,
          builder: (context, state, _) {
            if (state.running) {
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton(
                    key: const ValueKey('db-market-import-minimize'),
                    onPressed: () {
                      DbMarketImportFace.minimized.value = true;
                      Navigator.of(context).pop();
                    },
                    child: const Text('最小化'),
                  ),
                  TextButton(
                    key: const ValueKey('db-market-import-cancel'),
                    onPressed: () => ImportJobService.instance.cancel(),
                    child: const Text('取消'),
                  ),
                ],
              );
            }
            return TextButton(
              key: const ValueKey('db-market-import-close'),
              onPressed: () {
                if (state.phase == ImportJobPhase.succeeded ||
                    state.phase == ImportJobPhase.failed ||
                    state.phase == ImportJobPhase.interrupted) {
                  ImportJobService.instance.dismissResult();
                }
                Navigator.of(context).pop();
              },
              child: const Text('关闭'),
            );
          },
        ),
      ],
    );
  }
}

/// 悬浮小条：只在最小化形态下出现。进行中显阶段与百分比，
/// 终局显结果一行；点小条还原进度窗，点 × 关掉终局提示。
class DbMarketImportStrip extends StatelessWidget {
  const DbMarketImportStrip({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: DbMarketImportFace.minimized,
      builder: (context, minimized, _) {
        if (!minimized) return const SizedBox.shrink();
        return ValueListenableBuilder<ImportJobState>(
          valueListenable: ImportJobService.instance.state,
          builder: (context, state, _) {
            if (state.phase == ImportJobPhase.idle) {
              return const SizedBox.shrink();
            }
            final running = state.running;
            final String label;
            final IconData icon;
            if (running) {
              final progress = state.progress;
              label = progress == null
                  ? '数据库导入中…'
                  : '${progress.phaseLabel}'
                        ' ${(progress.fraction * 100).round()}%';
              icon = Icons.downloading_rounded;
            } else if (state.phase == ImportJobPhase.succeeded) {
              label = '数据库已导入';
              icon = Icons.check_circle_outline_rounded;
            } else if (state.phase == ImportJobPhase.interrupted) {
              label = '上次导入没完成';
              icon = Icons.error_outline_rounded;
            } else {
              label = '数据库导入失败';
              icon = Icons.error_outline_rounded;
            }
            return Material(
              key: const ValueKey('db-market-import-strip'),
              color: moyiSheetFill,
              borderRadius: BorderRadius.circular(24),
              child: InkWell(
                borderRadius: BorderRadius.circular(24),
                onTap: () => showDbMarketImportWindow(context),
                child: Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(color: moyiDarkCardBorder),
                  ),
                  child: Row(
                    children: [
                      Icon(icon, size: 18, color: Colors.white),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (running && state.progress != null)
                        SizedBox(
                          width: 64,
                          child: LinearProgressIndicator(
                            value: state.progress!.kind == 'sniff'
                                ? null
                                : state.progress!.fraction.clamp(0, 1),
                            color: Neon.cyan,
                            backgroundColor: Neon.surfaceHigh,
                          ),
                        ),
                      if (!running)
                        IconButton(
                          key: const ValueKey('db-market-import-strip-close'),
                          icon: const Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: moyiMutedOnDark,
                          ),
                          tooltip: '关掉提示',
                          constraints: const BoxConstraints(
                            minWidth: 32,
                            minHeight: 32,
                          ),
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            ImportJobService.instance.dismissResult();
                            DbMarketImportFace.minimized.value = false;
                          },
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
