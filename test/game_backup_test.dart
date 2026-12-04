import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/cultivation.dart';
import 'package:fqapp/services/game_backup.dart';
import 'package:fqapp/services/game_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late GameBackupService backup;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('game_backup_test');
    backup = GameBackupService(publicRootProvider: () async => root.path);
    await CultivationService.instance.resetForTest();
    await GameService.instance.resetForTest();
    await GameService.instance.ensureInitialized();
    // 停掉挂机定时器，避免 tick 在测试中途改落盘值。
    GameService.instance.stopTimerForTest();
  });

  tearDown(() async {
    await GameService.instance.resetForTest();
    await CultivationService.instance.resetForTest();
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<SharedPreferences> seedProgress() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setInt('game_yuanbao', 500);
    await sp.setInt('game_tower_floor', 7);
    await sp.setInt('game_total_kills', 42);
    await sp.setBool('game_auto_recycle', false);
    await sp.setStringList('game_completed_chapters', ['c1', 'c2']);
    await sp.setDouble('cultivation_seconds_novel', 3600.0);
    await sp.setDouble('cultivation_meditation_seconds', 120.0);
    await sp.setInt('cultivation_bonus_xp', 88);
    await sp.setString('cultivation_username', '道友1234');
    await sp.setBool('game_music_muted', true);
    await sp.setDouble('game_music_volume', 0.3);
    await sp.setStringList('actress_drop_collected', ['A001', 'B002']);
    await sp.setInt('actress_drop_total_drops', 2);
    await sp.setInt('game_last_seen', 1700000000000);
    // 非游戏键：不许进备份、恢复也不许动它。
    await sp.setString('actress_json', 'keep-me');
    await sp.setString('some_other_pref', 'keep-me-too');
    return sp;
  }

  group('游戏备份', () {
    test('导出→清空→恢复：落盘逐项对平、内存即时生效、非游戏键不动', () async {
      final sp = await seedProgress();
      final gameKeys = sp.getKeys().where(GameBackupService.isGameKey).toList();
      final before = <String, Object?>{
        for (final key in gameKeys) key: sp.get(key),
      };
      final expectedCount = gameKeys.length;

      final exported = await backup.exportBackup(
        now: DateTime(2026, 11, 29, 21, 45, 0),
      );
      expect(exported.entryCount, expectedCount);
      expect(await exported.file.exists(), isTrue);
      expect(exported.file.path, contains('MYTV/backup'));
      expect(exported.file.uri.pathSegments.last, '游戏备份-20261129-214500.json');
      final text = await exported.file.readAsString();
      expect(text.contains('actress_json'), isFalse);
      expect(text.contains('some_other_pref'), isFalse);

      // 模拟卸载重装：游戏键全清，只剩非游戏键。
      for (final key in sp.getKeys().where(GameBackupService.isGameKey)) {
        await sp.remove(key);
      }
      await GameService.instance.reloadAfterRestore();
      expect(GameService.instance.yuanbao, 0);

      final result = await backup.restoreBackup(exported.file);
      expect(result.restored, expectedCount);
      expect(result.skipped, 0);

      for (final key in gameKeys) {
        // game_last_seen 是服务持续刷新的活时间戳，只验在位与类型。
        if (key == 'game_last_seen') {
          expect(sp.get(key), isA<int>(), reason: '键 $key 应恢复');
          continue;
        }
        expect(sp.get(key), before[key], reason: '键 $key 恢复后应对平');
      }
      expect(sp.getString('actress_json'), 'keep-me');
      expect(sp.getString('some_other_pref'), 'keep-me-too');

      // 内存即时生效：不用重启就读到恢复的进度。
      expect(GameService.instance.yuanbao, 500);
      expect(GameService.instance.towerFloor, 7);
      expect(GameService.instance.totalKills, 42);
      expect(GameService.instance.autoRecycleEnabled, isFalse);
      final snapshot = CultivationService.instance.snapshotNotifier.value;
      expect(snapshot.username, '道友1234');
      expect(snapshot.bonusXp, 88);
      expect(snapshot.totalSeconds, 3600.0);
    });

    test('恢复会清掉备份里没有的游戏键（以备份时刻为准）', () async {
      final sp = await seedProgress();
      final exported = await backup.exportBackup();
      await sp.setInt('game_yuanbao', 999);
      await sp.setInt('game_temp_extra', 1);
      await backup.restoreBackup(exported.file);
      expect(sp.getInt('game_yuanbao'), 500);
      expect(sp.getInt('game_temp_extra'), isNull);
    });

    test('坏文件拒绝且不伤现有进度', () async {
      final sp = await seedProgress();
      final dir = await backup.backupDirectory();
      await dir.create(recursive: true);

      Future<void> expectRejected(String name, String content) async {
        final file = File('${dir.path}/$name');
        await file.writeAsString(content);
        await expectLater(
          backup.restoreBackup(file),
          throwsA(isA<GameBackupException>()),
        );
        expect(sp.getInt('game_yuanbao'), 500, reason: '$name 不许动现有进度');
        expect(sp.getString('cultivation_username'), '道友1234');
      }

      // 截断的 JSON。
      await expectRejected('游戏备份-bad1.json', '{"format":"fanren_game_backup","ent');
      // 不是备份文件。
      await expectRejected(
        '游戏备份-bad2.json',
        jsonEncode({'format': 'something_else', 'entries': {}}),
      );
      // 校验和对不上（条目被篡改）。
      final entries = await backup.collectEntries();
      final envelope = backup.buildEnvelope(entries);
      (envelope['entries'] as Map<String, dynamic>)['game_yuanbao'] = {
        't': 'int',
        'v': 999999,
      };
      await expectRejected('游戏备份-bad3.json', jsonEncode(envelope));
      // 类型标签与值对不上。
      final badType = backup.buildEnvelope({
        'game_yuanbao': {'t': 'int', 'v': 'not-a-number'},
      });
      await expectRejected('游戏备份-bad4.json', jsonEncode(badType));
      // 版本太新（校验和本身是对的）。
      final future = backup.buildEnvelope(entries);
      future['version'] = GameBackupService.currentVersion + 1;
      await expectRejected('游戏备份-bad5.json', jsonEncode(future));
    });

    test('老版本备份（无版本号/无校验和/无时间）仍可导', () async {
      final sp = await SharedPreferences.getInstance();
      final legacy = {
        'format': 'fanren_game_backup',
        'entries': {
          'game_yuanbao': {'t': 'int', 'v': 321},
          'cultivation_username': {'t': 'string', 'v': '老道友'},
        },
      };
      final dir = await backup.backupDirectory();
      await dir.create(recursive: true);
      final file = File('${dir.path}/游戏备份-20250101-000000.json');
      await file.writeAsString(jsonEncode(legacy));
      final result = await backup.restoreBackup(file);
      expect(result.restored, 2);
      expect(sp.getInt('game_yuanbao'), 321);
      expect(sp.getString('cultivation_username'), '老道友');
      expect(GameService.instance.yuanbao, 321);
    });

    test('备份里的外来命名空间键被跳过不写', () async {
      final sp = await SharedPreferences.getInstance();
      final envelope = backup.buildEnvelope({
        'game_yuanbao': {'t': 'int', 'v': 10},
        'actress_json': {'t': 'string', 'v': 'should-not-write'},
      });
      final dir = await backup.backupDirectory();
      await dir.create(recursive: true);
      final file = File('${dir.path}/游戏备份-foreign.json');
      await file.writeAsString(jsonEncode(envelope));
      final result = await backup.restoreBackup(file);
      expect(result.restored, 1);
      expect(result.skipped, 1);
      expect(sp.getInt('game_yuanbao'), 10);
      expect(sp.getString('actress_json'), isNull);
    });

    test('没有进度时导出报中文原因', () async {
      await GameService.instance.resetForTest();
      await CultivationService.instance.resetForTest();
      final sp = await SharedPreferences.getInstance();
      await sp.clear();
      await expectLater(
        backup.exportBackup(),
        throwsA(isA<GameBackupException>()),
      );
    });

    test('备份目录列表只认备份文件、新在前', () async {
      await seedProgress();
      final a = await backup.exportBackup(now: DateTime(2026, 11, 29, 10, 0, 0));
      final b = await backup.exportBackup(now: DateTime(2026, 11, 29, 11, 0, 0));
      final other = File('${a.file.parent.path}/别的.json');
      await other.writeAsString('{}');
      final list = await backup.listBackups();
      expect(list.map((f) => f.path), [b.file.path, a.file.path]);
    });
  });
}
