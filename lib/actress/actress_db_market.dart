import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import '../services/fxp/plugin_market_store.dart';
import 'actress_db_import.dart';
import 'actress_db_package.dart';
import 'actress_db_source.dart';
import 'import_job_service.dart';

/// 女优库数据库市场一键路（2026-12-03 用户令）：官方瘦身库
/// 打成 data 数据包上架插件仓库，市场点一下 → 后台下载 →
/// sha256 校验 → 流式抽出库文件 → 汇入现行统一导入分发
/// （[UnifiedImportDispatch]，与手动选文件导入同一条链、同
/// 一套校验、同一个导入库槽、同一本激活账），导完女优库即
/// 可用。
///
/// 任务本体走 [ImportJobService] 进程级单例：与手动导入同
/// 一台后台任务机——关窗、切页、退到后台都不中断，完成有
/// 前台服务提示，失败/取消不伤现行库（下载只写临时文件、
/// 校验不过直接删；导入尾段本身是先验后换）。
///
/// 「边下边导」口径说清：二进制库文件下完才能开（半截即
/// 损坏），不做真流式写入；用户体感就是点一下、进度走完、
/// 库已在位。
///
/// 范围硬线（用户 2026-12-03 20:42 划界）：本路只管官方瘦
/// 身库这一条分发，落账只进「导入库」槽；本地挂载的外部库
/// （mounted_library 那套简化库）一字不碰。

/// sha256 流式累加的 Digest 收集口（替代 convert 包的
/// AccumulatorSink，本树 pubspec 未直接依赖 convert）。
class _DigestCollector implements Sink<Digest> {
  final List<Digest> events = <Digest>[];

  @override
  void add(Digest event) => events.add(event);

  @override
  void close() {}
}

/// 下载字节流提供者（测试注入假流；生产走 HTTP 流式下载）。
typedef DbPackageChunkFetcher = Stream<List<int>> Function(Uri uri);

class _DbJobCancelled implements Exception {
  const _DbJobCancelled();
}

/// FXPK 头里一条 data 载荷的定位（绝对偏移 + 长度 + 登记哈希）。
class _DataPayloadRef {
  const _DataPayloadRef({
    required this.offset,
    required this.length,
    required this.sha256,
  });

  final int offset;
  final int length;
  final String sha256;
}

class ActressDbMarketImport {
  ActressDbMarketImport._();

  /// 工作目录名（应用支持目录下）：下载与抽取的临时文件都
  /// 落这里，任务结束清干净，不碰任何正式库文件。
  static const workDirName = 'db_market_import';

  /// 生产下载：HTTP 流式拉取（不整包进内存——80MB 级包走
  /// bodyBytes 会把整包驻留两份）。状态码不对直接中文失败。
  static Stream<List<int>> _httpChunks(Uri uri) async* {
    final client = http.Client();
    try {
      final response = await client.send(http.Request('GET', uri));
      if (response.statusCode != 200) {
        throw FormatException(
          '数据库包下载失败（HTTP ${response.statusCode}），现有数据库没变',
        );
      }
      yield* response.stream;
    } finally {
      client.close();
    }
  }

  /// 发起一次市场下载导入任务。已在跑（任何导入任务）时
  /// [ImportJobService.start] 回 false、状态机不动，调用方
  /// 打开进度窗看现有任务即可。本 future 在任务落终局时才
  /// 完成，界面侧 unawaited 发起、靠状态订阅看进度。
  static Future<bool> start({
    required MarketPluginEntry entry,
    ImportJobService? jobService,
    UnifiedImportDispatch? dispatch,
    DbPackageChunkFetcher? chunkFetcher,
    Future<Directory> Function()? workDirectoryProvider,
  }) {
    final service = jobService ?? ImportJobService.instance;
    final effectiveDispatch =
        dispatch ??
        UnifiedImportDispatch(
          source: ActressDbSource.instance,
          importService: ActressDbImportService(
            source: ActressDbSource.instance,
          ),
        );
    return service.start(
      sourceName: entry.name,
      runner:
          (onProgress, isCancelled) => _run(
            sourceName: entry.name,
            sourceUri: Uri.parse(kPluginMarketIndexUrl).resolve(entry.url),
            expectedSha256: entry.sha256,
            expectedSize: entry.size,
            dispatch: effectiveDispatch,
            chunkFetcher: chunkFetcher ?? _httpChunks,
            workDirectoryProvider:
                workDirectoryProvider ?? getApplicationSupportDirectory,
            onProgress: onProgress,
            isCancelled: isCancelled,
          ),
    );
  }

  /// 在线导入的条目装载（2026-12-04 数据库管理页「在线导
  /// 入」用）：拉仓库索引、按包 id 找数据库包条目，回它
  /// 的版本/大小/下载地址/登记哈希；仓库里没这一条回
  /// null（页面给中文提示）。网络失败抛给调用方接住给提
  /// 示，本地导入不受影响。与市场点装共用同一索引、同一
  /// 条目，不另拉一份。
  static Future<MarketPluginEntry?> loadOnlineEntry({
    Future<List<MarketPluginEntry>> Function()? indexLoader,
  }) async {
    final entries = await (indexLoader ??
        () => PluginMarketStore.instance.load(refresh: true))();
    for (final entry in entries) {
      if (entry.pluginId == ActressDbPackage.packageId) return entry;
    }
    return null;
  }

  /// 本地文件变体（2026-12-04 市场统一重写）：投放夹/本地选
  /// 文件/文件关联三路拿到数据库包文件时，不再走站点包装载器
  /// （那条路只落盘不导入、装完假活），改汇到与市场一键路同
  /// 一台任务机：字节流改读本地文件，其余（抽载荷验哈希 →
  /// 统一导入分发 → 同一激活账）与市场路逐字共用。整包
  /// sha256 本地无索引登记可对，跳过整包校验——载荷段哈希
  /// 在抽取时照验，不降安全口径。
  static Future<bool> startFromLocalFile({
    required File file,
    required String displayName,
    ImportJobService? jobService,
    UnifiedImportDispatch? dispatch,
    Future<Directory> Function()? workDirectoryProvider,
  }) {
    final service = jobService ?? ImportJobService.instance;
    final effectiveDispatch =
        dispatch ??
        UnifiedImportDispatch(
          source: ActressDbSource.instance,
          importService: ActressDbImportService(
            source: ActressDbSource.instance,
          ),
        );
    return service.start(
      sourceName: displayName,
      runner:
          (onProgress, isCancelled) => _run(
            sourceName: displayName,
            sourceUri: Uri.file(file.path),
            expectedSha256: '',
            expectedSize: 0,
            dispatch: effectiveDispatch,
            chunkFetcher: (_) => file.openRead(),
            workDirectoryProvider:
                workDirectoryProvider ?? getApplicationSupportDirectory,
            onProgress: onProgress,
            isCancelled: isCancelled,
          ),
    );
  }

  static Future<ImportJobOutcome> _run({
    required String sourceName,
    required Uri sourceUri,
    required String expectedSha256,
    required int expectedSize,
    required UnifiedImportDispatch dispatch,
    required DbPackageChunkFetcher chunkFetcher,
    required Future<Directory> Function() workDirectoryProvider,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final support = await workDirectoryProvider();
    final workDir = Directory('${support.path}/$workDirName');
    await workDir.create(recursive: true);
    final partFile = File('${workDir.path}/package.part');
    final packageFile = File('${workDir.path}/package.exe');
    final payloadFile = File(
      '${workDir.path}/${ActressDbPackage.payloadFileName}',
    );
    // 上一轮残件先清（进程被杀时 finally 跑不到）：只清本工
    // 作目录，正式库不在这里。
    for (final file in [partFile, packageFile, payloadFile]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
    try {
      // ---- 1) 流式下载（边下边算 sha256，下完即验） ----
      onProgress(
        const ImportJobProgress(
          kind: 'download',
          phaseLabel: '正在下载数据库',
          statements: 0,
          fraction: 0,
        ),
      );
      final total = expectedSize;
      var received = 0;
      final hashAccumulator = _DigestCollector();
      final hashSink = sha256.startChunkedConversion(hashAccumulator);
      final out = await partFile.openWrite();
      try {
        await for (final chunk in chunkFetcher(sourceUri).timeout(
          const Duration(seconds: 120),
        )) {
          if (isCancelled()) throw const _DbJobCancelled();
          out.add(chunk);
          hashSink.add(chunk);
          received += chunk.length;
          onProgress(
            ImportJobProgress(
              kind: 'download',
              phaseLabel: '正在下载数据库',
              statements: received,
              fraction: total > 0
                  ? (received / total * 0.8).clamp(0, 0.8)
                  : 0,
            ),
          );
        }
      } finally {
        await out.close();
      }
      if (isCancelled()) throw const _DbJobCancelled();
      hashSink.close();
      final digest = hashAccumulator.events.single.toString();
      if (total > 0 && received != total) {
        throw const FormatException('数据库包没下完整，现有数据库没变，可以稍后重试');
      }
      if (expectedSha256.isNotEmpty && digest != expectedSha256) {
        throw const FormatException(
          '下载内容校验没通过（和仓库登记对不上），现有数据库没变，可以稍后重试',
        );
      }
      await partFile.rename(packageFile.path);

      // ---- 2) 流式抽出库文件（按 FXPK 头登记偏移分段拷） ----
      onProgress(
        const ImportJobProgress(
          kind: 'download',
          phaseLabel: '正在准备数据库文件',
          statements: 0,
          fraction: 0.82,
        ),
      );
      await _extractPayload(
        packageFile: packageFile,
        payloadFile: payloadFile,
        onProgress: onProgress,
        isCancelled: isCancelled,
      );
      if (isCancelled()) throw const _DbJobCancelled();

      // ---- 3) 汇入现行统一导入分发（同一校验/落盘/激活账） ----
      final outcome = await dispatch.run(
        path: payloadFile.path,
        sourceName: sourceName,
        deleteAfter: true,
        onProgress: (progress) {
          onProgress(
            ImportJobProgress(
              kind: progress.kind,
              phaseLabel: progress.phaseLabel,
              statements: progress.statements,
              fraction: 0.9 + progress.fraction.clamp(0, 1) * 0.1,
            ),
          );
        },
        isCancelled: isCancelled,
      );
      return outcome;
    } on _DbJobCancelled {
      return const ImportJobOutcome(
        ok: false,
        error: '下载已取消，现有数据库没变',
      );
    } on FormatException catch (e) {
      return ImportJobOutcome(ok: false, error: e.message);
    } catch (_) {
      return const ImportJobOutcome(
        ok: false,
        error: '下载或导入失败，现有数据库没变，可以稍后重试',
      );
    } finally {
      // 临时件一律清：半截下载、整包、（分发没删掉时的）载荷。
      for (final file in [partFile, packageFile, payloadFile]) {
        try {
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }
    }
  }

  /// 读 FXPK 头（魔数 + 头长 + 头 JSON）定位 data 载荷，再按
  /// 登记偏移流式拷出并验载荷 sha256。整包不进内存（装载器
  /// 的 parseFxpPackage 是全内存解析，80MB 包不走它）。
  static Future<void> _extractPayload({
    required File packageFile,
    required File payloadFile,
    required void Function(ImportJobProgress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final fileLength = await packageFile.length();
    final raf = await packageFile.open();
    try {
      if (fileLength < 10) {
        throw const FormatException('数据库包文件不完整，现有数据库没变');
      }
      final head = await _readExact(raf, 10);
      if (head[0] != 0x46 || head[1] != 0x58 || head[2] != 0x50 ||
          head[3] != 0x4B) {
        throw const FormatException('下载到的不是数据库包文件，现有数据库没变');
      }
      final headerLength =
          head[6] | (head[7] << 8) | (head[8] << 16) | (head[9] << 24);
      if (headerLength <= 0 || 10 + headerLength > fileLength) {
        throw const FormatException('数据库包文件不完整，现有数据库没变');
      }
      final headerBytes = await _readExact(raf, headerLength);
      final Object? header = jsonDecode(utf8.decode(headerBytes));
      if (header is! Map) {
        throw const FormatException('数据库包清单损坏，现有数据库没变');
      }
      _DataPayloadRef? ref;
      final payloads = header['payloads'];
      if (payloads is List) {
        for (final raw in payloads) {
          if (raw is! Map) continue;
          if ('${raw['type'] ?? ''}' == 'data' &&
              '${raw['name'] ?? ''}' == ActressDbPackage.payloadFileName) {
            ref = _DataPayloadRef(
              offset: (raw['offset'] as num?)?.toInt() ?? -1,
              length: (raw['length'] as num?)?.toInt() ?? -1,
              sha256: '${raw['sha256'] ?? ''}'.toLowerCase(),
            );
            break;
          }
        }
      }
      if (ref == null || ref.offset < 0 || ref.length <= 0 ||
          ref.offset + ref.length > fileLength) {
        throw const FormatException('数据库包里没有数据库文件，现有数据库没变');
      }
      await raf.setPosition(ref.offset);
      final hashAccumulator = _DigestCollector();
      final hashSink = sha256.startChunkedConversion(hashAccumulator);
      final out = await payloadFile.openWrite();
      var copied = 0;
      try {
        var remaining = ref.length;
        while (remaining > 0) {
          if (isCancelled()) throw const _DbJobCancelled();
          final want = remaining > 1048576 ? 1048576 : remaining;
          final chunk = await raf.read(want);
          if (chunk.isEmpty) {
            throw const FormatException('数据库包文件不完整，现有数据库没变');
          }
          out.add(chunk);
          hashSink.add(chunk);
          copied += chunk.length;
          remaining -= chunk.length;
          onProgress(
            ImportJobProgress(
              kind: 'download',
              phaseLabel: '正在准备数据库文件',
              statements: copied,
              fraction: 0.82 + (copied / ref.length) * 0.08,
            ),
          );
        }
      } finally {
        await out.close();
      }
      hashSink.close();
      if (hashAccumulator.events.single.toString() != ref.sha256) {
        throw const FormatException('数据库文件校验没通过，现有数据库没变');
      }
    } finally {
      await raf.close();
    }
  }

  /// RandomAccessFile.read 可能短读，循环读满 [count] 字节。
  static Future<List<int>> _readExact(RandomAccessFile raf, int count) async {
    final buffer = <int>[];
    while (buffer.length < count) {
      final chunk = await raf.read(count - buffer.length);
      if (chunk.isEmpty) break;
      buffer.addAll(chunk);
    }
    return buffer;
  }
}
