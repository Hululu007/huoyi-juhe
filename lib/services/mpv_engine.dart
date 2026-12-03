import 'dart:ffi';
import 'dart:io';

import 'app_update.dart';
import 'engine_plugin_index.dart';
import 'engine_plugin_manager.dart';
import 'engine_plugin_repo.dart';
import 'engine_runtime_status.dart';

/// MPV 引擎包内的唯一载荷文件名（引擎外置第 1 步：引擎包
/// com.fanren.engine.mpv 只装这一颗 so，FFmpeg/libass 已静态
/// 链入、DT_NEEDED 只剩系统库，跨包加载无依赖次序问题）。
const String mpvEngineLibraryFileName = 'libmpv.so';

/// 本宿主能接受的最低引擎包版本：低于它的已装引擎判
/// versionTooOld（文案走八因）。引擎包与宿主的 media_kit 钉是
/// 配套升版关系——宿主升级 media_kit_libs 时若要求新引擎，
/// 把这个值与引擎包 versionName 一起抬。
const String mpvEngineMinimumVersion = '1.0.0';

/// 跨包加载一颗 .so 的注入点（生产实现走 DynamicLibrary.open，
/// 测试可替换）。回 true 表示已加载进本进程。
typedef MpvLibraryLoader = bool Function(String absolutePath);

bool _defaultLibraryLoader(String absolutePath) {
  try {
    DynamicLibrary.open(absolutePath);
    return true;
  } catch (_) {
    return false;
  }
}

/// MPV 就绪判定结果：ready 时 [libmpvPath] 是外置形态下要交给
/// MediaKit.ensureInitialized 的绝对路径；内置形态（非安卓，
/// media_kit 用自带库）为 null 且同样 ready。unavailable 时
/// [status] 带八因分因文案，调用方据此回退 EXO 并提示。
class MpvEngineReadiness {
  const MpvEngineReadiness._({this.libmpvPath, this.status});

  factory MpvEngineReadiness.bundled() => const MpvEngineReadiness._();

  factory MpvEngineReadiness.external(String libmpvPath) =>
      MpvEngineReadiness._(libmpvPath: libmpvPath);

  factory MpvEngineReadiness.unavailable(EngineRuntimeStatus status) =>
      MpvEngineReadiness._(status: status);

  final String? libmpvPath;
  final EngineRuntimeStatus? status;

  bool get isReady => status == null;
}

/// MPV 引擎就绪服务（引擎外置第 1 步）：把第 0 步的协商状态
/// 翻译成播放层能直接用的判定——安卓上 MPV 已外置，起播前先
/// 对账（装没装/验签/停用/版本），可用才跨包加载 libmpv；
/// 任一环不过回分因状态，播放层回退 EXO，绝不静默黑屏。
///
/// 成功结果按会话缓存（dlopen 进进程的库不会被卸载，重复判定
/// 没有意义）；失败不缓存——用户中途去插件管理装上引擎回来，
/// 下一次判定必须重新对账。非安卓平台不走外置路（桌面/iOS 的
/// media_kit 用自带库），直接判 bundled。
class MpvEngine {
  MpvEngine({
    Future<EngineState> Function()? stateLoader,
    MpvLibraryLoader? libraryLoader,
    bool Function()? isAndroid,
  }) : _stateLoader = stateLoader ?? _defaultStateLoader,
       _libraryLoader = libraryLoader ?? _defaultLibraryLoader,
       _isAndroid = isAndroid ?? (() => Platform.isAndroid);

  /// 生产单例（测试可整体替换）。
  static MpvEngine instance = MpvEngine();

  final Future<EngineState> Function() _stateLoader;
  final MpvLibraryLoader _libraryLoader;
  final bool Function() _isAndroid;

  MpvEngineReadiness? _readyCache;

  /// 默认状态源：第 0 步管理件对账（索引拉不到不挡已装引擎的
  /// 判定，与插件管理区段同口径），只取 MPV 一颗的状态。
  static Future<EngineState> _defaultStateLoader() async {
    final repo = EnginePluginRepo();
    EnginePluginIndex? index;
    try {
      index = await repo.fetchIndex();
    } catch (_) {
      index = null;
    }
    final version = await AppUpdateBridge.instance.currentVersion();
    final hostVersion = '${version.major}.${version.minor}.${version.patch}';
    final states = await EnginePluginManager().refreshStates(
      index: index,
      hostVersion: hostVersion,
      abi: currentEngineAbi(),
    );
    return states.firstWhere(
      (state) => state.spec.packageName == 'com.fanren.engine.mpv',
    );
  }

  /// 就绪判定（见类注释的缓存口径）。
  Future<MpvEngineReadiness> ensureReady() async {
    final cached = _readyCache;
    if (cached != null) return cached;
    final readiness = await _resolve();
    if (readiness.isReady) _readyCache = readiness;
    return readiness;
  }

  Future<MpvEngineReadiness> _resolve() async {
    if (!_isAndroid()) return MpvEngineReadiness.bundled();
    final EngineState state;
    try {
      state = await _stateLoader();
    } catch (_) {
      // 对账本身失败（通道异常等）：按未装处理给可行动的文案，
      // 不让异常冒成黑屏或崩溃。
      return MpvEngineReadiness.unavailable(
        const EngineRuntimeStatus(
          engineName: 'MPV 播放内核',
          available: false,
          reason: EngineUnavailableReason.unknown,
        ),
      );
    }
    final status = EngineRuntimeStatus.fromState(
      state,
      requiredVersion: mpvEngineMinimumVersion,
    );
    if (!status.available) return MpvEngineReadiness.unavailable(status);
    final dir = state.packageInfo?.nativeLibraryDir ?? '';
    if (dir.isEmpty) {
      return MpvEngineReadiness.unavailable(
        EngineRuntimeStatus(
          engineName: status.engineName,
          available: false,
          reason: EngineUnavailableReason.bindFailed,
          detail: '读不到引擎包的库目录',
        ),
      );
    }
    final path = '$dir/$mpvEngineLibraryFileName';
    if (!_libraryLoader(path)) {
      return MpvEngineReadiness.unavailable(
        EngineRuntimeStatus(
          engineName: status.engineName,
          available: false,
          reason: EngineUnavailableReason.bindFailed,
          detail: '引擎库加载失败',
        ),
      );
    }
    return MpvEngineReadiness.external(path);
  }

  /// 测试用：清掉会话缓存。
  void resetCache() => _readyCache = null;
}
