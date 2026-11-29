/// Boss 造型：人头怪身（2026-11-29 追加令）——身体是一组
/// 怪身底图（人首蛇身/兽身/蛛身/蚁身，不止一款），头是当前
/// 绑定演员的人头（真头像中心裁圆；没头像的素人路用本人
/// 作品影片图顶部区域裁圆），金环压接缝。图是谁、名牌写
/// 谁、打死爆谁，三者同为掉落服务的当前绑定（bossBinding）。
///
/// 怪身来源：
/// - 蚁身：游戏原有素材 monster_mo_yi_jun_wang.webp（魔蚁
///   君王本体，复用）；
/// - 蛇身/兽身/蛛身：按君王图同画风（紫金机械甲+品红霓虹
///   脉络+熔岩战场）新生成、无头颈口底图，后期统一
///   960×640 + 椭圆羽化透明，与原素材同处理。
/// 每款身在代码里带颈口锚点（人头圆心占图宽/高比）与人头
/// 直径（占图宽比），锚点按底图实测颈口位置定的。
library;

import 'package:flutter/material.dart';

import '../services/actress_drop_service.dart';
import 'game_monster_art.dart' show gameMonsterArtAspect;

/// 一款怪身底图。
class GameBossBody {
  /// 身份（测试/报告对账用）。
  final String id;

  /// 中文名（人首蛇身等）。
  final String label;

  /// 底图资产路径。
  final String asset;

  /// 人头圆心（占图宽、图高的比例，左上原点）。
  final double headCenterX;
  final double headCenterY;

  /// 人头直径（占图宽的比例）。
  final double headDiameter;

  const GameBossBody({
    required this.id,
    required this.label,
    required this.asset,
    required this.headCenterX,
    required this.headCenterY,
    required this.headDiameter,
  });
}

/// 怪身组（与 ActressDropService.bossBodyVariants 对齐 = 4）。
const List<GameBossBody> gameBossBodies = [
  GameBossBody(
    id: 'ant',
    label: '人首蚁身',
    asset: 'assets/images/game/monster_mo_yi_jun_wang.webp',
    // 君王图巨眼/头部中心约在 (31% 宽, 40% 高)。
    headCenterX: 0.30,
    headCenterY: 0.40,
    headDiameter: 0.34,
  ),
  GameBossBody(
    id: 'snake',
    label: '人首蛇身',
    asset: 'assets/images/game/boss_body_snake.webp',
    // 蛇颈口中心约在 (40% 宽, 20% 高)。
    headCenterX: 0.40,
    headCenterY: 0.20,
    headDiameter: 0.16,
  ),
  GameBossBody(
    id: 'beast',
    label: '人首兽身',
    asset: 'assets/images/game/boss_body_beast.webp',
    // 兽颈口中心约在 (30% 宽, 31% 高)。
    headCenterX: 0.30,
    headCenterY: 0.31,
    headDiameter: 0.17,
  ),
  GameBossBody(
    id: 'spider',
    label: '人首蛛身',
    asset: 'assets/images/game/boss_body_spider.webp',
    // 蛛颈口中心约在 (41.5% 宽, 42% 高)。
    headCenterX: 0.415,
    headCenterY: 0.42,
    headDiameter: 0.155,
  ),
];

/// 按序号取怪身（越界取余兜底，服务出的序号恒在界内）。
GameBossBody gameBossBodyAt(int index) =>
    gameBossBodies[index % gameBossBodies.length];

/// Boss 名牌应显的名字：绑定者的库内登记名；没有绑定
/// （池未导入/候选爆完）回空串，呈现层回落怪物本名。
String gameBossDisplayName(ActressDropEntry? binding) => binding?.name ?? '';

/// 人头怪身 Boss：怪身底图 + 绑定者人头圆框 + 图下名牌。
/// 没有绑定或人头图加载失败时只剩怪身（不拿假脸顶替），
/// 名牌由呈现层（血条）兜底怪物本名。
class GameBossFigure extends StatelessWidget {
  const GameBossFigure({
    super.key,
    required this.width,
    this.service,
  });

  /// 图宽（高按 gameMonsterArtAspect 画幅推）。
  final double width;

  /// 掉落服务（测试注入；为空走单例）。
  final ActressDropService? service;

  @override
  Widget build(BuildContext context) {
    final svc = service ?? ActressDropService.instance;
    return AnimatedBuilder(
      animation: svc,
      builder: (context, _) {
        final binding = svc.bossBinding;
        final body = gameBossBodyAt(svc.bossBodyIndex ?? 0);
        final head = svc.bossHeadImage;
        final height = width / gameMonsterArtAspect;
        final headSize = width * body.headDiameter;
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: width,
              height: height,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: Image.asset(body.asset, fit: BoxFit.cover),
                  ),
                  if (binding != null &&
                      head != null &&
                      head.kind != ActressDropImageKind.none &&
                      head.url.isNotEmpty)
                    Positioned(
                      left: width * body.headCenterX - headSize / 2,
                      top: height * body.headCenterY - headSize / 2,
                      width: headSize,
                      height: headSize,
                      child: _BossHead(url: head.url),
                    ),
                ],
              ),
            ),
            if (binding != null) ...[
              const SizedBox(height: 4),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: const Color(0xFFE8B34B).withValues(alpha: 0.85),
                    width: 1,
                  ),
                ),
                child: Text(
                  gameBossDisplayName(binding),
                  style: const TextStyle(
                    color: Color(0xFFFFE9B0),
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 绑定者人头：圆形裁切 + 金环 + 阴影压接缝；影片图（素人
/// 路）人脸多在上部，用顶部对齐裁；加载失败整颗头不画
/// （只剩怪身，不拿假脸顶替）。
class _BossHead extends StatefulWidget {
  const _BossHead({required this.url});

  final String url;

  @override
  State<_BossHead> createState() => _BossHeadState();
}

class _BossHeadState extends State<_BossHead> {
  bool _failed = false;

  @override
  void didUpdateWidget(covariant _BossHead oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.url != widget.url) _failed = false;
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return const SizedBox.shrink();
    return Container(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: const Color(0xFFE8B34B), width: 2.5),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 8,
            spreadRadius: 1,
          ),
        ],
      ),
      child: ClipOval(
        child: Image.network(
          widget.url,
          fit: BoxFit.cover,
          alignment: Alignment.topCenter,
          errorBuilder: (_, _, _) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() => _failed = true);
            });
            return const SizedBox.shrink();
          },
        ),
      ),
    );
  }
}
