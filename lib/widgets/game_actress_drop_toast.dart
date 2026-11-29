/// 掉落播报卡（2026-11-27 存档方案的弹窗口径、2026-11-29
/// 按现行题材与「爆一个自动入库」令适配）：爆到演员时在
/// 战场上播报——标题、本人的图（真头像；没头像走本人作品
/// 影片图；都没有用姓名首字圆，不拿假图糊弄）、登记名、
/// 名下作品数、已自动入库的去向。无按钮、不拦操作，页面
/// 计时收起；一波多个就一张卡列全（与存档口径一致）。
///
/// 文案适配说明：存档原标题是抗日题材的「捕获日本间谍
/// 女优」，现行游戏是修仙挂机，题材冲突，按令改为结识
/// 口径；版式结构（标题→图→名→作品数→去向）不变。
library;

import 'package:flutter/material.dart';

import '../services/actress_drop_service.dart';

/// 播报标题（按性别分）：女优/男优/未标注演员。
String actressDropToastTitle(String sex) {
  return switch (sex) {
    'female' => '捷报！结识女优一位',
    'male' => '捷报！结识男优一位',
    _ => '捷报！结识演员一位',
  };
}

class GameActressDropToast extends StatelessWidget {
  const GameActressDropToast({
    super.key,
    required this.entries,
    this.service,
  });

  /// 本波掉落（服务当次结算回的条目）。
  final List<ActressDropEntry> entries;

  /// 掉落服务（取当次定死的出卡图；为空走单例）。
  final ActressDropService? service;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) return const SizedBox.shrink();
    final svc = service ?? ActressDropService.instance;
    return IgnorePointer(
      child: Material(
        color: Colors.transparent,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 300),
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xF22A1430), Color(0xF2140A1C)],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: const Color(0xFFE8B34B).withValues(alpha: 0.8),
              width: 1.2,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 10),
                    child: Divider(height: 1, color: Color(0x33E8B34B)),
                  ),
                _DropEntryView(entry: entries[i], image: svc.cardImageFor(entries[i])),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _DropEntryView extends StatelessWidget {
  const _DropEntryView({required this.entry, required this.image});

  final ActressDropEntry entry;
  final ActressDropImage image;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          actressDropToastTitle(entry.sex),
          style: const TextStyle(
            color: Color(0xFFFFD98A),
            fontSize: 15,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 10),
        _DropFace(entry: entry, image: image),
        const SizedBox(height: 8),
        Text(
          entry.name,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 17,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        if (entry.workCount >= 0)
          Text(
            '名下作品 ${entry.workCount} 部',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.75),
              fontSize: 12,
            ),
          ),
        const SizedBox(height: 2),
        Text(
          '已自动入库 · 可在演员库「收藏」里查看',
          style: TextStyle(
            color: const Color(0xFFFFD98A).withValues(alpha: 0.9),
            fontSize: 12,
          ),
        ),
      ],
    );
  }
}

/// 出卡的脸：真头像/本人影片图圆形呈现；无图或加载失败
/// 用姓名首字圆（如实无图，不编造）。
class _DropFace extends StatelessWidget {
  const _DropFace({required this.entry, required this.image});

  final ActressDropEntry entry;
  final ActressDropImage image;

  @override
  Widget build(BuildContext context) {
    const size = 84.0;
    final initial = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: const BoxDecoration(
        color: Color(0xFF3A2348),
        shape: BoxShape.circle,
      ),
      child: Text(
        entry.name.isEmpty ? '？' : entry.name.characters.first,
        style: const TextStyle(
          color: Color(0xFFFFD98A),
          fontSize: 34,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    if (image.kind == ActressDropImageKind.none || image.url.isEmpty) {
      return initial;
    }
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFFE8B34B), width: 2),
      ),
      child: ClipOval(
        child: Image.network(
          image.url,
          width: size,
          height: size,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          errorBuilder: (_, _, _) => initial,
        ),
      ),
    );
  }
}
