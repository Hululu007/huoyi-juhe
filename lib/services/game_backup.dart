import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'cultivation.dart';
import 'game_service.dart';
import 'game_sound.dart';
import 'public_folder.dart';

/// 游戏用户数据导出备份 / 恢复（2026-11-29 用户令）。
///
/// 换签名版本必须先卸载，卸载会清掉应用私有存储——游戏进度
/// （境界修为、元宝装备、掉落收藏账、游戏设置）全在
/// SharedPreferences 里，不导出成文件就全丢。本服务把「游戏
/// 持久化命名空间」整体快照成单个 JSON 备份文件，落到外置
/// MYTV/backup 目录（卸载不丢），装新版后从同目录导回恢复。
///
/// 命名空间按前缀收，不钉死字段清单：日后新增同前缀的键
/// 自动入包。注意只收 actress_drop_（游戏掉落收藏账），
/// 不收整个 actress_ 前缀——那是演员库/数据库状态，
/// 备份只含游戏用户数据，不含账号、令牌、数据库本体。
class GameBackupService {
  GameBackupService({Future<String> Function()? publicRootProvider})
    : _publicRootProvider = publicRootProvider ?? PublicFolder.publicRoot;

  static final GameBackupService instance = GameBackupService();

  final Future<String> Function() _publicRootProvider;

  /// 备份格式标记与本版支持的格式号。老备份（无版本号 /
  /// 无校验和）按 legacy 受理；版本号高于本号拒绝恢复。
  static const String formatTag = 'fanren_game_backup';
  static const int currentVersion = 1;

  /// 游戏持久化命名空间前缀（快照与恢复的收放口径）。
  static const List<String> namespaces = <String>[
    'game_',
    'cultivation_',
    'actress_drop_',
  ];

  static const String _filePrefix = '游戏备份-';
  static const String _fileSuffix = '.json';

  static bool isGameKey(String key) {
    for (final prefix in namespaces) {
      if (key.startsWith(prefix)) return true;
    }
    return false;
  }

  /// 备份目录：外置根 / MYTV / backup（与 MYTV/db 同根口径）。
  Future<Directory> backupDirectory() async {
    final root = await _publicRootProvider();
    return Directory('$root/MYTV/backup');
  }

  /// 当前游戏状态的条目快照（键按字典序，带类型标签）。
  Future<Map<String, dynamic>> collectEntries() async {
    final sp = await SharedPreferences.getInstance();
    final keys = sp.getKeys().where(isGameKey).toList()..sort();
    final entries = <String, dynamic>{};
    for (final key in keys) {
      final entry = _encodeValue(sp.get(key));
      if (entry != null) entries[key] = entry;
    }
    return entries;
  }

  Map<String, dynamic>? _encodeValue(Object? value) {
    if (value is bool) return <String, dynamic>{'t': 'bool', 'v': value};
    if (value is int) return <String, dynamic>{'t': 'int', 'v': value};
    if (value is double) return <String, dynamic>{'t': 'double', 'v': value};
    if (value is String) return <String, dynamic>{'t': 'string', 'v': value};
    if (value is List) {
      return <String, dynamic>{
        't': 'stringList',
        'v': value.map((e) => e.toString()).toList(),
      };
    }
    return null;
  }

  /// 组装备份信封（导出与测试共用同一条编码路）。
  Map<String, dynamic> buildEnvelope(
    Map<String, dynamic> entries, {
    DateTime? now,
  }) {
    return <String, dynamic>{
      'format': formatTag,
      'version': currentVersion,
      'createdAt': (now ?? DateTime.now()).toIso8601String(),
      'entries': entries,
      'checksum': checksumOf(entries),
    };
  }

  /// 条目规范 JSON 的 sha256（键已在收集时排序，编码稳定）。
  static String checksumOf(Map<String, dynamic> entries) {
    return sha256.convert(utf8.encode(jsonEncode(entries))).toString();
  }

  String _fileNameFor(DateTime now) {
    String two(int v) => v.toString().padLeft(2, '0');
    final date =
        '${now.year}${two(now.month)}${two(now.day)}'
        '-${two(now.hour)}${two(now.minute)}${two(now.second)}';
    return '$_filePrefix$date$_fileSuffix';
  }

  /// 导出：快照写成单个备份文件（先写临时文件再改名，
  /// 半截文件不冒充备份）。返回写好的文件与条目数。
  Future<({File file, int entryCount})> exportBackup({DateTime? now}) async {
    final entries = await collectEntries();
    if (entries.isEmpty) {
      throw const GameBackupException('还没有游戏进度可备份，先玩一会儿再来导出。');
    }
    final when = now ?? DateTime.now();
    final envelope = buildEnvelope(entries, now: when);
    final dir = await backupDirectory();
    await dir.create(recursive: true);
    final file = File('${dir.path}/${_fileNameFor(when)}');
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(envelope), flush: true);
    await tmp.rename(file.path);
    return (file: file, entryCount: entries.length);
  }

  /// 备份目录里现有的备份文件（新在前）。目录不存在回空表。
  Future<List<File>> listBackups() async {
    final dir = await backupDirectory();
    if (!await dir.exists()) return const [];
    final out = <File>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (name.startsWith(_filePrefix) && name.endsWith(_fileSuffix)) {
        out.add(entity);
      }
    }
    out.sort((a, b) => b.path.compareTo(a.path));
    return out;
  }

  /// 解析并校验一份备份内容。只校验、不动任何现有数据；
  /// 校验不过抛 [GameBackupException]（中文原因）。
  /// 返回过滤到游戏命名空间内的条目与跳过数。
  ({Map<String, dynamic> entries, int skipped, String createdAt})
  parseAndValidate(String text) {
    Object? decoded;
    try {
      decoded = jsonDecode(text);
    } catch (_) {
      throw const GameBackupException('备份文件已损坏，读不出内容。');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const GameBackupException('备份文件已损坏，格式不对。');
    }
    if (decoded['format'] != formatTag) {
      throw const GameBackupException('这不是游戏备份文件，没法恢复。');
    }
    final rawVersion = decoded['version'];
    final version = rawVersion is int ? rawVersion : 1;
    if (version > currentVersion) {
      throw const GameBackupException('这份备份的版本太新，当前版本读不了，请先升级应用。');
    }
    final rawEntries = decoded['entries'];
    if (rawEntries is! Map<String, dynamic> || rawEntries.isEmpty) {
      throw const GameBackupException('备份文件里没有游戏数据。');
    }
    final checksum = decoded['checksum'];
    if (checksum is String) {
      if (checksum != checksumOf(rawEntries)) {
        throw const GameBackupException('备份文件已损坏，校验对不上。');
      }
    }
    // 逐条验类型标签与值类型，全过才允许进入写回阶段。
    final entries = <String, dynamic>{};
    var skipped = 0;
    for (final e in rawEntries.entries) {
      if (!isGameKey(e.key)) {
        skipped++;
        continue;
      }
      if (!_entryValueValid(e.value)) {
        throw const GameBackupException('备份文件已损坏，内容对不上。');
      }
      entries[e.key] = e.value;
    }
    if (entries.isEmpty) {
      throw const GameBackupException('备份文件里没有游戏数据。');
    }
    final createdAt = decoded['createdAt'];
    return (
      entries: entries,
      skipped: skipped,
      createdAt: createdAt is String ? createdAt : '',
    );
  }

  bool _entryValueValid(Object? entry) {
    if (entry is! Map<String, dynamic>) return false;
    final v = entry['v'];
    switch (entry['t']) {
      case 'bool':
        return v is bool;
      case 'int':
        return v is int;
      case 'double':
        return v is num;
      case 'string':
        return v is String;
      case 'stringList':
        return v is List && v.every((e) => e is String);
      default:
        return false;
    }
  }

  /// 恢复：先全量校验（见 [parseAndValidate]），通过后才
  /// 清空三命名空间现有键并按快照写回，现有进度不会被
  /// 坏文件写坏。写回后通知三服务重读落盘、即时生效。
  Future<({int restored, int skipped, String createdAt})> restoreBackup(
    File file,
  ) async {
    String text;
    try {
      text = await file.readAsString();
    } catch (_) {
      throw const GameBackupException('备份文件读不出来。');
    }
    final parsed = parseAndValidate(text);
    final sp = await SharedPreferences.getInstance();
    for (final key in sp.getKeys().where(isGameKey).toList()) {
      await sp.remove(key);
    }
    for (final e in parsed.entries.entries) {
      final entry = e.value as Map<String, dynamic>;
      final v = entry['v'];
      switch (entry['t']) {
        case 'bool':
          await sp.setBool(e.key, v as bool);
        case 'int':
          await sp.setInt(e.key, v as int);
        case 'double':
          await sp.setDouble(e.key, (v as num).toDouble());
        case 'string':
          await sp.setString(e.key, v as String);
        case 'stringList':
          await sp.setStringList(
            e.key,
            (v as List).map((x) => x as String).toList(),
          );
      }
    }
    // 数据已落盘：重读失败也不回滚（下次启动照样读得到），
    // 只尽力让当前界面即时生效。
    try {
      await CultivationService.instance.reloadAfterRestore();
      await GameService.instance.reloadAfterRestore();
      await GameSoundService.instance.reloadAfterRestore();
    } catch (_) {}
    return (
      restored: parsed.entries.length,
      skipped: parsed.skipped,
      createdAt: parsed.createdAt,
    );
  }
}

/// 备份/恢复失败（原因可直接给用户看，全中文）。
class GameBackupException implements Exception {
  const GameBackupException(this.message);

  final String message;

  @override
  String toString() => message;
}
