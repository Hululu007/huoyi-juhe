// 游戏爆女优男优（ActressDropService）＋演员库筑基门测试。
// 口径：概率管何时掉、队列管掉谁（作品数升序、同数名字序，
// 纯函数定序）；不重复、爆完为止；爆到自动入库落盘、重开
// 仍在；Boss 绑定队列序第一位有图者、必爆绑定者、入库后
// 换绑；演员库筑基（300）解锁、首页影视门（3000）与成人
// 站分档阈值一字未动。
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/actress_drop_service.dart';
import 'package:fqapp/services/cultivation.dart';
import 'package:fqapp/services/game_data.dart';
import 'package:fqapp/services/game_service.dart';

class _StubRandom implements math.Random {
  _StubRandom({List<double> doubles = const [], int intValue = 0})
    : _doubles = List.of(doubles),
      _intValue = intValue;

  final List<double> _doubles;
  final int _intValue;

  @override
  double nextDouble() => _doubles.isEmpty ? 0.999 : _doubles.removeAt(0);

  @override
  int nextInt(int max) => max <= 0 ? 0 : _intValue % max;

  @override
  bool nextBool() => false;
}

class _FakePoolSource implements ActressDropPoolSource {
  _FakePoolSource(this.pool);

  final List<ActressDropEntry>? pool;

  @override
  Future<List<ActressDropEntry>?> loadPool() async => pool;
}

/// 队列序应为 丙（0）→乙（1）→甲（5）→丁（9）；
/// Boss 人选序为 乙（无头像有影片图）→甲（真头像）→丁。
List<ActressDropEntry> _pool() => const [
  ActressDropEntry(
    name: '甲',
    avatar: 'https://x.test/a.jpg',
    sex: 'female',
    workCount: 5,
  ),
  ActressDropEntry(
    name: '乙',
    sex: 'female',
    workCount: 1,
    workImages: ['https://x.test/b1.jpg', 'https://x.test/b2.jpg'],
  ),
  ActressDropEntry(name: '丙', sex: 'male', workCount: 0),
  ActressDropEntry(
    name: '丁',
    avatar: 'https://x.test/d.jpg',
    sex: 'male',
    workCount: 9,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('掉落队列', () {
    test('排序纯函数：（作品数升序， 名字序）定序、重算一字不差', () {
      final shuffled = [_pool()[3], _pool()[1], _pool()[0], _pool()[2]];
      final sorted = ActressDropService.sortQueue(shuffled);
      expect(sorted.map((e) => e.name), ['丙', '乙', '甲', '丁']);
      final again = ActressDropService.sortQueue(_pool());
      expect(again.map((e) => e.name), ['丙', '乙', '甲', '丁']);
    });

    test('小怪 roll：概率不过不掉，过了一次掉队列头、不重复', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(doubles: [0.999, 0.0, 0.0]),
      );
      expect(await service.rollOnKill(), isNull);
      expect((await service.rollOnKill())?.name, '乙');
      expect((await service.rollOnKill())?.name, '甲');
      expect(service.collectedCount, 2);
    });

    test('推图必掉：依次爆完为止，爆完回 null 且标已爆完', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      final dropped = <String>[];
      for (var i = 0; i < 3; i++) {
        dropped.add((await service.rollOnChapterClear())!.name);
      }
      expect(dropped, ['乙', '甲', '丁']);
      expect(await service.rollOnChapterClear(), isNull);
      expect(service.poolExhausted, isTrue);
      // 作品 0 的丙不进池，总数只算能爆的 3 人。
      expect(service.isCollected('丙'), isFalse);
      expect(service.progressLabel, '已收集 3 / 共 3');
    });

    test('自动入库落盘：新服务实例重开仍在、顺序不乱', () async {
      final first = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await first.rollOnChapterClear();
      await first.rollOnChapterClear();

      final reopened = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await reopened.ensureInitialized();
      expect(reopened.collectedNames, ['乙', '甲']);
      expect(reopened.isCollected('乙'), isTrue);
      expect(reopened.isCollected('丁'), isFalse);
      // 收藏条目最新爆的在前。
      expect(reopened.collectedEntries.map((e) => e.name), ['甲', '乙']);
      // 重开后接着爆，不重爆已入库的人。
      expect((await reopened.rollOnChapterClear())?.name, '丁');
    });

    test('池不可用：掉落暂停、全路回 null、不报错', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(null),
        random: _StubRandom(doubles: [0.0]),
      );
      await service.ensureInitialized();
      expect(service.poolLoaded, isFalse);
      expect(await service.rollOnKill(), isNull);
      expect(await service.rollOnChapterClear(), isNull);
      expect(await service.rollOnBossBound(), isNull);
      expect(service.progressLabel, '已收集 0');
    });
  });

  group('Boss 绑定', () {
    test('绑定队列序第一位有图者：素人乙（影片图路）先绑', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(intValue: 2),
      );
      await service.ensureInitialized();
      // 丙作品最少但无头像无影片图，不入 Boss 人选。
      expect(service.bossCandidateCount, 3);
      expect(service.realAvatarCount, 2);
      final binding = service.bossBinding;
      expect(binding?.name, '乙');
      // 人头图走本人作品影片图、一次绑定内定一张不闪烁。
      final head1 = service.bossHeadImage;
      final head2 = service.bossHeadImage;
      expect(head1?.kind, ActressDropImageKind.workImage);
      expect(binding!.workImages, contains(head1?.url));
      expect(head2?.url, head1?.url);
      // 配身在怪身组内、绑定不变恒定。
      final body1 = service.bossBodyIndex;
      expect(body1, isNotNull);
      expect(body1, inInclusiveRange(0, ActressDropService.bossBodyVariants - 1));
      expect(service.bossBodyIndex, body1);
    });

    test('打死 Boss 必爆绑定者本人、只爆一次、入库后自动换绑', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await service.ensureInitialized();
      expect((await service.rollOnBossBound())?.name, '乙');
      expect(service.isCollected('乙'), isTrue);
      // 换绑下一位有图者：甲（真头像，人头图走真头像路）。
      expect(service.bossBinding?.name, '甲');
      final head = service.bossHeadImage;
      expect(head?.kind, ActressDropImageKind.realAvatar);
      expect(head?.url, 'https://x.test/a.jpg');
      // 小怪路把队列头（乙已入库，头是甲）爆走，绑定的甲没了就自动换绑丁。
      expect((await service.rollOnChapterClear())?.name, '甲');
      expect(service.bossBinding?.name, '丁');
      // 再打死 Boss 爆丁；能爆的都爆完，绑定自然空。
      expect((await service.rollOnBossBound())?.name, '丁');
      expect(service.bossBinding, isNull);
      expect(await service.rollOnBossBound(), isNull);
      // 作品 0 的丙从头到尾没被爆到。
      expect(service.collectedCount, 3);
      expect(service.isCollected('丙'), isFalse);
    });

    test('形象图判定：真头像优先、无头像走本人影片图、都没有回无图', () {
      const withAvatar = ActressDropEntry(
        name: '甲',
        avatar: 'https://x.test/a.jpg',
        workImages: ['https://x.test/other.jpg'],
      );
      final avatarImage = ActressDropService.resolveImage(withAvatar);
      expect(avatarImage.kind, ActressDropImageKind.realAvatar);
      expect(avatarImage.url, 'https://x.test/a.jpg');

      const workOnly = ActressDropEntry(
        name: '乙',
        workImages: ['https://x.test/b1.jpg', 'https://x.test/b2.jpg'],
      );
      final workImage = ActressDropService.resolveImage(
        workOnly,
        pick: (max) => 1,
      );
      expect(workImage.kind, ActressDropImageKind.workImage);
      expect(workImage.url, 'https://x.test/b2.jpg');

      const bare = ActressDropEntry(name: '丙');
      expect(
        ActressDropService.resolveImage(bare).kind,
        ActressDropImageKind.none,
      );
    });
  });

  group('掉落保底（2026-11-30 提速）', () {
    test('新数值常量：普通 5%、精英 30%、保底第 20 / 第 5 次', () {
      expect(actressDropKillRate, 0.05);
      expect(actressDropEliteRate, 0.30);
      expect(actressDropKillPityLimit, 20);
      expect(actressDropElitePityLimit, 5);
    });

    test('普通保底：连打 19 次不掉，第 20 次必掉且计数清零', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        // nextDouble 恒 0.999：新普通率 5% 下概率永不中。
        random: _StubRandom(),
      );
      for (var i = 0; i < actressDropKillPityLimit - 1; i++) {
        expect(await service.rollOnKill(), isNull, reason: '第 ${i + 1} 次');
      }
      expect(service.killMissStreakForTest, actressDropKillPityLimit - 1);
      // 第 20 次：保底触发，不靠概率必掉队列头（作品 0 的丙跳过）。
      expect((await service.rollOnKill())?.name, '乙');
      expect(service.killMissStreakForTest, 0);
    });

    test('精英保底：计数预置到上限前一位，下一次（第 5 次）必掉', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await service.ensureInitialized();
      await service.setMissStreaksForTest(
        elite: actressDropElitePityLimit - 1,
      );
      expect((await service.rollOnKill(elite: true))?.name, '乙');
      expect(service.eliteMissStreakForTest, 0);
    });

    test('保底计数落盘：重开实例计数还在', () async {
      final first = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      for (var i = 0; i < 3; i++) {
        expect(await first.rollOnKill(), isNull);
      }
      expect(first.killMissStreakForTest, 3);
      final sp = await SharedPreferences.getInstance();
      expect(sp.getInt('actress_drop_kill_miss_streak'), 3);
      final reopened = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await reopened.ensureInitialized();
      expect(reopened.killMissStreakForTest, 3);
    });

    test('池未读到：roll 不计数不消耗', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(null),
        random: _StubRandom(doubles: [0.0]),
      );
      await service.ensureInitialized();
      expect(await service.rollOnKill(), isNull);
      expect(service.killMissStreakForTest, 0);
    });

    test('其他路真掉落也清零两路保底计数（推图必掉）', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await service.setMissStreaksForTest(kill: 7, elite: 2);
      expect((await service.rollOnChapterClear())?.name, '乙');
      expect(service.killMissStreakForTest, 0);
      expect(service.eliteMissStreakForTest, 0);
    });
  });

  group('作品 0 不爆（2026-12-03 用户令）', () {
    test('droppablePool 纯函数：作品 0 剔除、作品数未知（-1）留、全 0 退回全池', () {
      final kept = ActressDropService.droppablePool(_pool());
      expect(kept.map((e) => e.name), ['甲', '乙', '丁']);
      // 库里算不出作品数（-1）不是「0 部」，照旧可爆。
      const unknown = [
        ActressDropEntry(name: '未知', workCount: -1),
        ActressDropEntry(name: '零部', workCount: 0),
      ];
      expect(
        ActressDropService.droppablePool(unknown).map((e) => e.name),
        ['未知'],
      );
      // 整池都算不出作品数：退回全池，不把游戏卡死。
      const allZero = [
        ActressDropEntry(name: 'A', workCount: 0),
        ActressDropEntry(name: 'B', workCount: 0),
      ];
      expect(ActressDropService.droppablePool(allZero).length, 2);
    });

    test('三条掉落路都跳过作品 0 的人（小怪 / 推图 / Boss 绑定）', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(doubles: List.filled(8, 0.0)),
      );
      await service.ensureInitialized();
      // Boss 不绑作品 0 的丙（丙也没图，换成有图的丙一样不绑）。
      expect(service.bossBinding?.name, isNot('丙'));
      final dropped = <String>[];
      for (var i = 0; i < 6; i++) {
        final entry =
            await service.rollOnKill() ?? await service.rollOnChapterClear();
        if (entry == null) break;
        dropped.add(entry.name);
      }
      expect(dropped, isNot(contains('丙')));
      expect(dropped, ['乙', '甲', '丁']);
    });

    test('作品 0 的人即使排在队列最前也爆不到、总数不含他', () async {
      final service = ActressDropService.forTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(),
      );
      await service.ensureInitialized();
      // 丙作品数最少(0)，排原始队列第一；新口径下直接不进池。
      expect(ActressDropService.sortQueue(_pool()).first.name, '丙');
      expect(service.progressLabel, '已收集 0 / 共 3');
      expect(service.poolTotal, 3);
      expect(service.remainingCount, 3);
    });
  });

  group('演员库筑基门（首页门槛未动）', () {
    test('边界：299 未解锁差 1、300 解锁', () {
      const before = CultivationSnapshot(bonusXp: 299);
      expect(before.unlockedActressLibrary, isFalse);
      expect(before.xpToActressLibrary, 1);
      const at = CultivationSnapshot(bonusXp: 300);
      expect(at.unlockedActressLibrary, isTrue);
      expect(at.xpToActressLibrary, 0);
    });

    test('首页影视门与成人站分档阈值一字未动', () {
      const at300 = CultivationSnapshot(bonusXp: 300);
      // 筑基只开演员库，首页影视区仍要元婴 3000。
      expect(at300.unlockedVideo, isFalse);
      expect(at300.unlockedVideoAllCategories, isFalse);
      // 分档阈值已由 2026-11-29 档位放低令（popup 批、20261130+1
      // 已发版）改为 [0, 3000, 8000, 15000]；本批不动它，此处钉
      // 现行发版值证明游戏爆女优没有动首页门槛。
      expect(adultTierThresholds, [0, 3000, 8000, 15000]);
      expect(actressLibraryUnlockXp, 300);
      expect(videoZoneUnlockXp, 3000);
    });

    test('升境清单：筑基新解锁含演员库', () {
      final zhuji = cultivationRealms.indexWhere((r) => r.name == '筑基期');
      expect(zhuji, greaterThanOrEqualTo(0));
      expect(realmUnlockZones(zhuji), contains('演员库'));
    });
  });

  group('GameService 集成', () {
    setUp(() async {
      await CultivationService.instance.resetForTest();
      await GameService.instance.resetForTest();
      await ActressDropService.instance.resetForTest();
      ActressDropService.instance.configureForTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(doubles: [0.999]),
      );
      await ActressDropService.instance.ensureInitialized();
    });

    tearDown(() async {
      await GameService.instance.resetForTest();
      await CultivationService.instance.resetForTest();
      await ActressDropService.instance.resetForTest();
    });

    test('打死君王必爆绑定者、再打死换下一位；小怪概率不过不掉', () async {
      final game = GameService.instance;
      await game.ensureInitialized();
      final king = gameMonsters.firstWhere(
        (m) => m.kind == GameMonsterKind.antKing,
      );
      await game.killMonster(king);
      expect(game.lastActressDrops.map((e) => e.name), ['乙']);
      await game.killMonster(king);
      expect(game.lastActressDrops.map((e) => e.name), ['甲']);
      final ant = gameMonsters.firstWhere(
        (m) => m.kind == GameMonsterKind.ant,
      );
      await game.killMonster(ant);
      expect(game.lastActressDrops, isEmpty);
    });

    test('燃料更换：爆到入库才涨修为，3 人到筑基开演员库', () async {
      final drop = ActressDropService.instance;
      expect(CultivationService.instance.snapshot.totalXp, 0);
      expect(
        CultivationService.instance.snapshot.unlockedActressLibrary,
        isFalse,
      );
      await drop.rollOnChapterClear();
      await drop.rollOnChapterClear();
      expect(CultivationService.instance.snapshot.totalXp, 200);
      expect(
        CultivationService.instance.snapshot.unlockedActressLibrary,
        isFalse,
      );
      await drop.rollOnChapterClear();
      // 每入库 1 人 +100 修为，3 人 = 300 = 筑基门槛。
      expect(CultivationService.instance.snapshot.totalXp, 300);
      expect(
        CultivationService.instance.snapshot.unlockedActressLibrary,
        isTrue,
      );
      // 同一人不重复入账：爆完后继续滚不再涨。
      await drop.rollOnChapterClear();
      final xpAfterDrain = CultivationService.instance.snapshot.totalXp;
      expect(await drop.rollOnChapterClear(), isNull);
      expect(CultivationService.instance.snapshot.totalXp, xpAfterDrain);
    });

    test('离线结算：按时长模拟击杀走同一套掉落，只结元宝与掉落', () async {
      // 离线 2 小时：击杀 = 7200 / 60 = 120 只（2026-11-30
      // 离线节奏 180 秒 → 60 秒；当前主怪是紫电魔蚁，走小怪
      // 5% 路；替身随机全 0 = 每次必掉，池只有 4 人，爆满
      // 为止，后续击杀滚空不影响结果）。
      ActressDropService.instance.configureForTest(
        source: _FakePoolSource(_pool()),
        random: _StubRandom(doubles: List.filled(64, 0.0)),
      );
      await ActressDropService.instance.ensureInitialized();
      final sp = await SharedPreferences.getInstance();
      await sp.setInt(
        'game_last_seen',
        DateTime.now().millisecondsSinceEpoch - 2 * 3600 * 1000,
      );
      final game = GameService.instance;
      await game.ensureInitialized();
      final reward = game.lastOfflineReward;
      expect(reward, isNotNull);
      expect(reward!.seconds, greaterThanOrEqualTo(7200 - 5));
      expect(reward.yuanbao, 120); // 120 分钟 × 1 元宝。
      expect(reward.drops, 3);
      expect(ActressDropService.instance.collectedCount, 3);
      expect(game.lastActressDrops.length, 3);
      // 离线掉落同样入账修为：3 人 × 100。
      expect(CultivationService.instance.snapshot.totalXp, 300);
    });
  });
}
