// 女优库索引「数据包」的落盘约定与读取（2026-12-03 插件化瘦身
// 步骤 1：加载器双路化）。
//
// 背景：女优库三件索引（who's 视频目录 / 番号→女优映射 / 番号元
// 数据）与统一分类数据原先全随安装包内置（包内占约 30.6MB），
// 瘦身方案把它们改走可安装的数据包交付（步骤 2 上架＋摘包内
// 资产）。本文件先立「已装数据包」这一路的读取约定，加载器改
// 双路：数据包优先、包内资产兜底（见 whos_json_index.dart /
// jav_code_meta.dart / unified_video_categories.dart）。
//
// 落盘约定（与 ApkPluginStations 的插件落盘同根）：
//   <appSupport>/apk_plugins/<数据包 pluginId>/data/<文件>
//   同目录 data_manifest.json：{pluginId, version,
//     files: {文件名: sha256 hex}}——安装时由装载器按包内登记
//     哈希写下，读取时逐文件复算 sha256 对得上才用，对不上整
//     路弃用回落资产路（防落盘损坏/被换内容静默吃坏数据）。
// pluginId 目录名的清洗规则与 ApkPluginStations.pluginDir 同
// 一条正则，两边改一处必须同步另一处。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path_provider/path_provider.dart';

class ActressIndexDataStore {
  ActressIndexDataStore._();

  /// 数据包 pluginId（装载器白名单只认它，见 apk_plugin_stations）。
  static const packageId = 'com.fanren.plugin.data.actress_index';

  /// 数据包内文件名（与包内资产同名，.txtgz 形态见寻址修复）。
  static const catalogFileName = 'whos_video_catalog.txtgz';
  static const mapFileName = 'whos_actress_map.txtgz';
  static const codeMetaFileName = 'jav_code_meta.txtgz';
  static const categoriesFileName = 'unified_video_categories.json';

  /// 数据包应含的全部数据文件（装载器落盘校验与本店读取共用）。
  static const dataFileNames = <String>[
    catalogFileName,
    mapFileName,
    codeMetaFileName,
    categoriesFileName,
  ];

  /// 数据子目录名（插件安装目录下）。
  static const dataSubdirName = 'data';

  /// 随数据文件同落的清单文件名（在 data 子目录内）。
  static const manifestFileName = 'data_manifest.json';

  /// 测试接缝：非 null 时用注入的目录代替真实数据目录。
  static Future<Directory> Function()? debugDataDirectoryProvider;

  /// 数据包 pluginId → 安装目录名（与 ApkPluginStations.pluginDir
  /// 同规则：非 [A-Za-z0-9_.-] 一律换 _）。
  static String packageDirName(String pluginId) =>
      pluginId.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  /// 数据目录：`appSupport/apk_plugins/<pluginId>/data`。
  static Future<Directory> dataDirectory() async {
    final provider = debugDataDirectoryProvider;
    if (provider != null) return provider();
    final support = await getApplicationSupportDirectory();
    return Directory(
      '${support.path}/apk_plugins/${packageDirName(packageId)}/$dataSubdirName',
    );
  }

  /// 组装 data_manifest.json 文本（安装侧写盘用，纯函数）。
  static String buildManifestJson({
    required String pluginId,
    required String version,
    required Map<String, String> fileSha256,
  }) {
    return jsonEncode({
      'pluginId': pluginId,
      'version': version,
      'files': fileSha256,
    });
  }

  /// 读数据清单（文件名 → 登记 sha256）；缺失/损坏返回 null。
  static Future<Map<String, String>?> _readManifest(Directory dir) async {
    try {
      final file = File('${dir.path}/$manifestFileName');
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      if ('${decoded['pluginId'] ?? ''}' != packageId) return null;
      final files = decoded['files'];
      if (files is! Map) return null;
      return {
        for (final e in files.entries)
          '${e.key}': '${e.value}'.trim().toLowerCase(),
      };
    } catch (_) {
      return null;
    }
  }

  /// 读数据包里一个文件的字节：文件在位、且 sha256 与清单登记
  /// 一致才返回；任一不过返回 null（调用方回落资产路）。本函数
  /// 不抛错——数据路是增益路，坏了只当没装。
  static Future<Uint8List?> readFileBytes(String name) async {
    try {
      final dir = await dataDirectory();
      final manifest = await _readManifest(dir);
      if (manifest == null) return null;
      final expected = manifest[name];
      if (expected == null || expected.isEmpty) return null;
      final file = File('${dir.path}/$name');
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      if (sha256.convert(bytes).toString() != expected) return null;
      return bytes;
    } catch (_) {
      return null;
    }
  }

  /// who's 两件套一起读：两件都过校验才返回，缺一即整路弃用
  /// （半套索引会建出残缺名单，宁可回落资产路）。
  static Future<({Uint8List catalog, Uint8List map})?> readWhosBytes() async {
    final catalog = await readFileBytes(catalogFileName);
    if (catalog == null) return null;
    final map = await readFileBytes(mapFileName);
    if (map == null) return null;
    return (catalog: catalog, map: map);
  }
}
