import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../services/actress_drop_service.dart';
import '../services/cultivation.dart';
import '../services/game_backup.dart';
import '../services/game_data.dart';
import '../services/game_service.dart';
import '../services/game_sound.dart';
import '../widgets/game_actress_drop_toast.dart';
import '../widgets/game_battle_stage.dart';
import '../widgets/series_detail/moyi_detail_theme.dart';
import '../widgets/game_hero_portrait.dart';
import 'package:fqapp/widgets/xp/xp_dialog.dart';

/// 凡人修仙挂机游戏页：打开直达全屏 2.5D 俯视战场
/// （见 [GameBattleStage]），没有主页中转；战场常驻挂载、
/// 不断局，BOSS 血量接着打，技能在战场内自动施放。
/// 顶部是人界篇式两排：头像 + 名字 + 境界进度条，右边元宝 /
/// 静音 / 离开 / 金色“观影”切换钮，第二排是菱形金色功能图标，
/// 其余功能（商城、背包、任务、爬塔、人物、装备、领取、
/// 影视、设置、公告）全是浮在画面上的按钮，点开弹出来用，
/// 不单独占一页、不切走主画面；游戏切走后挂机照常跑
/// （[GameService] 的 5 秒定时器在服务层，不挂页面）。
///
/// 名字：直接用创建人物时起的名字（快照里的 username，原样
/// 显示，不加数字后缀）；ID（HY + 8 位数字）另外单独存、
/// 单独显示，不拼进名字里。观影区“我的”页读的是同一份
/// 快照，游戏里改了名那边跟着变。
///
/// 背景音乐：仙凡缘（实际文件是树里那首《修仙缘》15 秒片段，
/// 见 [GameSoundService]），进游戏 tab 自动播，切走停；
/// 打怪音效（剑气、命中、暴击、大招）与音乐同时播，音量
/// 分开，设置里能分别开关音乐和音效。
class GamePage extends StatefulWidget {
  const GamePage({
    super.key,
    required this.active,
    required this.onExit,
    required this.onOpenFilmTab,
    required this.onOpenDramaTab,
    required this.onSwitchToVideo,
  });

  /// 是否当前可见 tab（切走时停背景乐，战场停自动战斗）。
  final bool active;

  /// 离开游戏（回首页 tab）。
  final VoidCallback onExit;

  /// 打开影视 tab（成人节点扣费成功后调）。
  final VoidCallback onOpenFilmTab;

  /// 打开短剧 tab（影视弹窗里的短剧入口调）。
  final VoidCallback onOpenDramaTab;

  /// 右上角“观影”切换钮：3D 翻转切到观影界面。
  final VoidCallback onSwitchToVideo;

  @override
  State<GamePage> createState() => _GamePageState();
}

class _GamePageState extends State<GamePage> {
  String? _killToast;
  Timer? _killToastTimer;
  bool _offlineBannerDismissed = false;

  /// 本波爆到的演员（播报卡数据，5 秒后自动收起）。
  List<ActressDropEntry> _dropEntries = <ActressDropEntry>[];
  Timer? _dropToastTimer;

  GameService get _game => GameService.instance;

  /// 结算（击杀/推图/爬塔/狩猎）后服务把爆到的人放在
  /// lastActressDrops 里并通知——统一在这里收口弹播报卡，
  /// 各结算入口不用逐个接。
  void _onGameChanged() {
    if (!mounted) return;
    final drops = _game.lastActressDrops;
    if (drops.isEmpty) return;
    _game.clearActressDrops();
    setState(() => _dropEntries = List.of(drops));
    _dropToastTimer?.cancel();
    _dropToastTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _dropEntries = <ActressDropEntry>[]);
    });
  }

  @override
  void initState() {
    super.initState();
    _game.addListener(_onGameChanged);
    unawaited(_game.ensureInitialized());
    unawaited(GameSoundService.instance.ensureInitialized());
    if (widget.active) {
      unawaited(GameSoundService.instance.startBgm());
    }
  }

  @override
  void didUpdateWidget(GamePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) {
      if (widget.active) {
        unawaited(GameSoundService.instance.startBgm());
      } else {
        unawaited(GameSoundService.instance.stopBgm());
      }
    }
  }

  @override
  void dispose() {
    _game.removeListener(_onGameChanged);
    _killToastTimer?.cancel();
    _dropToastTimer?.cancel();
    unawaited(GameSoundService.instance.stopBgm());
    super.dispose();
  }

  /// 当前 BOSS：按推图进度取（首章紫电魔蚁，越往后越强，
  /// 只剩三只魔蚁后下标封顶到魔蚁君王）。
  GameMonster get _currentMonster {
    final index = (_game.mapChapterIndex + 1).clamp(0, gameMonsters.length - 1);
    return gameMonsters[index];
  }

  /// 当前副本名（右上黑面板第一行）。
  String get _dungeonName {
    final index = (_game.mapChapterIndex + 1).clamp(0, gameChapters.length - 1);
    return gameChapters[index].dungeon;
  }

  /// 境界短名（“筑基期 后期”→“筑基后期”，头顶与修为条用）。
  String _realmShort(String displayName) =>
      displayName.replaceAll('期', '').replaceAll(' ', '');

  /// 道友满血：1000 + 等级 ×100。
  int get _heroMaxHp => 1000 + _game.level * 100;

  void _showKillToast(String text) {
    _killToastTimer?.cancel();
    setState(() => _killToast = text);
    _killToastTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _killToast = null);
    });
  }

  Future<void> _onMonsterKilled() async {
    final result = await _game.killMonster(_currentMonster);
    final dropped = result.droppedEquipId == null
        ? ''
        : '，掉落${gameEquipmentById(result.droppedEquipId!)?.name ?? ''}';
    _showKillToast(
      '击杀 +${result.yuanbao}元宝$dropped',
    );
  }

  /// 一只小怪被打死：按这只怪自己的表结算（元宝 /
  /// 12% 掉装备，走原来 killMonster 那套）。
  Future<void> _onMinionKilled(GameMonster monster) async {
    final result = await _game.killMonster(monster);
    final dropped = result.droppedEquipId == null
        ? ''
        : '，掉落${gameEquipmentById(result.droppedEquipId!)?.name ?? ''}';
    _showKillToast(
      '击杀${monster.name} +${result.yuanbao}元宝$dropped',
    );
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        _game,
        ActressDropService.instance,
        CultivationService.instance.snapshotNotifier,
        GameSoundService.instance.musicMutedNotifier,
        GameSoundService.instance.sfxMutedNotifier,
      ]),
      builder: (context, _) {
        final snapshot = CultivationService.instance.snapshot;
        final realm = snapshot.realm;
        final realmShort = _realmShort(realm.displayName);
        final currentThreshold = realm.realm.threshold;
        final nextThreshold = realm.xpToNext > 0
            ? currentThreshold + realm.xpToNext
            : null;
        final xpRatio = nextThreshold == null
            ? 1.0
            : ((snapshot.totalXp - currentThreshold) /
                    (nextThreshold - currentThreshold))
                .clamp(0.0, 1.0);
        final xpLabel = nextThreshold == null
            ? '$realmShort ${snapshot.totalXp}/封顶'
            : '$realmShort ${snapshot.totalXp}/$nextThreshold';
        final offline = _game.lastOfflineReward;
        return Stack(
          fit: StackFit.expand,
          children: [
            // 全屏战场：常驻挂载、打开直达，不断局，
            // BOSS 血量接着打。
            GameBattleStage(
                monster: _currentMonster,
                heroPower: _game.power,
                heroMaxHp: _heroMaxHp,
                profession: snapshot.profession,
                heroName: snapshot.username,
                heroRealm: realmShort,
                heroIsFemale:
                    snapshot.gender == CultivationGender.female,
                heroXp: snapshot.totalXp,
                dungeonName: _dungeonName,
                xpLabel: xpLabel,
                xpRatio: xpRatio,
                heroCostume:
                    cultivationCostumeById(snapshot.costumeId),
                active: widget.active,
                onMonsterKilled: _onMonsterKilled,
                onMinionKilled: _onMinionKilled,
                onHeroStrike: (_) {},
              onOpenShop: () => _openSheet(context, _ShopSheet()),
              onOpenTasks: () => _openSheet(context, _TasksSheet()),
              onOpenProfile: () => _openSheet(context, _ProfileSheet()),
              onOpenFunctions: () =>
                  _openSheet(context, _FunctionsSheet(
                    onOpen: (kind) => _openFunction(context, kind),
                  )),
              onOpenAnnounce: () =>
                  _openSheet(context, _AnnounceSheet()),
            ),
            // 顶部栏（人界篇式，两排）：常驻显示。
            // 第一排：左上圆形头像 + 名字 + 境界进度条，
            // 右边静音 / 离开 / 金色“观影”；
            // 第二排：左边元宝，右边一排菱形金色功能图标
            // （人物 / 装备 / 任务 / 爬塔 / 修炼 / 设置，
            // 点开都是原有弹窗）。
            Positioned(
              top: MediaQuery.paddingOf(context).top + 6,
              left: 12,
              right: 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      GameHeroPortrait(
                        isFemale:
                            snapshot.gender == CultivationGender.female,
                        size: 44,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    snapshot.username,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13,
                                      fontWeight: FontWeight.w800,
                                      shadows: [
                                        Shadow(
                                          color: Colors.black87,
                                          blurRadius: 4,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    realmShort,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Color(0xFFFFD54F),
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 4),
                            Container(
                              width: 100,
                              height: 4,
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.6),
                                borderRadius: BorderRadius.circular(2),
                              ),
                              child: FractionallySizedBox(
                                alignment: Alignment.centerLeft,
                                widthFactor: xpRatio.clamp(0.0, 1.0),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFD4A017),
                                    borderRadius: BorderRadius.circular(2),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _TopIconButton(
                        icon: GameSoundService.instance.allMuted
                            ? LucideIcons.volume_x
                            : LucideIcons.volume_2,
                        onTap: () async {
                          final target =
                              !GameSoundService.instance.allMuted;
                          await GameSoundService.instance.setAllMuted(target);
                        },
                      ),
                      const SizedBox(width: 8),
                      _TopTextButton(
                        label: '离开',
                        onTap: widget.onExit,
                      ),
                      const SizedBox(width: 8),
                      _SwitchVideoButton(onTap: widget.onSwitchToVideo),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      _TopPill(
                        icon: LucideIcons.coins,
                        text: '${_game.yuanbao}',
                        color: moyiGold,
                      ),
                      const Spacer(),
                      _TopDiamond(
                        label: '人物',
                        icon: LucideIcons.user,
                        onTap: () => _openSheet(context, _ProfileSheet()),
                      ),
                      _TopDiamond(
                        label: '装备',
                        icon: LucideIcons.shield,
                        onTap: () => _openSheet(context, _EquipmentSheet()),
                      ),
                      _TopDiamond(
                        label: '任务',
                        icon: LucideIcons.scroll_text,
                        onTap: () => _openSheet(context, _TasksSheet()),
                      ),
                      _TopDiamond(
                        label: '爬塔',
                        icon: LucideIcons.layers,
                        onTap: () => _openSheet(context, _TowerSheet()),
                      ),
                      _TopDiamond(
                        label: '修炼',
                        icon: LucideIcons.gift,
                        onTap: () => _openSheet(context, _RewardsSheet()),
                      ),
                      _TopDiamond(
                        label: '设置',
                        icon: LucideIcons.settings,
                        onTap: () => _openSheet(
                          context,
                          _SettingsSheet(onExit: widget.onExit),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            // 离线收益横幅（进游戏时弹一次）。
            if (offline != null && !_offlineBannerDismissed)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 118,
                left: 24,
                right: 24,
                child: GestureDetector(
                  onTap: () {
                    setState(() => _offlineBannerDismissed = true);
                    _game.clearOfflineReward();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          Colors.amber.shade700,
                          Colors.amber.shade500,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.4),
                          blurRadius: 12,
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          LucideIcons.moon_star,
                          color: Colors.white,
                          size: 18,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '离线${offline.seconds ~/ 3600}小时'
                            '${(offline.seconds % 3600) ~/ 60}分：'
                            '+${offline.yuanbao}元宝'
                            '${offline.drops > 0 ? ' · 爆到 ${offline.drops} 位演员已入库' : ''}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        const Icon(
                          LucideIcons.x,
                          color: Colors.white,
                          size: 16,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // 击杀结算提示。
            if (_killToast != null)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 168,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Text(
                      _killToast!,
                      style: const TextStyle(
                        color: moyiGold,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            // 爆女优男优播报卡（自动入库、无按钮、计时收起）。
            if (_dropEntries.isNotEmpty)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 214,
                left: 0,
                right: 0,
                child: Center(
                  child: GameActressDropToast(entries: _dropEntries),
                ),
              ),
            // 女优库没导入时掉落暂停的小提示（不报错、不挡操作）。
            if (_dropEntries.isEmpty &&
                ActressDropService.instance.initialized &&
                !ActressDropService.instance.poolLoaded)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 214,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: const Text(
                      '女优库未导入 · 爆演员暂停',
                      style: TextStyle(color: Colors.white70, fontSize: 11),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// 功能菜单里点开某一项：先关菜单，再开对应弹窗。
  void _openFunction(BuildContext context, _FunctionKind kind) {
    Navigator.of(context).pop();
    switch (kind) {
      case _FunctionKind.shop:
        _openSheet(context, _ShopSheet());
      case _FunctionKind.inventory:
        _openSheet(context, _InventorySheet());
      case _FunctionKind.tasks:
        _openSheet(context, _TasksSheet());
      case _FunctionKind.tower:
        _openSheet(context, _TowerSheet());
      case _FunctionKind.profile:
        _openSheet(context, _ProfileSheet());
      case _FunctionKind.equipment:
        _openSheet(context, _EquipmentSheet());
      case _FunctionKind.rewards:
        _openSheet(context, _RewardsSheet());
      case _FunctionKind.film:
        _openSheet(context, _FilmSheet(
          onOpenFilmTab: widget.onOpenFilmTab,
          onOpenDramaTab: widget.onOpenDramaTab,
        ));
      case _FunctionKind.settings:
        _openSheet(context, _SettingsSheet(onExit: widget.onExit));
    }
  }

  /// 底部弹窗（深色底，内容可滚动，游戏在后面照常打）。
  ///
  /// 竖滑只滚内容，不抢弹窗本身：不用 DraggableScrollableSheet——
  /// 它会先把竖滑拿去伸缩弹窗（原来 initial 0.72 / min 0.4，内容
  /// 要等弹窗撑到顶才开始滚；滑到底还把弹窗收掉、看着像页面被
  /// 刷新；把 min/max/initial 全锁 0.92 更糟，isAtMin 与 isAtMax
  /// 同时为真，上滑增量永远去撑一个到顶的 extent、被 clamp 吃掉，
  /// 内容一次都滚不动）。现在是普通 SingleChildScrollView，高度按
  /// 内容走、上限 0.92 屏，竖滑直达内容；下滑关闭也禁掉
  /// （enableDrag: false），关弹窗点标题栏的 ×、点弹窗外面或返回键。
  Future<void> _openSheet(BuildContext context, Widget child) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: moyiSheetFill,
      enableDrag: false,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (context) => ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.92,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: SingleChildScrollView(
                physics: const ClampingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
                child: child,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 功能菜单项。
enum _FunctionKind {
  shop,
  inventory,
  tasks,
  tower,
  profile,
  equipment,
  rewards,
  film,
  settings,
}

/// 顶部小 pill（元宝 / 境界）。
class _TopPill extends StatelessWidget {
  const _TopPill({
    required this.icon,
    required this.text,
    required this.color,
  });

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

/// 顶部菱形金色功能图标（人界篇式）：金色菱形 + 白色图标，
/// 下面 9px 白字标签；点开对应原有弹窗。
class _TopDiamond extends StatelessWidget {
  const _TopDiamond({
    required this.label,
    required this.icon,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(left: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Transform.rotate(
              angle: math.pi / 4,
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [Color(0xFFFFD54F), Color(0xFF8D6E00)],
                  ),
                  border: Border.all(
                    color: const Color(0xFFFFD54F),
                    width: 1.2,
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.amber.withValues(alpha: 0.45),
                      blurRadius: 6,
                    ),
                  ],
                ),
                child: Transform.rotate(
                  angle: -math.pi / 4,
                  child: Icon(icon, size: 13, color: Colors.white),
                ),
              ),
            ),
            const SizedBox(height: 3),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white70,
                fontSize: 9,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部圆形图标钮（静音）。
class _TopIconButton extends StatelessWidget {
  const _TopIconButton({required this.icon, required this.onTap});

  final IconData icon;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          shape: BoxShape.circle,
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.2),
          ),
        ),
        child: Icon(icon, size: 18, color: Colors.white),
      ),
    );
  }
}

/// 顶部文字钮（离开）。
class _TopTextButton extends StatelessWidget {
  const _TopTextButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(19),
          border: Border.all(
            color: Colors.white.withValues(alpha: 0.25),
          ),
        ),
        child: Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// 右上角醒目的金色“观影”切换钮：点一下 3D 翻转切到观影界面。
class _SwitchVideoButton extends StatelessWidget {
  const _SwitchVideoButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [Colors.amber.shade600, Colors.amber.shade400],
          ),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
          boxShadow: [
            BoxShadow(
              color: Colors.amber.withValues(alpha: 0.55),
              blurRadius: 14,
              spreadRadius: 1,
            ),
          ],
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.clapperboard, size: 18, color: Colors.white),
            SizedBox(width: 6),
            Text(
              '观影',
              style: TextStyle(
                color: Colors.white,
                fontSize: 15,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 弹窗标题行。showClose 只给各弹窗顶栏的标题：弹窗已禁下滑关闭，
/// × 是关弹窗的口子（页内小标题不用）。
class _SheetTitle extends StatelessWidget {
  const _SheetTitle({required this.title, this.trailing, this.showClose = false});

  final String title;
  final Widget? trailing;
  final bool showClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 20,
            decoration: BoxDecoration(
              color: moyiGold,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          const Spacer(),
          ?trailing,
          if (showClose)
            GestureDetector(
              onTap: () => Navigator.of(context).pop(),
              child: const Padding(
                padding: EdgeInsets.only(left: 8),
                child: Icon(LucideIcons.x, color: Colors.white70, size: 20),
              ),
            ),
        ],
      ),
    );
  }
}

/// 弹窗里的小操作按钮。
class _SheetButton extends StatelessWidget {
  const _SheetButton({
    required this.label,
    required this.onTap,
    this.enabled = true,
    this.gold = true,
  });

  final String label;
  final VoidCallback onTap;
  final bool enabled;
  final bool gold;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: enabled
              ? (gold
                  ? moyiGold.withValues(alpha: 0.25)
                  : Colors.white.withValues(alpha: 0.12))
              : moyiDarkCardFill,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: enabled
                ? moyiGold
                : Colors.white.withValues(alpha: 0.1),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: enabled ? Colors.white : Colors.white38,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}

/// 装备 / 背包物品金框格子：金边小方格 + 装备名首字，
/// 右下角数量角标（多件时显示 ×N）。
class _GoldItemTile extends StatelessWidget {
  const _GoldItemTile({required this.label, this.count});

  final String label;
  final int? count;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Container(
          width: 46,
          height: 46,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(
              color: const Color(0xFFD4A017),
              width: 1.5,
            ),
          ),
          child: Text(
            label.isNotEmpty ? label[0] : '装',
            style: const TextStyle(
              color: Color(0xFFFFD54F),
              fontSize: 20,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        if (count != null && count! > 1)
          Positioned(
            right: -4,
            bottom: -4,
            child: Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xFFC62828),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFFD54F)),
              ),
              child: Text(
                '×$count',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 弹窗里的一行（名 + 说明 + 右侧按钮）。
class _SheetRow extends StatelessWidget {
  const _SheetRow({
    required this.title,
    required this.subtitle,
    required this.action,
    this.leading,
  });

  final String title;
  final String subtitle;
  final Widget action;

  /// 行首小格（如装备金框格子），没有就不占位。
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: moyiDarkCardFill,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          if (leading != null) ...[
            leading!,
            const SizedBox(width: 10),
          ],
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: const TextStyle(
                    color: Colors.white60,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          action,
        ],
      ),
    );
  }
}

void _snack(BuildContext context, String text) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(text),
      duration: const Duration(seconds: 2),
    ),
  );
}

/// 功能菜单：商城 / 背包 / 任务 / 爬塔 / 人物 / 装备 /
/// 领取 / 影视 / 设置，点开对应弹窗。
class _FunctionsSheet extends StatelessWidget {
  const _FunctionsSheet({required this.onOpen});

  final ValueChanged<_FunctionKind> onOpen;

  @override
  Widget build(BuildContext context) {
    const items = <(_FunctionKind, String, IconData)>[
      (_FunctionKind.shop, '商城', LucideIcons.shopping_bag),
      (_FunctionKind.inventory, '背包', LucideIcons.backpack),
      (_FunctionKind.tasks, '任务', LucideIcons.scroll_text),
      (_FunctionKind.tower, '爬塔', LucideIcons.layers),
      (_FunctionKind.profile, '人物', LucideIcons.user),
      (_FunctionKind.equipment, '装备', LucideIcons.shield),
      (_FunctionKind.rewards, '领取', LucideIcons.gift),
      (_FunctionKind.film, '影视', LucideIcons.clapperboard),
      (_FunctionKind.settings, '设置', LucideIcons.settings),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SheetTitle(title: '功能', showClose: true),
        GridView.count(
          crossAxisCount: 3,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 10,
          crossAxisSpacing: 10,
          childAspectRatio: 1.25,
          children: [
            for (final (kind, label, icon) in items)
              GestureDetector(
                onTap: () => onOpen(kind),
                child: Container(
                  decoration: BoxDecoration(
                    color: moyiDarkCardFill,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.1),
                    ),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icon, color: moyiGold, size: 24),
                      const SizedBox(height: 6),
                      Text(
                        label,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 商城：法宝盲盒（元宝买；修为丹药/符箓已随燃料更换下架）。
class _ShopSheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(
              title: '商城',
              showClose: true,
              trailing: Text(
                '元宝 ${game.yuanbao}',
                style: const TextStyle(
                  color: moyiGold,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            for (final item in gameShopItems)
              _SheetRow(
                title: '${item.name} · ${item.price}元宝',
                subtitle: item.desc,
                action: _SheetButton(
                  label: '购买',
                  enabled: game.yuanbao >= item.price,
                  onTap: () async {
                    final result = await game.buyShop(item.id);
                    if (!context.mounted) return;
                    _snack(context, result ?? '元宝不够');
                  },
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 背包：已拥有的装备，穿戴 / 强化 / 分解；自动合成与自动补材料开关。
class _InventorySheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        final owned = game.ownedEquip.entries
            .map((e) => (equip: gameEquipmentById(e.key), count: e.value))
            .where((row) => row.equip != null)
            .toList();
        final synth = game.lastSynthesizeResults;
        final recycled = game.lastAutoRecycleNames;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(
              title: '背包',
              showClose: true,
              trailing: Text(
                '元宝 ${game.yuanbao}',
                style: const TextStyle(
                  color: moyiGold,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (synth.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: moyiGold.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final result in synth)
                      Text(
                        '自动合成：${gameEquipmentById(result.resultId)?.name ?? ''}（${gameEquipQualityName(gameEquipmentById(result.resultId)?.quality ?? GameEquipQuality.white)}）${result.yuanbaoCost > 0 ? ' · 补材料花 ${result.yuanbaoCost} 元宝' : ''}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                        ),
                      ),
                    const SizedBox(height: 6),
                    _SheetButton(
                      label: '知道了',
                      gold: false,
                      onTap: () => game.clearSynthesizeResults(),
                    ),
                  ],
                ),
              ),
            if (recycled.isNotEmpty)
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: moyiGold.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自动回收 ${recycled.length} 件装备（+${game.lastAutoRecycleYuanbao} 元宝）：${recycled.length > 5 ? '${recycled.take(5).join('、')}等' : recycled.join('、')}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _SheetButton(
                      label: '知道了',
                      gold: false,
                      onTap: () => game.clearAutoRecycleResults(),
                    ),
                  ],
                ),
              ),
            _SheetRow(
              title: '自动合成：${game.autoSynthesizeEnabled ? '开' : '关'}',
              subtitle:
                  '3 件同品质同部位自动合成高一档（3 绿→1 蓝，以此类推到七彩）；差 1 件时自动花元宝补（白 10 / 绿 20 / 蓝 40 / 紫 80 / 橙 160 / 红 320）',
              action: Switch(
                value: game.autoSynthesizeEnabled,
                onChanged: (value) async {
                  await game.setAutoSynthesize(value);
                },
              ),
            ),
            _SheetRow(
              title: '自动补材料：${game.autoRefineMaterialEnabled ? '开' : '关'}',
              subtitle: '强化元宝不够时，自动分解多余的低级装备补元宝（七彩不分）',
              action: Switch(
                value: game.autoRefineMaterialEnabled,
                onChanged: (value) async {
                  await game.setAutoRefineMaterial(value);
                },
              ),
            ),
            _SheetRow(
              title: '立即合成',
              subtitle: '把背包里所有满 3 件的同品质同部位合成高一档',
              action: _SheetButton(
                label: '合成',
                onTap: () async {
                  final results = game.synthesizeAll();
                  await game.persist();
                  if (!context.mounted) return;
                  if (results.isEmpty) {
                    _snack(context, '没有满 3 件可合成的装备');
                  } else {
                    final names = [
                      for (final r in results)
                        gameEquipmentById(r.resultId)?.name ?? '',
                    ].join('、');
                    _snack(context, '合成出：$names');
                  }
                },
              ),
            ),
            _SheetRow(
              title: '自动回收：${game.autoRecycleEnabled ? '开' : '关'}',
              subtitle:
                  '多余装备自动换元宝（白 5 / 绿 10 / 蓝 20 / 紫 40 / 橙 80 / 红 160）；每档留够合一次的料、已穿戴的不动、七彩不回收',
              action: Switch(
                value: game.autoRecycleEnabled,
                onChanged: (value) async {
                  await game.setAutoRecycle(value);
                },
              ),
            ),
            _SheetRow(
              title: '立即回收',
              subtitle: '把背包里多余的装备换成元宝（留够合一次的料）',
              action: _SheetButton(
                label: '回收',
                onTap: () async {
                  final gained = game.recycleSurplus();
                  await game.persist();
                  if (!context.mounted) return;
                  if (gained <= 0) {
                    _snack(context, '没有多余的装备可回收');
                  } else {
                    _snack(context, '回收得 $gained 元宝');
                  }
                },
              ),
            ),
            if (owned.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(
                  child: Text(
                    '背包还是空的，去打怪掉装备吧',
                    style: TextStyle(color: Colors.white60, fontSize: 13),
                  ),
                ),
              ),
            for (final row in owned)
              _SheetRow(
                leading: _GoldItemTile(
                  label: row.equip!.name,
                  count: row.count,
                ),
                title:
                    '${row.equip!.name} · ${gameEquipQualityName(row.equip!.quality)}'
                    '${row.count > 1 ? ' ×${row.count}' : ''}',
                subtitle:
                    '${gameEquipSlotName(row.equip!.slot)} 攻+${row.equip!.attack} '
                    '防+${row.equip!.defense} 血+${row.equip!.hp}'
                    ' · 强化 Lv.${game.refine[row.equip!.id] ?? 0}'
                    ' · ${gameEquipDropSource(row.equip!.quality)}',
                action: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _SheetButton(
                      label:
                          game.equipped[row.equip!.slot.name] == row.equip!.id
                              ? '已穿戴'
                              : '穿戴',
                      gold: false,
                      enabled:
                          game.equipped[row.equip!.slot.name] != row.equip!.id,
                      onTap: () async {
                        final ok = await game.equip(row.equip!.id);
                        if (!context.mounted) return;
                        if (!ok) _snack(context, '境界不够，穿不上');
                      },
                    ),
                    const SizedBox(width: 8),
                    _SheetButton(
                      label:
                          '强化 ${20 * ((game.refine[row.equip!.id] ?? 0) + 1)}',
                      enabled: (game.refine[row.equip!.id] ?? 0) <
                              gameEquipRefineMax &&
                          (game.yuanbao >=
                                  20 *
                                      ((game.refine[row.equip!.id] ?? 0) + 1) ||
                              game.autoRefineMaterialEnabled),
                      onTap: () async {
                        final ok = await game.refineEquip(row.equip!.id);
                        if (!context.mounted) return;
                        if (!ok) {
                          _snack(context, '元宝不够或已满级');
                        } else if (game.lastAutoSalvageNames.isNotEmpty) {
                          _snack(
                            context,
                            '强化成功，自动分解补材料：${game.lastAutoSalvageNames.join('、')}',
                          );
                        }
                      },
                    ),
                    const SizedBox(width: 8),
                    _SheetButton(
                      label:
                          '分解 +${gameEquipSalvageValue(row.equip!.quality)}',
                      gold: false,
                      enabled: row.equip!.quality !=
                              GameEquipQuality.rainbow &&
                          row.count >
                              (game.equipped[row.equip!.slot.name] ==
                                      row.equip!.id
                                  ? 1
                                  : 0),
                      onTap: () async {
                        final value =
                            await game.salvageEquip(row.equip!.id);
                        if (!context.mounted) return;
                        _snack(
                          context,
                          value > 0 ? '分解得 $value 元宝' : '这件不能分解',
                        );
                      },
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

/// 任务：推图 12 章 + 养成 5 项 + 乱星海狩猎。
class _TasksSheet extends StatefulWidget {
  @override
  State<_TasksSheet> createState() => _TasksSheetState();
}

class _TasksSheetState extends State<_TasksSheet> {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        final nextChapter = game.mapChapterIndex + 1;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SheetTitle(title: '任务 · 主线推图', showClose: true),
            for (var i = 0; i < gameChapters.length; i++)
              _SheetRow(
                title:
                    '第${i + 1}章 ${gameChapters[i].title} · ${gameChapters[i].dungeon}',
                subtitle:
                    '${gameChapters[i].subtitle} '
                    '奖励 +${gameChapters[i].yuanbaoReward}元宝 · 通关必爆一位演员',
                action: _SheetButton(
                  label: i < nextChapter
                      ? '已通关'
                      : (i == nextChapter ? '挑战' : '未到'),
                  enabled: i == nextChapter,
                  onTap: () async {
                    final yuanbao = await game.completeChapter(i);
                    if (!context.mounted) return;
                    _snack(
                      context,
                      yuanbao == null ? '战力或修为不够' : '通关 +$yuanbao元宝',
                    );
                  },
                ),
              ),
            const SizedBox(height: 8),
            const _SheetTitle(title: '养成任务'),
            for (final quest in gameTrainingQuests)
              _SheetRow(
                title: quest.title,
                subtitle:
                    '${quest.subtitle} 奖励 '
                    '+${quest.yuanbaoReward}元宝',
                action: _SheetButton(
                  label: game.completedTraining.contains(quest.id)
                      ? '已完成'
                      : '领取',
                  enabled:
                      !game.completedTraining.contains(quest.id),
                  onTap: () async {
                    final ok = await game.completeTraining(quest.id);
                    if (!context.mounted) return;
                    if (!ok) _snack(context, '修为不够');
                  },
                ),
              ),
            const SizedBox(height: 8),
            FutureBuilder<int>(
              future: game.huntsLeft(),
              builder: (context, snapshot) {
                final left = snapshot.data ?? gameHuntPerDay;
                return _SheetRow(
                  title: '乱星海狩猎 · 今天还剩 $left 次',
                  subtitle: '每次 +20 元宝，30% 掉装备',
                  action: _SheetButton(
                    label: '狩猎',
                    enabled: left > 0,
                    onTap: () async {
                      final result = await game.hunt();
                      if (!context.mounted) return;
                      if (result == null) {
                        _snack(context, '今天次数用完了');
                      } else {
                        setState(() {});
                        _snack(context, '狩猎 +20元宝');
                      }
                    },
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// 爬塔：试炼塔 30 层，按副本分组。
class _TowerSheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        final groups = <String, List<GameTowerFloor>>{};
        for (final floor in gameTowerFloors) {
          (groups[floor.dungeon] ??= []).add(floor);
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(
              title: '试炼塔 · 已通 ${game.towerFloor}/30 层',
              showClose: true,
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 4),
              child: Text(
                '每层难度随层数上涨，备好装备再来；通关 30 层得一件七彩装备。',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
            for (final entry in groups.entries) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8, bottom: 4),
                child: Text(
                  entry.key,
                  style: const TextStyle(
                    color: moyiGold,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              for (final floor in entry.value)
                _SheetRow(
                  title:
                      '第${floor.floor}层 · ${gameMonsterById(floor.monsterId).name}',
                  subtitle:
                      '建议战力 ${floor.requiredPower} · '
                      '奖励 +${floor.yuanbaoReward}元宝',
                  action: _SheetButton(
                    label: floor.floor <= game.towerFloor
                        ? '已过'
                        : (floor.floor == game.towerFloor + 1
                            ? '挑战'
                            : '未到'),
                    enabled: floor.floor == game.towerFloor + 1,
                    onTap: () async {
                      final result =
                          await game.challengeTower(floor.floor);
                      if (!context.mounted) return;
                      _snack(
                        context,
                        result == null
                            ? '战力不够'
                            : '通关 +${result.yuanbao}元宝',
                      );
                    },
                  ),
                ),
            ],
          ],
        );
      },
    );
  }
}

/// 人物：全身立在发光台上（不是卡片头像），名字原样显示，
/// ID 另起一行，可改名、可换职业。
/// 人物页属性格：半透明深色面板 + 金边，上面小字名、下面大字值。
class _ProfileStatCell extends StatelessWidget {
  const _ProfileStatCell({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: const Color(0xFFD4A017).withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: const TextStyle(color: Colors.white60, fontSize: 11),
          ),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(
              color: Color(0xFFFFD54F),
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileSheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        game,
        CultivationService.instance.snapshotNotifier,
      ]),
      builder: (context, _) {
        final snapshot = CultivationService.instance.snapshot;
        final realm = snapshot.realm;
        final maxHp = 1000 + game.level * 100;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SheetTitle(title: '人物', showClose: true),
            Center(
              child: GameHeroFullPortrait(
                isFemale: snapshot.gender == CultivationGender.female,
                width: 300,
                height: 380,
              ),
            ),
            const SizedBox(height: 10),
            Center(
              child: Text(
                snapshot.username,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ),
            Center(
              child: Text(
                'ID：${snapshot.userId}',
                style: const TextStyle(
                  color: Colors.white60,
                  fontSize: 12,
                ),
              ),
            ),
            const SizedBox(height: 4),
            Center(
              child: Text(
                '${realm.displayName} · ${realm.levelLabel} · ${snapshot.profession}',
                style: const TextStyle(
                  color: moyiGold,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 2.2,
              children: [
                _ProfileStatCell(label: '战力', value: '${game.power}'),
                _ProfileStatCell(label: '血量', value: '$maxHp'),
                _ProfileStatCell(label: '攻击', value: '${game.power}'),
                _ProfileStatCell(label: '防御', value: '${game.level * 5}'),
                _ProfileStatCell(
                  label: '修为',
                  value: '${snapshot.totalXp}',
                ),
                _ProfileStatCell(label: '元宝', value: '${game.yuanbao}'),
              ],
            ),
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.08),
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                _SheetRow(
                  title: '战力 ${game.power} · 血量 $maxHp',
                  subtitle:
                      '攻击 ${game.power}（境界 +${game.basePower} / 装备 +${game.equipPower}）'
                      ' · 防御 ${game.level * 5} · '
                      '修为 ${snapshot.totalXp} · 元宝 ${game.yuanbao}',
                  action: _SheetButton(
                    label: '改名',
                    gold: false,
                    onTap: () => _showRenameDialog(context, snapshot.username),
                  ),
                ),
                _SheetRow(
                  title: '职业：${snapshot.profession}',
                  subtitle: '换职业后打坐小人与游戏大招跟着换',
                  action: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final profession in cultivationProfessions)
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _SheetButton(
                            label: profession,
                            gold: snapshot.profession == profession,
                            enabled: snapshot.profession != profession,
                            onTap: () async {
                              await CultivationService.instance
                                  .setProfession(profession);
                            },
                          ),
                        ),
                    ],
                  ),
                ),
                _SheetRow(
                  title: '击杀 ${game.totalKills} · 爬塔 ${game.towerFloor}/30 层',
                  subtitle:
                      '推图第 ${game.mapChapterIndex + 1}/12 章',
                  action: const SizedBox.shrink(),
                ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _showRenameDialog(
    BuildContext context,
    String currentName,
  ) async {
    final controller = TextEditingController(text: currentName);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => XpAlertDialog(
        backgroundColor: moyiSheetFill,
        title: const Text(
          '改名',
          style: TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: controller,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: '输入新名字',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          _SheetButton(
            label: '取消',
            gold: false,
            onTap: () => Navigator.of(context).pop(),
          ),
          _SheetButton(
            label: '确定',
            onTap: () =>
                Navigator.of(context).pop(controller.text.trim()),
          ),
        ],
      ),
    );
    if (name != null && name.isNotEmpty && name != currentName) {
      await CultivationService.instance.renameUser(name);
    }
  }
}

/// 装备：4 个栏位，强化 / 脱下。
class _EquipmentSheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(
              title:
                  '装备 · 战力 ${game.power}（境界 ${game.basePower} + 装备 ${game.equipPower}）',
              showClose: true,
            ),
            const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text(
                '战力主要靠装备：七彩只能合成（3 件红同部位）或通关试炼塔 30 层获得，不直接掉落；强化每级 +12% 属性。',
                style: TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ),
            for (final slot in GameEquipSlot.values)
              Builder(
                builder: (context) {
                  final equip = game.equippedIn(slot);
                  final refineLevel =
                      equip == null ? 0 : (game.refine[equip.id] ?? 0);
                  return _SheetRow(
                    leading: equip == null
                        ? null
                        : _GoldItemTile(label: equip.name),
                    title: equip == null
                        ? '${gameEquipSlotName(slot)}：空'
                        : '${gameEquipSlotName(slot)}：${equip.name} '
                            '· ${gameEquipQualityName(equip.quality)} '
                            'Lv.$refineLevel',
                    subtitle: equip == null
                        ? '背包里穿戴一件'
                        : '攻+${equip.attack} 防+${equip.defense} '
                            '血+${equip.hp}（品质倍率 ×${gameEquipQualityPowerMultiplier(equip.quality)}，强化每级 +12%）',
                    action: equip == null
                        ? const SizedBox.shrink()
                        : Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _SheetButton(
                                label:
                                    '强化 ${20 * (refineLevel + 1)}',
                                enabled: refineLevel < gameEquipRefineMax &&
                                    (game.yuanbao >= 20 * (refineLevel + 1) ||
                                        game.autoRefineMaterialEnabled),
                                onTap: () async {
                                  final ok = await game
                                      .refineEquip(equip.id);
                                  if (!context.mounted) return;
                                  if (!ok) {
                                    _snack(context, '元宝不够或已满级');
                                  } else if (game
                                      .lastAutoSalvageNames.isNotEmpty) {
                                    _snack(
                                      context,
                                      '强化成功，自动分解补材料：${game.lastAutoSalvageNames.join('、')}',
                                    );
                                  }
                                },
                              ),
                              const SizedBox(width: 8),
                              _SheetButton(
                                label: '脱下',
                                gold: false,
                                onTap: () async {
                                  await game.unequip(slot);
                                },
                              ),
                            ],
                          ),
                  );
                },
              ),
          ],
        );
      },
    );
  }
}

/// 领取：离线收益、狩猎（掌天瓶/双倍符已随燃料更换退场）。
class _RewardsSheet extends StatefulWidget {
  @override
  State<_RewardsSheet> createState() => _RewardsSheetState();
}

class _RewardsSheetState extends State<_RewardsSheet> {
  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      // 化神礼包行要跟修为快照刷新（领取后置灰、升境后显
      // 「已达化神」），故合并监听 GameService 与修为快照。
      animation: Listenable.merge([
        game,
        CultivationService.instance.snapshotNotifier,
      ]),
      builder: (context, _) {
        final offline = game.lastOfflineReward;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _SheetTitle(title: '领取', showClose: true),
            if (offline != null)
              _SheetRow(
                title:
                    '离线收益：+${offline.yuanbao}元宝'
                    '${offline.drops > 0 ? ' · 爆到 ${offline.drops} 位演员已入库' : ''}',
                subtitle: '离开 ${offline.seconds ~/ 60} 分钟的挂机收益',
                action: _SheetButton(
                  label: '知道了',
                  gold: false,
                  onTap: () => game.clearOfflineReward(),
                ),
              ),
            Builder(
              builder: (context) {
                final cultivation = CultivationService.instance;
                final snap = cultivation.snapshot;
                final huashenThreshold = cultivationRealms
                    .firstWhere((realm) => realm.name == '化神期')
                    .threshold;
                final claimed = snap.huashenGiftClaimed;
                final reached = snap.totalXp >= huashenThreshold;
                return _SheetRow(
                  title: '化神礼包',
                  subtitle: '领取后直升化神期',
                  action: _SheetButton(
                    label: claimed
                        ? '已领取'
                        : (reached ? '已达化神' : '领取'),
                    enabled: !claimed && !reached,
                    onTap: () async {
                      final result = await cultivation.claimHuashenGift();
                      if (!context.mounted) return;
                      switch (result.status) {
                        case HuashenGiftStatus.claimed:
                          _snack(context, '礼包领取成功，已直升化神期');
                        case HuashenGiftStatus.alreadyClaimed:
                          _snack(context, '礼包已领取');
                        case HuashenGiftStatus.alreadyReached:
                          _snack(context, '已达化神，无需领取');
                      }
                    },
                  ),
                );
              },
            ),
            FutureBuilder<int>(
              future: game.huntsLeft(),
              builder: (context, snapshot) {
                final left = snapshot.data ?? gameHuntPerDay;
                return _SheetRow(
                  title: '乱星海狩猎 · 今天还剩 $left 次',
                  subtitle: '每次 +20 元宝，30% 掉装备',
                  action: _SheetButton(
                    label: '狩猎',
                    enabled: left > 0,
                    onTap: () async {
                      final result = await game.hunt();
                      if (!context.mounted) return;
                      if (result == null) {
                        _snack(context, '今天次数用完了');
                      } else {
                        setState(() {});
                        _snack(context, '狩猎 +20元宝');
                      }
                    },
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// 影视：短剧在前 + 13 个成人站点节点（通关节点，点亮能看，
/// 看一次扣元宝；普通影视站不扣，只成人站扣）。
/// 扣费记录里的时间：只显示时:分。
String _spendTimeText(int millis) {
  final time = DateTime.fromMillisecondsSinceEpoch(millis);
  return '${time.hour.toString().padLeft(2, '0')}:'
      '${time.minute.toString().padLeft(2, '0')}';
}

/// 扣费记录里的入口：游戏节点进站 / 影视区详情页 / 直接播放。
String _spendSourceText(String source) => switch (source) {
      'game' => '进站（旧）',
      'detail' => '详情页',
      'play' => '直接播放',
      _ => source,
    };

class _FilmSheet extends StatelessWidget {
  const _FilmSheet({
    required this.onOpenFilmTab,
    required this.onOpenDramaTab,
  });

  final VoidCallback onOpenFilmTab;
  final VoidCallback onOpenDramaTab;

  @override
  Widget build(BuildContext context) {
    final game = GameService.instance;
    return AnimatedBuilder(
      animation: game,
      builder: (context, _) {
        final xp = game.totalXp;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _SheetTitle(
              title: '影视',
              showClose: true,
              trailing: Text(
                '元宝 ${game.yuanbao}',
                style: const TextStyle(
                  color: moyiGold,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            SizedBox(
              width: double.infinity,
              child: _SheetButton(
                label: '短剧区（不扣元宝）',
                onTap: () {
                  Navigator.of(context).pop();
                  onOpenDramaTab();
                },
              ),
            ),
            const SizedBox(height: 12),
            const Text(
              '成人站点：进站免费（境界与塔层够了就能进，不扣元宝）；'
              '影视区进站免费，点一部片子进详情页再扣 20 元宝，同一部'
              '片子一次进入只扣一次。去打怪爬塔做任务赚元宝；普通影视站不扣。',
              style: TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 3,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.1,
              children: [
                for (final node in gameSiteNodes)
                  Builder(
                    builder: (context) {
                      final unlocked =
                          node.unlocked(xp, game.towerFloor);
                      return GestureDetector(
                        onTap: unlocked
                            ? () async {
                                final outcome =
                                    await game.tryEnterAdultSite(
                                  node.coreId,
                                  label: node.label,
                                  source: 'game',
                                );
                                if (!context.mounted) return;
                                if (outcome.allowed) {
                                  Navigator.of(context).pop();
                                  onOpenFilmTab();
                                } else {
                                  _snack(context, '进站失败，稍后再试');
                                }
                              }
                            : null,
                        child: Container(
                          decoration: BoxDecoration(
                            color: unlocked
                                ? moyiGold.withValues(alpha: 0.5)
                                : Colors.white.withValues(alpha: 0.05),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: unlocked
                                  ? moyiGold
                                  : Colors.white.withValues(alpha: 0.1),
                            ),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(
                                unlocked
                                    ? LucideIcons.play
                                    : LucideIcons.lock,
                                color: unlocked
                                    ? moyiGold
                                    : Colors.white38,
                                size: 20,
                              ),
                              const SizedBox(height: 4),
                              Text(
                                node.label,
                                style: TextStyle(
                                  color: unlocked
                                      ? Colors.white
                                      : Colors.white54,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                              const SizedBox(height: 2),
                              Text(
                                unlocked
                                    ? '进站免费'
                                    : '还差 ${node.xpShort(xp)} 修为'
                                        '${node.floorShort(game.towerFloor) > 0 ? ' / ${node.floorShort(game.towerFloor)} 层塔' : ''}',
                                style: const TextStyle(
                                  color: Colors.white60,
                                  fontSize: 10,
                                ),
                                textAlign: TextAlign.center,
                                maxLines: 2,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            const Text(
              '最近扣费',
              style: TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            AnimatedBuilder(
              animation: GameService.instance,
              builder: (context, _) {
                final spends =
                    GameService.instance.adultSpendHistory.take(5).toList();
                if (spends.isEmpty) {
                  return const Text(
                    '暂无扣费记录',
                    style: TextStyle(color: Colors.white60, fontSize: 12),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final spend in spends)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Text(
                          '${_spendTimeText(spend.timeMillis)} '
                          '${spend.label} -${spend.cost}元宝'
                          '（${_spendSourceText(spend.source)}，'
                          '余额${spend.balanceAfter}）',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          ],
        );
      },
    );
  }
}

/// 设置：背景音乐与打怪音效分开开关、分开音量。
class _SettingsSheet extends StatelessWidget {
  const _SettingsSheet({required this.onExit});

  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final sound = GameSoundService.instance;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SheetTitle(title: '设置', showClose: true),
        ValueListenableBuilder<bool>(
          valueListenable: sound.musicMutedNotifier,
          builder: (context, muted, _) => SwitchListTile(
            title: const Text(
              '背景音乐 · 仙凡缘',
              style: TextStyle(color: Colors.white),
            ),
            subtitle: const Text(
              '进游戏自动播，切走停',
              style: TextStyle(color: Colors.white60),
            ),
            value: !muted,
            activeThumbColor: moyiGold,
            onChanged: (value) => sound.setMusicMuted(!value),
          ),
        ),
        ValueListenableBuilder<double>(
          valueListenable: sound.musicVolumeNotifier,
          builder: (context, volume, _) => ListTile(
            title: const Text(
              '音乐音量',
              style: TextStyle(color: Colors.white),
            ),
            trailing: SizedBox(
              width: 180,
              child: Slider(
                value: volume,
                activeColor: moyiGold,
                onChanged: (value) => sound.setMusicVolume(value),
              ),
            ),
          ),
        ),
        ValueListenableBuilder<bool>(
          valueListenable: sound.sfxMutedNotifier,
          builder: (context, muted, _) => SwitchListTile(
            title: const Text(
              '打怪音效',
              style: TextStyle(color: Colors.white),
            ),
            subtitle: const Text(
              '剑气、命中、暴击、大招各有音效',
              style: TextStyle(color: Colors.white60),
            ),
            value: !muted,
            activeThumbColor: moyiGold,
            onChanged: (value) => sound.setSfxMuted(!value),
          ),
        ),
        ValueListenableBuilder<double>(
          valueListenable: sound.sfxVolumeNotifier,
          builder: (context, volume, _) => ListTile(
            title: const Text(
              '音效音量',
              style: TextStyle(color: Colors.white),
            ),
            trailing: SizedBox(
              width: 180,
              child: Slider(
                value: volume,
                activeColor: moyiGold,
                onChanged: (value) => sound.setSfxVolume(value),
              ),
            ),
          ),
        ),
        const Padding(
          padding: EdgeInsets.all(12),
          child: Text(
            '单机挂机游戏，不联网、不聊天；全自动找怪、自动寻路、'
            '自动战斗、技能自动放；队友全是机器人。',
            style: TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ),
        const Padding(
          padding: EdgeInsets.fromLTRB(12, 4, 12, 0),
          child: Text(
            '换签名版本要卸载重装时，先导出备份、装好新版再回来恢复，'
            '进度不用重来。备份文件存在 MYTV/backup 文件夹里，卸载不会丢。',
            style: TextStyle(color: Colors.white60, fontSize: 12),
          ),
        ),
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _SheetButton(
              label: '导出备份',
              gold: false,
              onTap: () => _exportBackup(context),
            ),
            const SizedBox(width: 12),
            _SheetButton(
              label: '恢复备份',
              gold: false,
              onTap: () => _restoreBackup(context),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Center(
          child: _SheetButton(
            label: '退出游戏',
            gold: false,
            onTap: () {
              Navigator.of(context).pop();
              onExit();
            },
          ),
        ),
      ],
    );
  }

  Future<void> _exportBackup(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final result = await GameBackupService.instance.exportBackup();
      final name = result.file.uri.pathSegments.last;
      messenger.showSnackBar(
        SnackBar(
          content: Text('已导出备份到 MYTV/backup/$name（${result.entryCount} 项进度）。'),
        ),
      );
    } on GameBackupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(content: Text('导出失败，请确认存储空间够用后再试。')),
      );
    }
  }

  Future<void> _restoreBackup(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    final service = GameBackupService.instance;
    List<File> files;
    try {
      files = await service.listBackups();
    } catch (_) {
      files = const [];
    }
    if (!context.mounted) return;
    if (files.isEmpty) {
      messenger.showSnackBar(
        const SnackBar(content: Text('MYTV/backup 里还没有备份文件，先导出一份再来恢复。')),
      );
      return;
    }
    final picked = await showDialog<File>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        title: const Text('选择要恢复的备份'),
        content: SizedBox(
          width: double.maxFinite,
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: files.length,
            itemBuilder: (context, index) {
              final file = files[index];
              final name = file.uri.pathSegments.last;
              String sub = '';
              try {
                final stat = file.statSync();
                final t = stat.modified;
                String two(int v) => v.toString().padLeft(2, '0');
                sub =
                    '${t.year}-${two(t.month)}-${two(t.day)} '
                    '${two(t.hour)}:${two(t.minute)} · '
                    '${(stat.size / 1024).toStringAsFixed(1)} KB';
              } catch (_) {}
              return ListTile(
                title: Text(name),
                subtitle: sub.isEmpty ? null : Text(sub),
                onTap: () => Navigator.of(dialogContext).pop(file),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('取消'),
          ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => XpAlertDialog(
        title: const Text('恢复备份'),
        content: const Text('恢复会用备份覆盖现在的游戏进度，确定要恢复吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final result = await service.restoreBackup(picked);
      messenger.showSnackBar(
        SnackBar(content: Text('已恢复备份（${result.restored} 项进度），游戏状态已刷新。')),
      );
    } on GameBackupException catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e.message)));
    } catch (_) {
      messenger.showSnackBar(
        const SnackBar(content: Text('恢复没完成，请再试一次。')),
      );
    }
  }
}

/// 公告：喇叭点开的系统公告（不是聊天）。
class _AnnounceSheet extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    const notices = <(String, String)>[
      ('离线收益', '切走、切后台、关掉重开，回来都按离开时长结算元宝与离线击杀掉落（爆到的演员自动入库），封顶 8 小时。'),
      ('境界解锁', '修为靠爆女优推进：挂机打 Boss 爆女优/男优入库，每入库 1 人 +100 修为；爆到 3 人筑基、30 人元婴、80 人化神；影视区与成人站分档照境界解锁。'),
      ('成人站扣费', '游戏节点与影视区进站都免费；点一部片子进详情页扣 20 元宝，同一部一次进入只扣一次。元宝不够不能看，去打怪爬塔做任务赚。'),
      ('全自动', '找怪、寻路、战斗、技能全自动，不用手操作；点一下战场可以亲手补一剑。'),
      ('单机', '游戏不联网、不聊天，队友与地图里的人全是机器人。'),
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const _SheetTitle(title: '公告', showClose: true),
        for (final (title, body) in notices)
          _SheetRow(
            title: title,
            subtitle: body,
            action: const SizedBox.shrink(),
          ),
      ],
    );
  }
}
