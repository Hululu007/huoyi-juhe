import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import '../services/gzip_sniff.dart';
import '../services/import_failure_record.dart';
import '../services/public_folder.dart';
import '../services/stream_copy.dart';
import 'actress_database.dart' show applyActressDbReadPragmas;
import 'actress_db_kind.dart' show startsWithSqliteMagic;
import 'actress_db_source.dart';
import 'actress_generic_db.dart';
import 'actress_library_version.dart';
import 'actress_magnet_library.dart';
import 'actress_sql_import.dart';

/// 双库导入服务（2026-11-27 双库批）：统一入口收 .db / .sql /
/// .sql.gz，落点一律是 imported 槽（App 私有目录固定落点，见
/// [ActressDbSource]），外置库一个字都不写，选中文件也绝不原地
/// 当库用。
///
/// - .sql / .sql.gz：复用 [ActressSqlImporter]（流式执行→归一化
///   →结构校验→备份 .bak→换库，失败原 imported 不动）。iOS
///   现有 tile 本来就是往同一落点导（iosDbPath 与 imported 槽
///   同路径），语义一致、iOS 流程未改。
/// - .db：先验后换——选中文件先以只读方式打开做结构探测
///   （[validateActressDbFile]：严格结构认 videos 表、通用结构认
///   探测到的作品表，两者都要作品数 > 0），过了才拷进 imported
///   槽：先拷到同目录中转文件，旧 imported 留 .bak，中转改名
///   就位；校验不过给中文报错、imported 槽原样不动。
///   数据库版本门已全拆（2026-11-28 用户令）：schema_meta 的
///   版本字段缺失或写任意值都不拒收，版本信息只在换库成功后
///   回读、随激活记录留痕（见 actress_library_version.dart）。
/// - 外置文件导入激活（[importExternalFile]）：外置槽的
///   MYTV/db/女优库.db 只是导入来源，点它才走上面 .db 同一条
///   链（结构校验＋拷入 imported 槽），不点不生效；外置文件
///   本身一个字不写。
///
/// 导入成功 = 激活：两路换库成功后都调
/// [ActressDbSource.markActivated] 落激活记录（origin=import），
/// 演员库才开始出数据；失败一律不落记录、已激活的旧库不动。
///
/// 【回读验收（2026-12-04 在线导入批）】换库激活后还要过
/// 一道回读验收：落槽新库的作品/播放地址/女优三项计数与
/// 基线（.db 路 = 源文件实测、.sql 路 = 导入器自报）逐项
/// 对平才算真成功；对不上（或基线可测而新库回读打不开）
/// 立即回滚——.bak 顶回旧库＋激活记录恢复导入前快照，给
/// 中文报错。在线下载、本地选文件、市场点装三路都经本服
/// 务，同一套验收，不分彼此。基线数不出来（计数通道不可
/// 用）时跳过验收，不因验收手段缺失误杀导入。
///
/// 报错全中文且分开说：文件读不到 / 格式不对 / 作品数为 0 /
/// 复制失败（空间不足等）各是各的文案。
///
/// 【2026-11-30 整搬批切片 2B 处置：保留为兼容门面，不删】
/// 本文件原定优先删除、消费方改接 ActressSqlImporter /
/// ActressDirectDbImporter，但实查牵连过大：import_job_service
/// （后台导入任务）、source_management_page、
/// site_library_bundle 三处生产消费 + 9 个以上测试文件都按
/// 本服务的构造注入面（dbValidator / dbVersionChecker /
/// magnetDbOpener 可注入校验与开库）装配；且
/// ActressDirectDbImporter 的校验口径（必备四表＋播放地址
/// 数 >0）严于本门面（还认通用结构作品表），全量改接会拒
/// 收现行可导的库。故按备选保留门面：.sql 路本就委托搬运
/// 后的 [ActressSqlImporter]；磁力自动登记已改委托搬运后
/// 的 [SqfliteMagnetLibraryStore.ensureAutoRegistered]；
/// .db/.db.gz 的先验后换保留门面实现（换库纪律与直导器同
/// 套：关连接→.bak→改名顶替→失败恢复），对外 API 形状
/// （ActressDbImportService / ActressDbImportOutcome /
/// validateActressDbFile）不变。

/// .db 校验结果：认得出作品表且作品数 > 0 才 [ok]。
class ActressDbValidation {
  const ActressDbValidation({
    required this.ok,
    this.works = 0,
    this.error,
  });

  final bool ok;

  /// 探测到的作品数（严格库 = videos 行数，通用库 = 作品表行数）。
  final int works;

  /// 中文失败原因（ok 时为空）。
  final String? error;
}

/// .db 校验器（可注入：测试用假件，不硬依赖真机 sqflite）。
typedef ActressDbValidator = Future<ActressDbValidation> Function(
  String dbPath,
);

/// 默认 .db 校验：只读打开选中文件探结构（见
/// [validateActressDbFile]）。
Future<ActressDbValidation> validateActressDbFile(String dbPath) async {
  final file = File(dbPath);
  if (!file.existsSync()) {
    return const ActressDbValidation(ok: false, error: '选中的文件读不到');
  }
  if (file.lengthSync() == 0) {
    return const ActressDbValidation(ok: false, error: '选中的文件是空的');
  }
  // SQLite 文件头：不是这个头就不是数据库文件，先挡掉改了
  // 后缀的文本/压缩包，报错也说得清。
  try {
    final raf = await file.open();
    final head = await raf.read(16);
    await raf.close();
    const magic = 'SQLite format 3';
    final headText = String.fromCharCodes(
      head.takeWhile((b) => b != 0),
    );
    if (!headText.startsWith(magic)) {
      return const ActressDbValidation(
        ok: false,
        error: '这个文件不是数据库文件（.db 请选择 SQLite 数据库）',
      );
    }
  } catch (_) {
    return const ActressDbValidation(ok: false, error: '选中的文件读不到');
  }
  Database? db;
  try {
    db = await openDatabase(
      dbPath,
      readOnly: true,
      singleInstance: false,
      onOpen: applyActressDbReadPragmas,
    );
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final names = {for (final row in tables) row['name'].toString()};
    if (names.contains('videos')) {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM videos');
      final works = (rows.first['c'] as num?)?.toInt() ?? 0;
      if (works <= 0) {
        return const ActressDbValidation(
          ok: false,
          error: '这个数据库里没有作品，已取消导入',
        );
      }
      return ActressDbValidation(ok: true, works: works);
    }
    final schema = await probeGenericDbSchema(db);
    final worksTable = schema.worksTable;
    if (worksTable == null) {
      return const ActressDbValidation(
        ok: false,
        error: '认不出这个数据库的结构：没有同时带标题与播放地址的作品表',
      );
    }
    final escaped = worksTable.table.replaceAll('"', '""');
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$escaped"');
    final works = (rows.first['c'] as num?)?.toInt() ?? 0;
    if (works <= 0) {
      return const ActressDbValidation(
        ok: false,
        error: '这个数据库里没有作品，已取消导入',
      );
    }
    return ActressDbValidation(ok: true, works: works);
  } catch (e) {
    return ActressDbValidation(
      ok: false,
      error: '这个数据库打不开：${sanitizeImportFailureReason('$e')}',
    );
  } finally {
    try {
      await db?.close();
    } catch (_) {}
  }
}

/// 导入回读验收的计数快照（2026-12-04 在线导入批）：作品 /
/// 播放地址 / 女优三项行数。-1 = 源文件里没有这张表（通用
/// 结构库只有作品表），不参与对平；数得到的每一项，导入
/// 落槽后回读必须逐项相等，对不上即判定导入没落稳、回滚
/// 旧库——不许账面成功、库里残缺。
class ActressDbTableCounts {
  const ActressDbTableCounts({
    this.videos = -1,
    this.playUrls = -1,
    this.actresses = -1,
  });

  final int videos;
  final int playUrls;
  final int actresses;

  /// 与回读快照对平：回 null = 全对得上；否则回第一处对不
  /// 上的中文说明（期望 → 回读）。
  String? mismatchAgainst(ActressDbTableCounts actual) {
    String? check(String label, int expected, int got) {
      if (expected < 0) return null;
      if (got == expected) return null;
      return '$label期望 $expected、回读 $got';
    }

    return check('作品数', videos, actual.videos) ??
        check('播放地址数', playUrls, actual.playUrls) ??
        check('女优数', actresses, actual.actresses);
  }
}

/// 计数器（可注入：测试用假件，不硬依赖真机 sqflite）。
typedef ActressDbTableCounter =
    Future<ActressDbTableCounts?> Function(String dbPath);

/// 默认计数：只读开库数三表。严格库（有 videos 表）三项
/// 都数（缺的表记 -1）；通用结构数探测到的作品表（其余
/// -1）；文件打不开/认不出结构回 null（调用方按「基线可
/// 不可测」决定跳过验收还是判没落稳，见
/// [ActressDbImportService] 的回读验收）。
Future<ActressDbTableCounts?> countActressDbFileTables(String dbPath) async {
  final file = File(dbPath);
  if (!file.existsSync() || file.lengthSync() == 0) return null;
  Database? db;
  try {
    db = await openDatabase(
      dbPath,
      readOnly: true,
      singleInstance: false,
      onOpen: applyActressDbReadPragmas,
    );
    final tables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final names = {for (final row in tables) row['name'].toString()};
    Future<int> countOf(String table) async {
      final rows = await db!.rawQuery('SELECT COUNT(*) AS c FROM "$table"');
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    if (names.contains('videos')) {
      return ActressDbTableCounts(
        videos: await countOf('videos'),
        playUrls: names.contains('video_play_urls')
            ? await countOf('video_play_urls')
            : -1,
        actresses: names.contains('actresses')
            ? await countOf('actresses')
            : -1,
      );
    }
    final schema = await probeGenericDbSchema(db);
    final worksTable = schema.worksTable;
    if (worksTable == null) return null;
    final escaped = worksTable.table.replaceAll('"', '""');
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$escaped"');
    return ActressDbTableCounts(
      videos: (rows.first['c'] as num?)?.toInt() ?? 0,
    );
  } catch (_) {
    return null;
  } finally {
    try {
      await db?.close();
    } catch (_) {}
  }
}

/// 一次导入的结果（.db 与 .sql 两路统一形状）。
class ActressDbImportOutcome {
  const ActressDbImportOutcome({
    required this.ok,
    this.error,
    this.videos = 0,
    this.actresses = 0,
    this.playUrls = 0,
    this.warnings = const [],
    this.needsReload = false,
  });

  final bool ok;
  final String? error;

  /// 作品数（.db 路 = 校验时数到的作品数；.sql 路 = 导入器结果）。
  final int videos;
  final int actresses;
  final int playUrls;
  final List<String> warnings;

  /// true = imported 槽文件已被换动，调用方应重读数据库。
  final bool needsReload;
}

/// .db 版本信息回读（可注入：测试用假件）。换库成功后回读
/// 新库的 schema_meta 版本字段随激活记录留痕；[error] 只报
/// 文件读不到/打不开这类结构问题，版本字段本身不再有任何
/// 拒收判定（2026-11-28 版本门全拆），调用方也不拿它拒收。
typedef ActressDbVersionChecker = Future<
  ({ActressLibraryVersionInfo info, String? error})
> Function(String dbPath);

/// 双库导入服务：文件已落到本地路径后调 [importLocalFile]。
/// 选文件（SAF 原生）与收件拷贝在管理页做，与 iOS tile 同款。
class ActressDbImportService {
  ActressDbImportService({
    ActressDbSource? source,
    ActressDbValidator? dbValidator,
    ActressSqlImporter? sqlImporter,
    ActressDbVersionChecker? dbVersionChecker,
    ActressDbTableCounter? tableCounter,
    Future<String> Function()? publicRootProvider,
    // 导入后磁力分类自动登记开导入槽库的口（仅测试注入，
    // 生产走数据层缺省 sqflite 打开）。参数名须公开（私有初
    // 始化形参跨库传不进来），故不用 this._magnetDbOpener。
    // ignore: prefer_initializing_formals
    Future<Database> Function(String path)? magnetDbOpener,
  }) : _source = source ?? ActressDbSource.instance,
       _dbValidator = dbValidator ?? validateActressDbFile,
       _sqlImporter = sqlImporter ?? ActressSqlImporter(),
       _dbVersionChecker =
           dbVersionChecker ??
           ((path) => checkActressDbFileVersion(path)),
       _tableCounter = tableCounter ?? countActressDbFileTables,
       _publicRootProvider = publicRootProvider ?? PublicFolder.publicRoot,
       // ignore: prefer_initializing_formals
       _magnetDbOpener = magnetDbOpener;

  final ActressDbSource _source;
  final ActressDbValidator _dbValidator;
  final ActressSqlImporter _sqlImporter;
  final ActressDbVersionChecker _dbVersionChecker;
  final ActressDbTableCounter _tableCounter;
  final Future<Database> Function(String path)? _magnetDbOpener;

  /// 手机根目录提供者（MYTV/db 直读入口用；测试可注入）。
  final Future<String> Function() _publicRootProvider;

  /// MYTV/db 目录（手机根目录下，与站点库同一个 MYTV/db）。
  ///
  /// 大文件导入的正路（2026-11-28 同病同源补修）：系统文件选择器
  /// （file_selector 安卓插件）在选文件时就把整个文件读进内存
  /// 字节数组再过通道——901MB 的女优库 .db 在点选那一步就会把
  /// 进程撑爆、闪退回桌面（站点库合并文件已真机实证）。MYTV/db
  /// 里的文件有真实稳定路径，按路径直接流式导入：不经选择器、
  /// 不拷收件文件、一字节不先进内存。
  Future<Directory> mytvDbDirectory() async {
    final root = await _publicRootProvider();
    return Directory('$root/MYTV/db');
  }

  /// MYTV/db 里能「导入」的文件：只有 .sql / .sql.gz（SQL 脚本）。
  ///
  /// 2026-12-15 用户令：.db 是现成库文件，该「挂载直读」，不该当
  /// 导入件再搬一遍数据（既慢又白耗空间）。所以这里只认 sql，db
  /// 交给 [listMytvDbMountFiles] 走挂载。
  Future<List<({String name, String path, int sizeBytes})>>
  listMytvDbImportFiles() async {
    return _listMytvDbFiles(sqlOnly: true);
  }

  /// MYTV/db 里能「挂载」的文件：只有 .db / .db.gz（现成库，直读）。
  Future<List<({String name, String path, int sizeBytes})>>
  listMytvDbMountFiles() async {
    return _listMytvDbFiles(sqlOnly: false);
  }

  /// 列 MYTV/db 下的文件：只取名字与大小，不读内容。目录不存在回空表。
  Future<List<({String name, String path, int sizeBytes})>> _listMytvDbFiles({
    required bool sqlOnly,
  }) async {
    final dir = await mytvDbDirectory();
    if (!await dir.exists()) return const [];
    final out = <({String name, String path, int sizeBytes})>[];
    await for (final entity in dir.list()) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      final lower = name.toLowerCase();
      final isSql = lower.endsWith('.sql') || lower.endsWith('.sql.gz');
      final isDb = lower.endsWith('.db') || lower.endsWith('.db.gz');
      if (sqlOnly ? !isSql : !isDb) continue;
      out.add(
        (name: name, path: entity.path, sizeBytes: await entity.length()),
      );
    }
    out.sort((a, b) => a.name.compareTo(b.name));
    return out;
  }

  /// 导入一个本地文件（按后缀分路）到 imported 槽。
  ///
  /// [closeDatabase] 只在真正换库前调（关当前主库连接，好让读库
  /// 层重开新文件）；校验不过时不调、任何现有库都不动。
  Future<ActressDbImportOutcome> importLocalFile({
    required String localPath,
    required Future<void> Function() closeDatabase,
    void Function(ActressSqlImportProgress)? onProgress,
    bool Function()? isCancelled,
    String? sourceName,
  }) async {
    final outcome = await _importLocalFile(
      localPath: localPath,
      closeDatabase: closeDatabase,
      onProgress: onProgress,
      isCancelled: isCancelled,
      sourceName: sourceName,
    );
    _recordOutcome(outcome);
    return outcome;
  }

  /// 导入结果落「最近一次失败」记录（2026-11-29 失败可见化
  /// 批）：成功清掉导入范围的旧失败；失败（用户主动取消除
  /// 外）把中文原因存住，管理页进页直接展示，用户截图即可
  /// 报障、不再依赖翻日志文件。
  void _recordOutcome(ActressDbImportOutcome outcome) {
    if (outcome.ok) {
      unawaited(
        ImportFailureStore.clearIfScope(ImportFailureStore.scopeImport),
      );
      return;
    }
    final error = outcome.error;
    if (error == null || error.contains('已取消')) return;
    unawaited(
      ImportFailureStore.record(
        scopeZh: ImportFailureStore.scopeImport,
        reasonZh: error,
      ),
    );
  }

  Future<ActressDbImportOutcome> _importLocalFile({
    required String localPath,
    required Future<void> Function() closeDatabase,
    void Function(ActressSqlImportProgress)? onProgress,
    bool Function()? isCancelled,
    String? sourceName,
  }) async {
    final lower = localPath.toLowerCase();
    final isSql = lower.endsWith('.sql') || lower.endsWith('.sql.gz');
    final isDbGz = lower.endsWith('.db.gz');
    final isDb = lower.endsWith('.db');
    if (!isSql && !isDb && !isDbGz) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '只认 .db、.db.gz、.sql 或 .sql.gz 文件',
      );
    }
    final file = File(localPath);
    if (!file.existsSync() || file.lengthSync() == 0) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '选中的文件读不到或为空',
      );
    }
    final importedPath = await _source.importedDbPath();
    if (importedPath.isEmpty) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '导入落点不可用，请稍后再试',
      );
    }
    // 分路改按内容不按后缀（2026-12-01 导入嗅探批）：后缀
    // 只作上面的收件门槛——读文件头定路（gzip 先按魔数嗅
    // 探解压看头）：解压后头是 SQLite 魔数走 .db 路（本体
    // 直走 .db、压缩的先解压），其余走 SQL 路。明文叫
    // .db.gz、二进制库叫 .sql、gzip 叫 .db 这类改名文件
    // 不再被后缀送错路整单失败。嗅探本身失败（坏 gzip
    // 等）时回落后缀分路，不让认路先于导入报错。
    var routeDb = isDb || isDbGz;
    var routeViaGz = isDbGz;
    try {
      final raf = await file.open();
      List<int> rawHead;
      try {
        rawHead = await raf.read(2);
      } finally {
        await raf.close();
      }
      final gz = hasGzipMagic(rawHead);
      final head = <int>[];
      await for (final chunk in maybeGunzipStream(file.openRead())) {
        head.addAll(chunk);
        if (head.length >= 16) break;
      }
      if (startsWithSqliteMagic(head)) {
        routeDb = true;
        routeViaGz = gz;
      } else if (head.isNotEmpty) {
        routeDb = false;
        routeViaGz = false;
      }
    } catch (_) {
      // 回落后缀分路（routeDb/routeViaGz 保持初值）。
    }
    if (!routeDb) {
      return _importSql(
        sqlPath: localPath,
        importedPath: importedPath,
        closeDatabase: closeDatabase,
        onProgress: onProgress,
        isCancelled: isCancelled,
        sourceName: sourceName,
      );
    }
    if (routeViaGz) {
      return _importDbGz(
        gzPath: localPath,
        importedPath: importedPath,
        closeDatabase: closeDatabase,
        sourceName: sourceName,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    }
    return _importDb(
      pickedPath: localPath,
      importedPath: importedPath,
      closeDatabase: closeDatabase,
      sourceName: sourceName,
      onProgress: onProgress,
      isCancelled: isCancelled,
    );
  }

  /// .db.gz 路（2026-11-29 瘦身批新增）：流式解压到 imported
  /// 槽同目录的中转 .db（整文件不进内存），再走与 .db 完全
  /// 相同的一条链（结构校验→拷入→换库→激活）。解压失败/
  /// 解出来不是数据库，都在换库之前停下、原库不动，中转
  /// 文件用完即删。完整库与瘦身库的 .db.gz 同走此路（新增
  /// 路径，原 .db/.sql/.sql.gz 三形态行为不变）。
  Future<ActressDbImportOutcome> _importDbGz({
    required String gzPath,
    required String importedPath,
    required Future<void> Function() closeDatabase,
    String? sourceName,
    void Function(ActressSqlImportProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final stagingPath = '$importedPath.dbgunzip';
    final staging = File(stagingPath);
    var cancelled = false;
    try {
      await staging.parent.create(recursive: true);
      if (staging.existsSync()) await staging.delete();
      final totalBytes = await File(gzPath).length();
      var readBytes = 0;
      final sink = staging.openWrite();
      try {
        // 解压按内容嗅探不按扩展名（gzip_sniff.dart）：被
        // 分路送进这条路的文件按内容定已是压缩库，嗅探再
        // 兜一层，明文误入也不炸。进度按压缩侧已读字节算
        // （导入加固批）：原始流先计数再进解压，解压途中可
        // 取消，不再整段无声跑完。
        final counted = File(gzPath).openRead().map((chunk) {
          if (isCancelled?.call() ?? false) {
            cancelled = true;
            throw const StreamCopyCancelled();
          }
          readBytes += chunk.length;
          onProgress?.call(
            ActressSqlImportProgress(
              phase: '正在解压数据库',
              statements: 0,
              bytesRead: readBytes,
              totalBytes: totalBytes,
            ),
          );
          return chunk;
        });
        await sink.addStream(maybeGunzipStream(counted));
      } finally {
        await sink.close();
      }
      if (cancelled) {
        try {
          if (staging.existsSync()) await staging.delete();
        } catch (_) {}
        return const ActressDbImportOutcome(
          ok: false,
          error: '导入已取消',
        );
      }
      if (!staging.existsSync() || staging.lengthSync() == 0) {
        return const ActressDbImportOutcome(
          ok: false,
          error: '解压 .db.gz 失败：解出来的文件为空',
        );
      }
    } catch (e) {
      try {
        if (staging.existsSync()) await staging.delete();
      } catch (_) {}
      if (cancelled || e is StreamCopyCancelled) {
        return const ActressDbImportOutcome(
          ok: false,
          error: '导入已取消',
        );
      }
      return ActressDbImportOutcome(
        ok: false,
        error:
            '解压 .db.gz 失败：${sanitizeImportFailureReason('$e')}',
      );
    }
    try {
      return await _importDb(
        pickedPath: stagingPath,
        importedPath: importedPath,
        closeDatabase: closeDatabase,
        sourceName: sourceName,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
    } finally {
      try {
        if (staging.existsSync()) await staging.delete();
      } catch (_) {}
    }
  }

  /// 计数（吞错回 null）：计数通道本身不可用（测试座没有
  /// sqflite、文件打不开）时按「数不出来」处理，验收据此
  /// 决定跳过还是判失败，绝不因验收手段缺失误杀导入。
  Future<ActressDbTableCounts?> _tryCount(String path) async {
    try {
      return await _tableCounter(path);
    } catch (_) {
      return null;
    }
  }

  /// 回滚到导入前（回读验收不过时用）：换库时留的 .bak 顶
  /// 回 live（没有 .bak = 首次导入，删掉没验过的新库回到
  /// 未导入态），激活记录恢复导入前快照（没有就清掉）——
  /// 文件与记录同回导入前那一版。回滚自身失败也吞掉：
  /// status() 的 .bak 恢复还能再兜一层。
  Future<void> _rollbackToPrevious({
    required String importedPath,
    required Future<void> Function() closeDatabase,
    required ActressDbActivation? priorActivation,
  }) async {
    try {
      await closeDatabase();
    } catch (_) {}
    final live = File(importedPath);
    final bak = File('$importedPath.bak');
    try {
      if (bak.existsSync()) {
        if (live.existsSync()) await live.delete();
        await bak.rename(importedPath);
      } else if (live.existsSync()) {
        await live.delete();
      }
    } catch (_) {}
    try {
      if (priorActivation != null) {
        await _source.restoreActivation(priorActivation);
      } else {
        await _source.clearActivation();
      }
    } catch (_) {}
    _source.notifyChanged();
  }

  /// 回读验收（2026-12-04 在线导入批，在线/本地/市场三路
  /// 同一套）：落槽激活后回读新库计数，与基线逐项对平才
  /// 算真成功。
  /// - 基线可测而回读对不上 → 回中文原因（调用方回滚）。
  /// - 基线本身数不出来（计数通道不可用，如测试座没有
  ///   sqflite）→ 回 null 跳过：结构校验已经把过关，不因
  ///   验收手段缺失误杀导入。
  /// - [failWhenActualMissing]：基线是经同一计数器实测的
  ///   （.db 路基线数自源文件——计数器刚在源文件上成功
  ///   过），回读数不出来即新库打不开、判没落稳；.sql 路
  ///   基线是导入器自报数、计数器在本轮没被证明可用，回
  ///   读数不出来按通道不可用跳过。
  /// 回 null = 通过（或跳过）；[actualOut] 带回回读快照，
  /// 成功结果行数以它为准。
  Future<String?> _verifyReadBack({
    required String importedPath,
    required ActressDbTableCounts? baseline,
    required bool failWhenActualMissing,
    required void Function(ActressDbTableCounts? actual) actualOut,
  }) async {
    if (baseline == null) {
      actualOut(null);
      return null;
    }
    final actual = await _tryCount(importedPath);
    actualOut(actual);
    if (actual == null) {
      return failWhenActualMissing ? '导入后回读打不开新库' : null;
    }
    return baseline.mismatchAgainst(actual);
  }

  Future<ActressDbImportOutcome> _importSql({
    required String sqlPath,
    required String importedPath,
    required Future<void> Function() closeDatabase,
    void Function(ActressSqlImportProgress)? onProgress,
    bool Function()? isCancelled,
    String? sourceName,
  }) async {
    // 回滚快照：导入前的激活记录（回读验收不过时恢复它，
    // 与 .bak 文件顶回配套，见 _rollbackToPrevious）。
    final priorActivation = await _source.loadActivation();
    final result = await _sqlImporter.importFile(
      sqlPath: sqlPath,
      dbPath: importedPath,
      closeDatabase: closeDatabase,
      onProgress: onProgress ?? (_) {},
      isCancelled: isCancelled,
    );
    var warnings = result.warnings;
    if (result.ok) {
      // 激活：回读新库版本字段落激活记录留痕（回读失败不挡
      // 激活，版本信息留空；版本字段不参与任何判定）。
      var info = const ActressLibraryVersionInfo();
      try {
        info = (await _dbVersionChecker(importedPath)).info;
      } catch (_) {}
      await _source.markActivated(
        origin: 'import',
        libraryVersion: info.libraryVersion,
        formatVersion: info.formatVersion,
        coreVersion: info.coreVersion,
      );
      // 回读验收：基线 = 导入器在临时库校验时实数的三项
      // （落槽的库就是那份临时库改名，两边必须逐项相等）。
      ActressDbTableCounts? readBack;
      final verifyError = await _verifyReadBack(
        importedPath: importedPath,
        baseline: ActressDbTableCounts(
          videos: result.videos,
          playUrls: result.playUrls,
          actresses: result.actresses,
        ),
        failWhenActualMissing: false,
        actualOut: (actual) => readBack = actual,
      );
      if (verifyError != null) {
        await _rollbackToPrevious(
          importedPath: importedPath,
          closeDatabase: closeDatabase,
          priorActivation: priorActivation,
        );
        return ActressDbImportOutcome(
          ok: false,
          error: '导入后回读对不上（$verifyError），已恢复原来的数据库，现有数据库没变',
          needsReload: true,
        );
      }
      warnings = [
        ...warnings,
        ...await _autoRegisterMagnets(
          importedPath,
          sourceName ?? sqlPath.split('/').last.split('\\').last,
        ),
      ];
      return ActressDbImportOutcome(
        ok: true,
        videos: readBack?.videos ?? result.videos,
        actresses: _nonNegative(readBack?.actresses, result.actresses),
        playUrls: _nonNegative(readBack?.playUrls, result.playUrls),
        warnings: warnings,
        needsReload: result.needsReload,
      );
    }
    return ActressDbImportOutcome(
      ok: result.ok,
      error: result.error,
      videos: result.videos,
      actresses: result.actresses,
      playUrls: result.playUrls,
      warnings: warnings,
      needsReload: result.needsReload,
    );
  }

  /// 计数快照里的 -1（源文件没这张表）落到结果行数时按
  /// 「没数到」回退导入器/校验自报数，不把 -1 漏给界面。
  static int _nonNegative(int? value, int fallback) =>
      (value == null || value < 0) ? fallback : value;

  /// 整库导入后的磁力分类自动登记（2026-11-28 用户令）：
  /// 合并库这类「自带磁力作品与分类、却没有磁力登记」的库，
  /// 落槽激活后按库内实际分类补登记，演员库分类栏才会显示
  /// 这些分类。登记失败不算导入失败（作品已落槽、已激活）：
  /// 记一条中文警告，打开演员库时还会自动再补一次。
  Future<List<String>> _autoRegisterMagnets(
    String importedPath,
    String sourceName,
  ) async {
    try {
      // 委托搬运后的磁力库存储（2026-11-30 整搬批切片 2B）：
      // 旧 autoRegisterMagnetCategoriesInDbFile 已随火蚁版
      // actress_magnet_library 退役，现口径是开库后调
      // SqfliteMagnetLibraryStore.ensureAutoRegistered。
      // 测试注入了 magnetDbOpener（ffi 直开）时用它开库、
      // 不走 sqflite 缺省路，与旧注入语义一致。
      final opener = _magnetDbOpener;
      final SqfliteMagnetLibraryStore store;
      if (opener != null) {
        store = SqfliteMagnetLibraryStore(await opener(importedPath));
      } else {
        store = await SqfliteMagnetLibraryStore.openPath(importedPath);
      }
      try {
        await store.ensureAutoRegistered(sourceName: sourceName);
      } finally {
        await store.close();
      }
      return const [];
    } catch (_) {
      return const ['磁力分类这次没登记上（不影响看库，打开演员库时会自动补登记）'];
    }
  }

  /// 外置文件导入激活：把外置槽当前文件（MYTV/db/女优库.db 或
  /// 其 SAF 镜像落点）当选中文件走 .db 同一条链（结构校验＋
  /// 拷入 imported 槽＋激活）。外置文件只读不写；
  /// 外置没绑定/文件不在回中文原因。
  Future<ActressDbImportOutcome> importExternalFile({
    required Future<void> Function() closeDatabase,
  }) async {
    final outcome = await _importExternalFile(closeDatabase: closeDatabase);
    _recordOutcome(outcome);
    return outcome;
  }

  Future<ActressDbImportOutcome> _importExternalFile({
    required Future<void> Function() closeDatabase,
  }) async {
    final externalPath = await _source.externalDbPath();
    if (externalPath.isEmpty) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '外置库还没绑定：先授权 MYTV 文件夹或单个数据库文件，再点导入激活',
      );
    }
    final file = File(externalPath);
    if (!file.existsSync() || file.lengthSync() == 0) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '外置库文件不存在或为空（MYTV/db/女优库.db），没法导入',
      );
    }
    final importedPath = await _source.importedDbPath();
    if (importedPath.isEmpty) {
      return const ActressDbImportOutcome(
        ok: false,
        error: '导入落点不可用，请稍后再试',
      );
    }
    return _importDb(
      pickedPath: externalPath,
      importedPath: importedPath,
      closeDatabase: closeDatabase,
    );
  }

  /// .db 先验后换：结构校验（只读开选中文件）→ 拷中转 → 旧
  /// imported 改名留 .bak → 中转改名就位 → 回读版本字段落
  /// 激活记录（留痕）。任一步失败 imported 原样不动（改名
  /// 失败且原文件已挪走时从 .bak 改名恢复）。
  Future<ActressDbImportOutcome> _importDb({
    required String pickedPath,
    required String importedPath,
    required Future<void> Function() closeDatabase,
    String? sourceName,
    void Function(ActressSqlImportProgress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    // 回滚快照：导入前的激活记录（回读验收不过时恢复它，
    // 与 .bak 文件顶回配套，见 _rollbackToPrevious）。
    final priorActivation = await _source.loadActivation();
    final validation = await _dbValidator(pickedPath);
    if (!validation.ok) {
      return ActressDbImportOutcome(
        ok: false,
        error: validation.error ?? '这个数据库不能用，已取消导入',
      );
    }
    // 回读验收基线：换库前先把源文件三项计数数下来（包内
    // 实数），落槽后回读逐项对平。数不出来（计数通道不可
    // 用）基线为空、验收跳过，结构校验已把过关。
    final baseline = await _tryCount(pickedPath);
    final stagingPath = '$importedPath.importing-db';
    final staging = File(stagingPath);
    final live = File(importedPath);
    final bak = File('$importedPath.bak');
    try {
      await live.parent.create(recursive: true);
      if (staging.existsSync()) await staging.delete();
      // 落槽拷贝改流式（导入加固批）：File.copy 没有进度也
      // 没有取消，GB 级库拷起来界面无声卡死、取消不掉。流
      // 式拷贝逐块报进度查取消，半截目标自动删。
      final totalBytes = await File(pickedPath).length();
      await copyFileStreaming(
        File(pickedPath),
        staging,
        onProgressBytes: (copied) {
          onProgress?.call(
            ActressSqlImportProgress(
              phase: '正在复制数据库',
              statements: 0,
              bytesRead: copied,
              totalBytes: totalBytes,
            ),
          );
        },
        isCancelled: isCancelled,
      );
      if (!staging.existsSync() || staging.lengthSync() == 0) {
        return const ActressDbImportOutcome(
          ok: false,
          error: '复制数据库失败，请确认存储空间充足后重试',
        );
      }
    } on StreamCopyCancelled {
      try {
        if (staging.existsSync()) await staging.delete();
      } catch (_) {}
      return const ActressDbImportOutcome(ok: false, error: '导入已取消');
    } catch (e) {
      try {
        if (staging.existsSync()) await staging.delete();
      } catch (_) {}
      return ActressDbImportOutcome(
        ok: false,
        error: '复制数据库失败：${sanitizeImportFailureReason('$e')}',
      );
    }
    // 换库（原子化，2026-11-29 批）：先关主库连接（读库层随
    // 后按新文件重开），旧 imported 改名成 .bak 再让中转改名
    // 就位——不再整份拷贝旧库、更没有旧实现「删 live 再改名」
    // 之间那段 live 缺失的窗口（进程恰在那段被杀，旧库与新
    // 库一起丢）。进程若在两步改名之间被杀，live 缺失但
    // .bak 完好，ActressDbSource.status() 会先恢复再解析。
    try {
      await closeDatabase();
    } catch (_) {}
    final hadLive = live.existsSync();
    try {
      if (hadLive) {
        if (bak.existsSync()) await bak.delete();
        await live.rename(bak.path);
      }
      await staging.rename(importedPath);
    } catch (e) {
      // 换库失败：原文件还在就不动；已被挪走就改名恢复。
      if (!live.existsSync() && hadLive && bak.existsSync()) {
        try {
          await bak.rename(importedPath);
        } catch (_) {}
      }
      try {
        if (staging.existsSync()) await staging.delete();
      } catch (_) {}
      return ActressDbImportOutcome(
        ok: false,
        error: '换库失败：${sanitizeImportFailureReason('$e')}（已恢复原导入库）',
        needsReload: true,
      );
    }
    // 回读新库版本字段落激活记录留痕（回读失败不挡激活，
    // 版本信息留空；版本字段不参与任何判定）。
    var info = const ActressLibraryVersionInfo();
    try {
      info = (await _dbVersionChecker(importedPath)).info;
    } catch (_) {}
    await _source.markActivated(
      origin: 'import',
      libraryVersion: info.libraryVersion,
      formatVersion: info.formatVersion,
      coreVersion: info.coreVersion,
    );
    // 回读验收：基线是同一计数器刚在源文件上实测的，它在
    // 新库上数不出来即新库打不开、判没落稳回滚。
    ActressDbTableCounts? readBack;
    final verifyError = await _verifyReadBack(
      importedPath: importedPath,
      baseline: baseline,
      failWhenActualMissing: true,
      actualOut: (actual) => readBack = actual,
    );
    if (verifyError != null) {
      await _rollbackToPrevious(
        importedPath: importedPath,
        closeDatabase: closeDatabase,
        priorActivation: priorActivation,
      );
      return ActressDbImportOutcome(
        ok: false,
        error: '导入后回读对不上（$verifyError），已恢复原来的数据库，现有数据库没变',
        needsReload: true,
      );
    }
    final regWarnings = await _autoRegisterMagnets(
      importedPath,
      sourceName ?? pickedPath.split('/').last.split('\\').last,
    );
    return ActressDbImportOutcome(
      ok: true,
      videos: readBack?.videos ?? validation.works,
      actresses: _nonNegative(readBack?.actresses, 0),
      playUrls: _nonNegative(readBack?.playUrls, 0),
      warnings: regWarnings,
      needsReload: true,
    );
  }

  /// 收件文件落点（管理页选完文件先拷到这，再走导入）：与
  /// imported 槽同目录（私有目录内），导入完由调用方删。
  Future<File> inboxFileFor(String pickedName) async {
    final importedPath = await _source.importedDbPath();
    final dir = Directory(path.dirname(importedPath));
    await dir.create(recursive: true);
    return File(
      path.join(
        dir.path,
        'inbox_${DateTime.now().microsecondsSinceEpoch}_$pickedName',
      ),
    );
  }
}
