// 换域名（「更换播放源码链接」）数据层：给一份 .db 库盘点全部
// URL 列里的域名、把 who's 老域名整批换成新域名。
//
// 用户定版口径（2026-12-05，三端同步，以 14:37 收窄为准）：
// - 替换源**锁定 who's 老域名 [whosLegacyPlayHost] 一个**：多
//   域名库里其余域名是别家来源/CDN，只在清单里展示、不给换，
//   从数据层杜绝误伤（点名别家域名直接中文拒绝、一行不动）；
// - 字段覆盖所有含老域名的字段（用户定版原话是「数据库字
//   段」）：两段覆盖——先换认得出的 URL 列（播放 m3u8_url/
//   vod_play_url/play_url＋封面 pic_url/分类封面 cover_image
//   ＋头像 avatar），再全表全列扫描兜底（全部表的全部文本
//   列），映射外的残留列（results 形态库的 results.url、
//   tasks.url 这类）一并换净；结果按「表.列」报总账、按角色
//   （播放/封面/头像）报小计，映射外字段单独成账；
// - 只换 `://` 后的 authority 段（域名[:端口]），路径、参数、
//   集名一字不动；比较按归一化口径（全小写、去两端空白），
//   大写域名、域名后带空格、无路径整段域名等变体行也认得出
//   来——全字段子串 REPLACE 会误伤路径里含域名串的行、又漏
//   掉变体行，两头都不许；
// - 挂载库本来是只读直读，这条是受控写路：真改之前先把原库
//   复制一份备份到应用文档目录，备份失败就不动库。
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'actress_generic_db.dart';

/// who's 老播放域名：这批库爬下来时用的域名，现已过期。换域名
/// 只换它一个（用户 2026-12-05 14:37 定版）。
const whosLegacyPlayHost = 'v-proxy.imgcaches.cc';

/// 新域名默认值：在线库（who's 现行库）正在用的域名，用户可在
/// 对话框里改填。
const whosCurrentPlayHost = 'v.hersav.me';

/// 角色名（报数与盘点分组用）：播放/封面/头像。
const hostSwapRolePlay = 'play';
const hostSwapRoleCover = 'cover';
const hostSwapRoleAvatar = 'avatar';

String hostSwapRoleLabel(String role) => switch (role) {
  hostSwapRolePlay => '播放',
  hostSwapRoleCover => '封面',
  hostSwapRoleAvatar => '头像',
  _ => role,
};

/// 一列待查/待换的 URL 字段：（角色, 表, 列）。
typedef HostSwapColumn = ({String role, String table, String column});

/// 一个域名的盘点结果：归一化 authority（host[:port]，全小写、
/// 去两端空白）＋条数（全部 URL 列按列累计：一行里播放与封面
/// 同域名算 2 条，与替换的按列报数口径一致）。
typedef HostSwapStat = ({String host, int count});

/// 域名（authority）归一化：去两端空白、全小写。老库里同一个
/// 域名有大写、带尾随空格等写法，统计与替换都按归一化口径认
/// 同一家，不然清单里会冒出两行同名域名、替换还会漏掉变体行。
String normalizeAuthorityKey(String raw) => raw.trim().toLowerCase();

/// 用户填的新域名归一化：去空白/协议头/路径/端口，只留 host。
String normalizeHostInput(String input) {
  var text = input.trim().toLowerCase();
  text = text.replaceAll(RegExp(r'^https?://'), '');
  final slash = text.indexOf('/');
  if (slash >= 0) text = text.substring(0, slash);
  final colon = text.indexOf(':');
  if (colon >= 0) text = text.substring(0, colon);
  return text.trim();
}

/// 新域名合法性自检（中文原因；合法回 null）。
String? validateNewHostInput(String host) {
  if (host.isEmpty) return '请填新域名，例如 $whosCurrentPlayHost';
  if (host.length > 100) return '域名太长，不像是域名';
  if (!RegExp(r'^[a-z0-9]([a-z0-9\-\.]*[a-z0-9])?$').hasMatch(host)) {
    return '域名只能有字母、数字、点和中划线，不要带 http:// 和路径';
  }
  if (!host.contains('.')) return '域名要带后缀，例如 $whosCurrentPlayHost';
  return null;
}

bool _isAuthorityEnd(int unit) =>
    unit == 0x2F || // /
    unit == 0x3F || // ?
    unit == 0x23 || // #
    unit == 0x24 || // $（集名/参数分隔）
    unit == 0x22 || // "
    unit == 0x27 || // '
    unit == 0x3C || // <
    unit == 0x3E || // >
    unit == 0x09 || // \t
    unit == 0x0D || // \r
    unit == 0x0A; // \n

/// 在一段文本里把指定域名的 authority 整段换成 [toHost]，返回
/// (新文本, 换掉的处数)。纯函数，方便单测。
///
/// 匹配口径（与鸿蒙影视定版实现同口径）：
/// - 文本里**每一处** `://` 后面的 authority 都查——一条字段
///   里塞多集链接（「第1集$https://…#第2集$https://…」）、带
///   集名前缀都覆盖；
/// - 比较按 [normalizeAuthorityKey] 归一化（大小写不敏感、两
///   端空白不计）——大写 host、域名后带空格的行都算同一家；
/// - 命中后整段 authority 换成 [toHost]：[toHost] 不带端口，
///   老链接带端口的换后端口不保留（老端口是老源站的）；auth-
///   ority 里的 userinfo（user@）原样保留，只换后半；
/// - 路径、参数、协议大小写一字不动；不命中的文本逐字返回。
(String, int) swapAuthorityInUrlText(
  String value, {
  required String fromAuthority,
  required String toHost,
}) {
  final fromKey = normalizeAuthorityKey(fromAuthority);
  if (fromKey.isEmpty || value.isEmpty) return (value, 0);
  final lower = value.toLowerCase();
  var hits = 0;
  var cursor = 0;
  final out = StringBuffer();
  while (true) {
    final schemeEnd = lower.indexOf('://', cursor);
    if (schemeEnd < 0) break;
    final authStart = schemeEnd + 3;
    var authEnd = authStart;
    while (authEnd < value.length &&
        !_isAuthorityEnd(value.codeUnitAt(authEnd))) {
      authEnd++;
    }
    final rawAuth = value.substring(authStart, authEnd);
    final at = rawAuth.lastIndexOf('@');
    final hostPart = at >= 0 ? rawAuth.substring(at + 1) : rawAuth;
    if (normalizeAuthorityKey(hostPart) == fromKey) {
      out.write(value.substring(cursor, authStart));
      if (at >= 0) out.write(rawAuth.substring(0, at + 1));
      out.write(toHost);
      hits++;
    } else {
      out.write(value.substring(cursor, authEnd));
    }
    cursor = authEnd;
    if (authEnd >= value.length) break;
  }
  if (hits == 0) return (value, 0);
  out.write(value.substring(cursor));
  return (out.toString(), hits);
}

/// 盘点/替换共用的 URL 列清单：按结构探针认列——who's 系库的
/// 已知落点（videos 双播放列＋封面、video_play_urls 播放副表、
/// index_categories 分类封面、actress 系表的头像列）优先，再
/// 用通用结构映射（作品表播放/封面列、副表关联播放列）兜底
/// 异名结构。同一（表, 列）只入一次，角色以先认出的为准。
Future<List<HostSwapColumn>> discoverHostSwapColumns(Database db) async {
  final schema = await probeGenericDbSchema(db);
  final byTable = {for (final t in schema.tables) t.table: t};
  bool has(String table, String column) =>
      byTable[table]?.allColumns.contains(column) ?? false;
  final out = <HostSwapColumn>[];
  final seen = <String>{};
  void add(String role, String table, String column) {
    if (!has(table, column)) return;
    if (seen.add('$table.$column')) {
      out.add((role: role, table: table, column: column));
    }
  }

  add(hostSwapRolePlay, 'videos', 'm3u8_url');
  add(hostSwapRolePlay, 'videos', 'vod_play_url');
  add(hostSwapRoleCover, 'videos', 'pic_url');
  add(hostSwapRolePlay, 'video_play_urls', 'play_url');
  add(hostSwapRoleCover, 'index_categories', 'cover_image');
  for (final table in schema.tables) {
    if (!table.table.toLowerCase().contains('actress')) continue;
    for (final column in table.allColumns) {
      if (column == 'avatar' || column == 'avatar_url') {
        add(hostSwapRoleAvatar, table.table, column);
      }
    }
  }
  final works = schema.worksTable;
  if (works != null) {
    final play = works.columnFor(GenericDbRole.playUrl);
    if (play != null) add(hostSwapRolePlay, works.table, play);
    final cover = works.columnFor(GenericDbRole.cover);
    if (cover != null) add(hostSwapRoleCover, works.table, cover);
  }
  for (final relation in schema.relations) {
    final play = relation.columnFor(GenericDbRole.playUrl);
    if (play != null) add(hostSwapRolePlay, relation.table, play);
  }
  return out;
}

/// 一个字段坐标：（表, 列）。全表全列扫描清单与字段级报数用。
typedef HostSwapField = ({String table, String column});

/// 声明类型算不算文本列：含 TEXT/CHAR/CLOB，或没写类型
/// （SQLite 弱类型、没类型的列照样能存文本）算；BLOB 与数值
/// 列不算——全列扫描只扫文本列（二进制列里碰巧有域名字节不
/// 算链接）。
bool _isTextDeclaredType(String declared) {
  final t = declared.trim().toUpperCase();
  if (t.isEmpty) return true;
  if (t.contains('BLOB')) return false;
  return t.contains('TEXT') || t.contains('CHAR') || t.contains('CLOB');
}

/// 全表文本列清单：表名 → 文本列（原名、PRAGMA 顺序）。
/// WITHOUT ROWID 的表不在内：变体慢路按 rowid 捞行，这类表
/// 没有 rowid；映射 URL 列的替换不受影响，只是全列扫描跳过
/// 它们。
Future<Map<String, List<String>>> discoverAllTextColumns(Database db) async {
  final rows = await db.rawQuery(
    "SELECT name, sql FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%' ORDER BY name",
  );
  final out = <String, List<String>>{};
  for (final row in rows) {
    final name = row['name']?.toString() ?? '';
    if (name.isEmpty) continue;
    final sql = row['sql']?.toString().toUpperCase() ?? '';
    if (sql.contains('WITHOUT ROWID')) continue;
    try {
      final cols = await db.rawQuery(
        'PRAGMA table_info(${_quoteIdent(name)})',
      );
      final text = <String>[
        for (final col in cols)
          if (_isTextDeclaredType(col['type']?.toString() ?? ''))
            col['name']?.toString() ?? '',
      ]..removeWhere((c) => c.isEmpty);
      if (text.isNotEmpty) out[name] = text;
    } catch (_) {
      // 读不出结构的表跳过，不挡其他表。
    }
  }
  return out;
}

/// 替换盘点的全列扫描清单：（表, 列）——全部表的全部文本列，
/// 减去映射 URL 列（那些走角色口径、已在 [discoverHostSwap-
/// Columns] 里）。固定列清单会漏映射外的残留列：AV 总库的
/// tasks.url（59,156 行）、results.url（361,681 行）都含老域
/// 名、都不在映射 URL 列里（鸿蒙影视/番茄对账实证）。
Future<List<HostSwapField>> discoverHostSwapScanColumns(
  Database db,
  List<HostSwapColumn> mapped,
) async {
  final textColumns = await discoverAllTextColumns(db);
  final skip = {for (final c in mapped) '${c.table}\x00${c.column}'};
  return [
    for (final entry in textColumns.entries)
      for (final column in entry.value)
        if (!skip.contains('${entry.key}\x00$column'))
          (table: entry.key, column: column),
  ];
}

/// 扫描预筛：逐字段用 SQL 侧 LIKE 数一遍含 [fromKey] 子串的
/// 行数，只回非零的（「表.列」→ 候选行数）。LIKE 对 ASCII 大
/// 小写不敏感，大写变体也数得到；这只是候选数——真改还要过
/// [rewriteHostInColumn] 的 authority 复核，子串碰巧像老域名
/// 的别家链接换不动也不计数。零命中的字段不真改、不把数据
/// 拉进内存逐行扫，大库也跑得动。
Future<Map<String, int>> prescreenHostInFields(
  DatabaseExecutor db,
  List<HostSwapField> fields, {
  required String fromKey,
}) async {
  final out = <String, int>{};
  if (fromKey.isEmpty) return out;
  for (final field in fields) {
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM ${_quoteIdent(field.table)} '
      'WHERE ${_quoteIdent(field.column)} LIKE ?',
      ['%$fromKey%'],
    );
    final n = (rows.first['c'] as num?)?.toInt() ?? 0;
    if (n > 0) out['${field.table}.${field.column}'] = n;
  }
  return out;
}

String _hostExpr(String column) =>
    "CASE WHEN instr(substr($column, instr($column,'://')+3),'/')>0 "
    "THEN substr(substr($column, instr($column,'://')+3),1,"
    "instr(substr($column, instr($column,'://')+3),'/')-1) "
    "ELSE substr($column, instr($column,'://')+3) END";

/// 统计口径与替换口径对齐：按归一化 authority 分组，同域名的
/// 大写/尾随空格变体并成一行计数。
String _hostKeyExpr(String column) =>
    "lower(trim(${_hostExpr(column)}, ' ' || char(9) || char(10) || char(13)))";

String _quoteIdent(String ident) => '"${ident.replaceAll('"', '""')}"';

/// 盘点一份已打开的库：全部 URL 列都扫、按域名分组出数（条数
/// 倒序，最多 [limit] 个）。只读查询，不改库。
Future<List<HostSwapStat>> inventoryHostSwap(
  Database db,
  List<HostSwapColumn> columns, {
  int limit = 30,
}) async {
  final totals = <String, int>{};
  for (final col in columns) {
    final quoted = _quoteIdent(col.column);
    final rows = await db.rawQuery(
      'SELECT ${_hostKeyExpr(quoted)} AS host, COUNT(*) AS c '
      'FROM ${_quoteIdent(col.table)} WHERE $quoted LIKE \'%://%\' '
      'GROUP BY 1',
    );
    for (final row in rows) {
      final host = row['host']?.toString().trim() ?? '';
      if (host.isEmpty) continue;
      totals[host] = (totals[host] ?? 0) + ((row['c'] as num?)?.toInt() ?? 0);
    }
  }
  final stats = [
    for (final entry in totals.entries) (host: entry.key, count: entry.value),
  ]..sort((a, b) => b.count.compareTo(a.count));
  return stats.length > limit ? stats.sublist(0, limit) : stats;
}

/// 清单里 who's 老域名在不在：在 → 它就是唯一可换的源；不在
/// → 这个库没有 who's 老域名、不用换（**不许**拿别家域名顶
/// 上）。
String? hostSwapSourceOf(List<HostSwapStat> stats) {
  for (final stat in stats) {
    if (stat.host == whosLegacyPlayHost) return stat.host;
  }
  return null;
}

/// 在一列里把 [fromKey]（已归一化）换成 [toHost]，返回真改动
/// 的行数。两段走：
/// - 快路：字面形态 `://域名/`（占绝大多数）一条 SQL 换完；
///   WHERE 里再比一次 replace 前后不等，防「匹得上但没真改」
///   的行虚报计数；
/// - 慢路：快路后捞变体残留（大写 host、域名后带空格、无路
///   径整段域名、`$` 结尾等字面形态对不上的行），逐行用
///   [swapAuthorityInUrlText] 验明再改。
Future<int> rewriteHostInColumn(
  DatabaseExecutor db, {
  required String table,
  required String column,
  required String fromKey,
  required String toHost,
}) async {
  final quoted = _quoteIdent(column);
  final literalFrom = '://$fromKey/';
  final literalTo = '://$toHost/';
  var changed = await db.rawUpdate(
    'UPDATE ${_quoteIdent(table)} SET $quoted = replace($quoted, ?, ?) '
    'WHERE $quoted LIKE ? AND replace($quoted, ?, ?) <> $quoted',
    [literalFrom, literalTo, '%$literalFrom%', literalFrom, literalTo],
  );
  final candidates = await db.rawQuery(
    'SELECT rowid AS _rid, $quoted AS v FROM ${_quoteIdent(table)} '
    'WHERE $quoted LIKE \'%://%\' AND lower($quoted) LIKE ?',
    ['%://$fromKey%'],
  );
  for (final row in candidates) {
    final value = row['v']?.toString() ?? '';
    if (value.isEmpty) continue;
    final (next, hits) = swapAuthorityInUrlText(
      value,
      fromAuthority: fromKey,
      toHost: toHost,
    );
    if (hits == 0 || next == value) continue;
    changed += await db.rawUpdate(
      'UPDATE ${_quoteIdent(table)} SET $quoted = ? WHERE rowid = ?',
      [next, row['_rid']],
    );
  }
  return changed;
}

/// 在已打开的写连接（或事务）里按列清单整批换域名，返回
/// 「表.列」→ 改动行数（[FilmLibraryService.replaceDomain] 的
/// 报数形态）。
Future<Map<String, int>> rewriteHostInColumns(
  DatabaseExecutor db,
  List<HostSwapColumn> columns, {
  required String fromHost,
  required String toHost,
}) async {
  final fromKey = normalizeAuthorityKey(fromHost);
  final out = <String, int>{};
  if (fromKey.isEmpty || toHost.isEmpty || fromKey == toHost) return out;
  for (final col in columns) {
    out['${col.table}.${col.column}'] = await rewriteHostInColumn(
      db,
      table: col.table,
      column: col.column,
      fromKey: fromKey,
      toHost: toHost,
    );
  }
  return out;
}

/// 换域名结果：改了多少条、按角色拆的条数、备份落点、失败或
/// 不用换的原因（中文）。
class HostSwapResult {
  const HostSwapResult({
    required this.rowsChanged,
    required this.toHost,
    this.rowsByColumn = const {},
    this.rowsByField = const {},
    this.rowsByOtherField = const {},
    this.backupPath,
    this.error,
    this.noLegacy = false,
  });

  /// 改动条数（按字段累计：一行里播放列与封面列都换了算 2
  /// 条，与 [rowsByField] 的拆分口径一致——[rowsChanged]＝各
  /// 字段之和）。
  final int rowsChanged;

  /// 按角色拆分（仅映射 URL 列）：'play' 播放 / 'cover' 封面
  /// / 'avatar' 头像。作界面首行人话小计用。
  final Map<String, int> rowsByColumn;

  /// 按字段拆分（全部改动字段）：键是「表.列」（如
  /// 'videos.vod_play_url'、'tasks.url'），与鸿蒙影视/番茄对
  /// 账口径一致。总账以这份为准。
  final Map<String, int> rowsByField;

  /// [rowsByField] 里映射 URL 列之外的字段（全列扫描兜底换
  /// 到的，如 tasks.url、results.url）：界面单独一行报出
  /// 来，让用户看见残留列也被清了。
  final Map<String, int> rowsByOtherField;
  final String toHost;

  /// 改前备份的落点（真改了才有；备份在应用文档目录
  /// hostswap_backups/ 下，原库同目录可能只读、放不下）。
  final String? backupPath;

  /// 失败原因（中文）；为 null 不代表改了（见 [noLegacy]）。
  final String? error;

  /// 库里根本没有 who's 老域名：不用换、零写入（连备份都没
  /// 做）。
  final bool noLegacy;

  bool get ok => error == null && !noLegacy && rowsChanged > 0;
}

/// 打开库的接缝（测试注入 FFI 工厂用）；默认走 sqflite 本体。
typedef HostSwapDbOpener =
    Future<Database> Function(String path, {required bool readOnly});

Future<Database> _defaultHostSwapOpener(
  String path, {
  required bool readOnly,
}) => openDatabase(path, readOnly: readOnly, singleInstance: false);

/// 备份目录接缝（测试注入临时目录用）；默认应用文档目录下
/// hostswap_backups/。
Future<Directory> defaultHostSwapBackupDir() async {
  final docs = await getApplicationDocumentsDirectory();
  return Directory(path.join(docs.path, 'hostswap_backups'));
}

/// 把一份 .db 库里的 who's 老域名整批换成 [toHost]（路径、参
/// 数一律不动），其余域名一字不改。
///
/// 替换源锁死 [whosLegacyPlayHost]：[fromHost] 传了别家域名直
/// 接中文拒绝、不动库。库里没有老域名 → [HostSwapResult.
/// noLegacy]、零写入（老域名只藏在映射外残留列里也算有，不
/// 许误判不用换）。真要改之前先备份原库（备份失败不动库），
/// 替换在单个事务里完成：先换映射 URL 列，再全表全列扫描
/// 兜底（见 [discoverHostSwapScanColumns]）。
Future<HostSwapResult> rewriteWhosHostInDbFile(
  String dbPath, {
  required String toHost,
  String fromHost = whosLegacyPlayHost,
  HostSwapDbOpener? opener,
  Future<Directory> Function()? backupDirResolver,
}) async {
  final target = normalizeHostInput(toHost);
  final invalid = validateNewHostInput(target);
  if (invalid != null) {
    return HostSwapResult(rowsChanged: 0, toHost: target, error: invalid);
  }
  final fromKey = normalizeAuthorityKey(fromHost);
  if (fromKey.isNotEmpty && fromKey != whosLegacyPlayHost) {
    return HostSwapResult(
      rowsChanged: 0,
      toHost: target,
      error: '只换 who\'s 老域名 $whosLegacyPlayHost，'
          '其他域名是别家来源、不能换',
    );
  }
  if (fromKey == target) {
    return HostSwapResult(
      rowsChanged: 0,
      toHost: target,
      error: '新域名就是 who\'s 老域名，不用换',
    );
  }
  final file = File(dbPath);
  if (!file.existsSync() || file.lengthSync() == 0) {
    return HostSwapResult(
      rowsChanged: 0,
      toHost: target,
      error: '库文件不存在或为空',
    );
  }
  final open = opener ?? _defaultHostSwapOpener;

  // 先只读盘点：没有老域名就不用换（零写入、连备份都不做）。
  // 盘点分两层：映射 URL 列的展示盘点＋全列扫描预筛——老域名
  // 只藏在残留列（如 tasks.url）里、映射列一条没有时，预筛
  // 命中也算「有」，不许误判不用换。
  List<HostSwapColumn> columns;
  List<HostSwapField> scanColumns;
  try {
    final readDb = await open(dbPath, readOnly: true);
    try {
      columns = await discoverHostSwapColumns(readDb);
      scanColumns = await discoverHostSwapScanColumns(readDb, columns);
      if (columns.isEmpty && scanColumns.isEmpty) {
        return HostSwapResult(
          rowsChanged: 0,
          toHost: target,
          error: '这个库没有认得出的链接字段，换不了域名',
        );
      }
      var hasLegacy = false;
      if (columns.isNotEmpty) {
        final stats = await inventoryHostSwap(readDb, columns);
        hasLegacy = hostSwapSourceOf(stats) != null;
      }
      if (!hasLegacy && scanColumns.isNotEmpty) {
        final hits = await prescreenHostInFields(
          readDb,
          scanColumns,
          fromKey: whosLegacyPlayHost,
        );
        hasLegacy = hits.isNotEmpty;
      }
      if (!hasLegacy) {
        return HostSwapResult(rowsChanged: 0, toHost: target, noLegacy: true);
      }
    } finally {
      await readDb.close();
    }
  } catch (e) {
    return HostSwapResult(
      rowsChanged: 0,
      toHost: target,
      error: '打开库失败：$e',
    );
  }

  // 改前备份：原库复制到应用文档目录（挂载库原件可能在只读
  // 位置/外置目录，同目录放不下备份）。备份失败不动库。
  String backupPath;
  try {
    final dir = await (backupDirResolver ?? defaultHostSwapBackupDir)();
    await dir.create(recursive: true);
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-');
    backupPath = path.join(
      dir.path,
      '${path.basename(dbPath)}.hostswap-$stamp.bak',
    );
    await file.copy(backupPath);
    final wal = File('$dbPath-wal');
    if (wal.existsSync()) await wal.copy('$backupPath-wal');
  } catch (e) {
    return HostSwapResult(
      rowsChanged: 0,
      toHost: target,
      error: '备份原库失败，没动库：$e',
    );
  }

  var changed = 0;
  final byRole = <String, int>{};
  final byField = <String, int>{};
  final byOtherField = <String, int>{};
  try {
    final db = await open(dbPath, readOnly: false);
    try {
      await db.transaction((txn) async {
        // 第一段：映射 URL 列（角色口径）。
        for (final col in columns) {
          final n = await rewriteHostInColumn(
            txn,
            table: col.table,
            column: col.column,
            fromKey: whosLegacyPlayHost,
            toHost: target,
          );
          if (n > 0) {
            byRole[col.role] = (byRole[col.role] ?? 0) + n;
            byField['${col.table}.${col.column}'] = n;
            changed += n;
          }
        }
        // 第二段：全表全列扫描兜底——映射外的文本列先预筛，
        // 有候选才真改；命中行还要过 rewriteHostInColumn 的
        // authority 复核，子串碰巧像老域名的别家链接换不动、
        // 也不计数。
        final hits = await prescreenHostInFields(
          txn,
          scanColumns,
          fromKey: whosLegacyPlayHost,
        );
        for (final field in scanColumns) {
          if (!hits.containsKey('${field.table}.${field.column}')) {
            continue;
          }
          final n = await rewriteHostInColumn(
            txn,
            table: field.table,
            column: field.column,
            fromKey: whosLegacyPlayHost,
            toHost: target,
          );
          if (n > 0) {
            byField['${field.table}.${field.column}'] = n;
            byOtherField['${field.table}.${field.column}'] = n;
            changed += n;
          }
        }
      });
    } finally {
      await db.close();
    }
  } catch (e) {
    return HostSwapResult(
      rowsChanged: changed,
      toHost: target,
      rowsByColumn: byRole,
      rowsByField: byField,
      rowsByOtherField: byOtherField,
      backupPath: backupPath,
      error: '换域名失败（原库备份在 $backupPath）：$e',
    );
  }
  return HostSwapResult(
    rowsChanged: changed,
    toHost: target,
    rowsByColumn: byRole,
    rowsByField: byField,
    rowsByOtherField: byOtherField,
    backupPath: backupPath,
  );
}
