import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'apk_plugin_repo.dart';
import 'public_folder.dart';

/// DS 游戏资源包的已装账目：包 id/名/版本、落盘文件数与总
/// 字节、安装时间。账目只记「装过什么、落在哪」，卸载即删
/// 目录销账。
class DsResourcePackRecord {
  const DsResourcePackRecord({
    required this.id,
    required this.name,
    required this.version,
    required this.fileCount,
    required this.totalBytes,
    required this.installedAtMs,
  });

  final String id;
  final String name;
  final String version;
  final int fileCount;
  final int totalBytes;
  final int installedAtMs;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'fileCount': fileCount,
    'totalBytes': totalBytes,
    'installedAtMs': installedAtMs,
  };

  static DsResourcePackRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = '${raw['id'] ?? ''}';
    if (id.isEmpty) return null;
    return DsResourcePackRecord(
      id: id,
      name: '${raw['name'] ?? id}',
      version: '${raw['version'] ?? ''}',
      fileCount: (raw['fileCount'] as num?)?.toInt() ?? 0,
      totalBytes: (raw['totalBytes'] as num?)?.toInt() ?? 0,
      installedAtMs: (raw['installedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// DS 游戏资源包装卸（2026-12-03 DS 应用插件适配第二件）：
/// index 里 type=source 的两条纯数据包（nes-games /
/// j2me-games，按 id 逐条圈定）内容就是游戏文件，DS 的落法
/// 是解压到 sdcard/dsplayer/game/<kind>；凡人口径落点对齐
/// 自家公共目录约定：`<公共根>/MYTV/game/<kind>`（与
/// MYTV/plugins、MYTV/db 同根）。下载先按 index 的 md5
/// 校验（DS 格式口径，不符中文拒装、不落半截），解压剥掉
/// 包内 `game/<kind>/` 前缀、跳过包根的 source.json 登记
/// 文件、防路径穿越；账目存 SharedPreferences，卸载删整
/// 目录＋销账，市场卡与「我的」插件管理面共用这一本账。
class DsResourcePackStore {
  DsResourcePackStore({
    Future<List<int>> Function(Uri uri)? bytesFetcher,
    Future<Directory> Function()? rootDirProvider,
  }) : _bytesFetcher = bytesFetcher ?? _defaultBytesFetcher,
       _rootDirProvider = rootDirProvider ?? _defaultRootDir;

  static final DsResourcePackStore instance = DsResourcePackStore();

  static const String _prefsKey = 'ds_resource_packs_v1';

  final Future<List<int>> Function(Uri uri) _bytesFetcher;
  final Future<Directory> Function() _rootDirProvider;

  static Future<List<int>> _defaultBytesFetcher(Uri uri) async {
    final response = await http.get(uri);
    if (response.statusCode != 200) {
      throw FormatException('资源包下载失败（HTTP ${response.statusCode}）');
    }
    return response.bodyBytes;
  }

  static Future<Directory> _defaultRootDir() async =>
      Directory(await PublicFolder.publicRoot());

  /// 资源包落盘目录：`<根>/MYTV/game/<kind>`，kind 由条目
  /// id 去掉 `-games` 后缀得（nes-games→nes、j2me-games→j2me）。
  static String kindOf(String packId) =>
      packId.endsWith('-games')
      ? packId.substring(0, packId.length - '-games'.length)
      : packId;

  Future<Directory> packDir(String packId) async {
    final root = await _rootDirProvider();
    return Directory('${root.path}/MYTV/game/${kindOf(packId)}');
  }

  Future<List<DsResourcePackRecord>> listInstalled() async {
    final prefs = await SharedPreferences.getInstance();
    final text = prefs.getString(_prefsKey);
    if (text == null || text.isEmpty) return const [];
    try {
      final decoded = jsonDecode(text);
      if (decoded is! List) return const [];
      return [
        for (final raw in decoded)
          if (DsResourcePackRecord.fromJson(raw) case final record?) record,
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<void> _saveRecords(List<DsResourcePackRecord> records) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKey,
      jsonEncode([for (final record in records) record.toJson()]),
    );
  }

  /// 下载→md5 校验→解压落盘→记账。任何一步失败抛
  /// FormatException（中文原因），且不记账；解压中途失败
  /// 把半截目录删掉，不留残局。
  Future<DsResourcePackRecord> install(DsMarketEntry entry) async {
    if (!entry.isGamePack) {
      throw const FormatException('这条不是游戏资源包，不能走资源包装入');
    }
    final bytes = await _bytesFetcher(entry.url);
    final digest = md5.convert(bytes).toString();
    if (digest != entry.md5) {
      throw FormatException(
        '资源包「${entry.name}」校验失败（md5 对不上），已取消安装',
      );
    }
    final Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (_) {
      throw FormatException('资源包「${entry.name}」解压失败，包已损坏');
    }
    final kind = kindOf(entry.id);
    final dir = await packDir(entry.id);
    if (await dir.exists()) await dir.delete(recursive: true);
    await dir.create(recursive: true);
    var fileCount = 0;
    var totalBytes = 0;
    try {
      for (final file in archive.files) {
        if (!file.isFile) continue;
        var name = file.name.replaceAll('\\', '/');
        // 包根的登记文件不落盘（DS 自己的 source.json）。
        if (name == 'source.json') continue;
        // 剥包内 game/<kind>/ 前缀，落点就是 game/<kind> 本身。
        final prefix = 'game/$kind/';
        if (name.startsWith(prefix)) name = name.substring(prefix.length);
        if (name.isEmpty) continue;
        // 防路径穿越：归一化后仍含 .. 段或绝对路径的跳过。
        final segments = name
            .split('/')
            .where((s) => s.isNotEmpty && s != '.')
            .toList();
        if (segments.isEmpty || segments.contains('..')) continue;
        final out = File('${dir.path}/${segments.join('/')}');
        await out.parent.create(recursive: true);
        final content = file.content as List<int>;
        await out.writeAsBytes(content, flush: true);
        fileCount++;
        totalBytes += content.length;
      }
    } catch (_) {
      await dir.delete(recursive: true);
      throw FormatException('资源包「${entry.name}」解压失败，已清理半截文件');
    }
    if (fileCount == 0) {
      await dir.delete(recursive: true);
      throw FormatException('资源包「${entry.name}」里没有可用的游戏文件');
    }
    final record = DsResourcePackRecord(
      id: entry.id,
      name: entry.name,
      version: entry.version,
      fileCount: fileCount,
      totalBytes: totalBytes,
      installedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    final records = await listInstalled();
    await _saveRecords([
      for (final old in records)
        if (old.id != entry.id) old,
      record,
    ]);
    return record;
  }

  /// 卸载：删整个落盘目录＋销账（目录已不在也照常销账）。
  Future<void> uninstall(String packId) async {
    final dir = await packDir(packId);
    if (await dir.exists()) await dir.delete(recursive: true);
    final records = await listInstalled();
    await _saveRecords([
      for (final record in records)
        if (record.id != packId) record,
    ]);
  }
}
