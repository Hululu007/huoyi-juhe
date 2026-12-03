import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_manager.dart';
import 'package:fqapp/services/engine_runtime_status.dart';
import 'package:fqapp/services/mpv_engine.dart';

/// 引擎外置第 1 步：MPV 就绪判定——装/卸两态与各分因下，播放层
/// 拿到的必须是「可加载的绝对路径」或「带八因文案的不可用」，
/// 加载动作只在全闸通过后发生，成功缓存、失败不缓存。
void main() {
  const spec = FanrenEngineSpec(
    kind: 'mpv',
    packageName: 'com.fanren.engine.mpv',
    displayName: 'MPV 播放内核',
  );

  EngineState state({
    EngineNegotiation negotiation = EngineNegotiation.current,
    bool installed = true,
    String versionName = '1.0.0',
    String nativeLibraryDir = '/data/app/com.fanren.engine.mpv/lib/arm64',
    bool recordEnabled = true,
    bool hasRecord = true,
  }) {
    return EngineState(
      spec: spec,
      negotiation: negotiation,
      record: hasRecord
          ? EngineInstallRecord(
              packageName: spec.packageName,
              indexId: 'fanren-mpv',
              pluginVersion: versionName,
              enabled: recordEnabled,
            )
          : null,
      packageInfo: EnginePackageInfo(
        packageName: spec.packageName,
        installed: installed,
        versionName: versionName,
        nativeLibraryDir: nativeLibraryDir,
      ),
    );
  }

  MpvEngine engine({
    required Future<EngineState> Function() stateLoader,
    bool Function(String path)? libraryLoader,
    bool isAndroid = true,
  }) {
    return MpvEngine(
      stateLoader: stateLoader,
      libraryLoader: libraryLoader ?? (_) => true,
      isAndroid: () => isAndroid,
    );
  }

  test('未装 → 不可用（notInstalled），不尝试加载', () async {
    var loadCalls = 0;
    final sut = engine(
      stateLoader: () async => state(
        negotiation: EngineNegotiation.notInstalled,
        installed: false,
      ),
      libraryLoader: (_) {
        loadCalls++;
        return true;
      },
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.notInstalled);
    expect(readiness.status!.message, contains('未安装'));
    expect(loadCalls, 0);
  });

  test('占名外来包 → 不可用（untrusted），不尝试加载', () async {
    var loadCalls = 0;
    final sut = engine(
      stateLoader: () async =>
          state(negotiation: EngineNegotiation.untrustedInstalled),
      libraryLoader: (_) {
        loadCalls++;
        return true;
      },
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.untrusted);
    expect(loadCalls, 0);
  });

  test('用户停用 → 不可用（disabledByUser）', () async {
    final sut = engine(
      stateLoader: () async => state(recordEnabled: false),
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.disabledByUser);
  });

  test('已装版本低于宿主最低要求 → 不可用（versionTooOld）', () async {
    final sut = engine(stateLoader: () async => state(versionName: '0.9.0'));
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.versionTooOld);
  });

  test('已装且协商通过 → 按 nativeLibraryDir 拼路径加载并判就绪', () async {
    String? loadedPath;
    final sut = engine(
      stateLoader: () async => state(),
      libraryLoader: (path) {
        loadedPath = path;
        return true;
      },
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isTrue);
    expect(
      loadedPath,
      '/data/app/com.fanren.engine.mpv/lib/arm64/libmpv.so',
    );
    expect(readiness.libmpvPath, loadedPath);
  });

  test('加载失败 → 不可用（bindFailed）带分因文案', () async {
    final sut = engine(
      stateLoader: () async => state(),
      libraryLoader: (_) => false,
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.bindFailed);
    expect(readiness.status!.message, contains('启动失败'));
  });

  test('库目录读不到 → 不可用（bindFailed），不尝试加载', () async {
    var loadCalls = 0;
    final sut = engine(
      stateLoader: () async => state(nativeLibraryDir: ''),
      libraryLoader: (_) {
        loadCalls++;
        return true;
      },
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.bindFailed);
    expect(loadCalls, 0);
  });

  test('成功结果按会话缓存：对账与加载各只跑一次', () async {
    var stateCalls = 0;
    var loadCalls = 0;
    final sut = engine(
      stateLoader: () async {
        stateCalls++;
        return state();
      },
      libraryLoader: (_) {
        loadCalls++;
        return true;
      },
    );
    await sut.ensureReady();
    await sut.ensureReady();
    expect(stateCalls, 1);
    expect(loadCalls, 1);
  });

  test('失败不缓存：先未装、装上后重新判定即就绪', () async {
    var installed = false;
    final sut = engine(
      stateLoader: () async => installed
          ? state()
          : state(
              negotiation: EngineNegotiation.notInstalled,
              installed: false,
            ),
    );
    expect((await sut.ensureReady()).isReady, isFalse);
    installed = true;
    expect((await sut.ensureReady()).isReady, isTrue);
  });

  test('对账抛错 → 不可用（unknown），不冒异常', () async {
    final sut = engine(
      stateLoader: () async => throw StateError('channel gone'),
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isFalse);
    expect(readiness.status!.reason, EngineUnavailableReason.unknown);
  });

  test('非安卓 → 内置形态就绪，不对账不加载', () async {
    var stateCalls = 0;
    final sut = engine(
      stateLoader: () async {
        stateCalls++;
        return state();
      },
      isAndroid: false,
    );
    final readiness = await sut.ensureReady();
    expect(readiness.isReady, isTrue);
    expect(readiness.libmpvPath, isNull);
    expect(stateCalls, 0);
  });
}
