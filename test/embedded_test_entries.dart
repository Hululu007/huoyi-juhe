import 'dart:io';

import 'package:fqapp/services/builtin_stations.dart';
import 'package:fqapp/services/source_registry.dart';

/// 内嵌站测试条目（2026-11-30 内置站改版适配）：生产登记改走
/// 新 manifest 注册，本 helper 按包内 assets/stations/manifest.json
/// 搭条目——形态与 BuiltinStations.buildBuiltinSiteEntries 的产出
/// 对齐（id=站 id、extra 带 builtinManaged/builtin/internal 等），
/// 供分区/分档测试直接传给 visibleVideoZoneSites /
/// visibleFilmZoneSites。现行 manifest 的 py/jar 行全是演员库
/// 内部借用（internal=true），不在影视区组表出列；直播行不建
/// 登记行、走 LiveSources，同样不纳入本 helper。
List<SourceEntry> embeddedTestEntries() {
  final raw = File('assets/stations/manifest.json').readAsStringSync();
  final rows = parseBuiltinManifest(raw);
  return buildBuiltinSiteEntries(rows);
}
