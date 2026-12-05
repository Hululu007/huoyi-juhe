import 'package:flutter/material.dart';

import 'xp_window_kit.dart';

/// 给「自绘弹窗」套 XP 外壳的通用件。
///
/// 与 [XpAlertDialog] 分工：那个用于 `AlertDialog(...)` 直换；这个用于
/// 本来就是自绘布局的弹窗（选站、站点宫格、播放器菜单、登录框这些），
/// 只换外壳、内部布局一个字不动——
///
/// ```
/// XP 蓝渐变标题栏 + 米色窗框
/// ┌───────────────────────────────┐
/// │ <原内容区，底色沿用调用方给的色> │
/// └───────────────────────────────┘
/// ```
///
/// 内容区之所以可以指定底色：[contentColor] 缺省是 XP 米色；原弹窗如果
/// 是深色面板＋浅色字（本 App 大多数是），传它原来的底色进来，字照样
/// 看得清，不会变成「米底白字」。
class XpDialogShell extends StatelessWidget {
  const XpDialogShell({
    super.key,
    required this.title,
    required this.child,
    this.maxWidth = 520,
    this.maxHeight,
    this.contentColor,
    this.onClose,
  });

  final String title;
  final Widget child;
  final double maxWidth;

  /// 整窗最大高度；null = 跟随内容。
  final double? maxHeight;

  /// 内容区底色；null = 不铺底色（内容自带背景）。
  final Color? contentColor;

  /// 右上角 ✕ 的行为；缺省关闭当前路由。
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    Widget body = contentColor == null
        ? child
        : Container(color: contentColor, child: child);
    if (maxHeight != null) {
      body = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight!),
        child: body,
      );
    }
    return Center(
      child: XpWindowFrame(
        maxWidth: maxWidth,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            XpTitleBar(
              title: title,
              showMaximize: false,
              // 本壳全是对话框类窗口：— 是死键，隐藏（真最小
              // 化只有 whos 爬取窗那种带小条的窗才有）。
              showMinimize: false,
              onClose: onClose ?? () => Navigator.of(context).maybePop(),
            ),
            Flexible(child: body),
          ],
        ),
      ),
    );
  }
}

/// `SimpleDialog(...)` 的 XP 皮替身：参数同名同义，只把外壳换成 XP
/// 窗体、正文强制深色（米底白字会看不清），点击行为一律不动。
class XpSimpleDialog extends StatelessWidget {
  const XpSimpleDialog({
    super.key,
    this.title,
    required this.children,
    this.backgroundColor,
    this.contentPadding,
  });

  final Widget? title;
  final List<Widget> children;
  final Color? backgroundColor;
  final EdgeInsetsGeometry? contentPadding;

  String get _titleText {
    final t = title;
    if (t is Text && (t.data?.isNotEmpty ?? false)) return t.data!;
    return '提示';
  }

  @override
  Widget build(BuildContext context) {
    return XpDialogShell(
      title: _titleText,
      maxWidth: 420,
      contentColor: backgroundColor ?? XpPalette.beige,
      child: SingleChildScrollView(
        child: Padding(
          padding: contentPadding ?? const EdgeInsets.symmetric(vertical: 8),
          child: DefaultTextStyle.merge(
            style: const TextStyle(color: Color(0xFF1B1B18)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ),
    );
  }
}
