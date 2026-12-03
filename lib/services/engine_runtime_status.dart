import 'engine_plugin_index.dart';
import 'engine_plugin_manager.dart';

/// 引擎不可用分因（引擎外置第 0 步）：与 PyRuntimeStatus 的
/// notReadyMessage 同口径扩写——引擎缺失是功能级降级，文案必须
/// 分因说清「缺什么、去哪补」，不给一句笼统的「不可用」。
/// 第 0 步先立模型与文案；绑定失败（bindFailed）是第 3 步引擎
/// 真跨进程后才产得出的因，本步只登记口径、不产出。
enum EngineUnavailableReason {
  /// 引擎包没装。
  notInstalled,

  /// 引擎装了但版本低于宿主要求的最低版本。
  versionTooOld,

  /// 宿主版本低于引擎包 minApp。
  hostTooOld,

  /// 引擎进程绑定/启动失败（第 3 步起产出）。
  bindFailed,

  /// 被用户在插件管理里停用。
  disabledByUser,

  /// 被系统停用（应用信息 enabled=false）。
  disabledBySystem,

  /// 占着凡人引擎包名但签名不符：外来包，拒绝使用。
  untrusted,

  /// 未归类。
  unknown,
}

class EngineRuntimeStatus {
  const EngineRuntimeStatus({
    required this.engineName,
    required this.available,
    this.reason,
    this.detail = '',
  });

  /// 引擎显示名（如「Python 引擎」）。
  final String engineName;
  final bool available;
  final EngineUnavailableReason? reason;
  final String detail;

  /// 不可用文案（可用时为空串）。每条都带「去哪补」的落点，
  /// 与插件管理面的「引擎插件」区段同名同路。
  String get message {
    if (available) return '';
    final base = switch (reason) {
      EngineUnavailableReason.notInstalled =>
        '「$engineName」未安装：该功能由独立引擎插件提供，'
            '请到「我的 → 插件管理 → 引擎插件」装上后再打开。',
      EngineUnavailableReason.versionTooOld =>
        '「$engineName」版本过低：请到「我的 → 插件管理 → 引擎插件」'
            '装新版后再打开。',
      EngineUnavailableReason.hostTooOld =>
        '当前应用版本过低，还带不动「$engineName」：请先更新应用，'
            '再回来安装引擎。',
      EngineUnavailableReason.bindFailed =>
        '「$engineName」启动失败：引擎进程没能连上。可以先到'
            '「我的 → 插件管理 → 引擎插件」确认它处于启用状态，'
            '仍不行就重装一次引擎。',
      EngineUnavailableReason.disabledByUser =>
        '「$engineName」已被停用：到「我的 → 插件管理 → 引擎插件」'
            '重新启用后再打开。',
      EngineUnavailableReason.disabledBySystem =>
        '「$engineName」被系统停用了：到系统设置的应用信息里启用它，'
            '或重装一次。',
      EngineUnavailableReason.untrusted =>
        '「$engineName」签名与本应用不一致，不是凡人官方引擎，'
            '已拒绝使用：请到系统设置里卸载它，只装插件管理里'
            '提供的引擎包。',
      _ => '「$engineName」暂不可用。',
    };
    return detail.isEmpty ? base : '$base（$detail）';
  }

  /// 从管理面对账状态映射（第 0 步能产出的全部分因）。
  /// [requiredVersion] 是宿主对引擎的最低版本要求（第 3 步契约
  /// 定版后传入）：已装版本低于它时优先判 versionTooOld。
  factory EngineRuntimeStatus.fromState(
    EngineState state, {
    String? requiredVersion,
  }) {
    final name = state.spec.displayName;
    EngineRuntimeStatus unavailable(EngineUnavailableReason reason) =>
        EngineRuntimeStatus(engineName: name, available: false, reason: reason);
    switch (state.negotiation) {
      case EngineNegotiation.untrustedInstalled:
        return unavailable(EngineUnavailableReason.untrusted);
      case EngineNegotiation.disabledBySystem:
        return unavailable(EngineUnavailableReason.disabledBySystem);
      case EngineNegotiation.hostTooOld:
        return unavailable(EngineUnavailableReason.hostTooOld);
      case EngineNegotiation.notInstalled:
      case EngineNegotiation.notOffered:
      case EngineNegotiation.notOfficial:
      case EngineNegotiation.unavailableHere:
        return unavailable(EngineUnavailableReason.notInstalled);
      case EngineNegotiation.current:
      case EngineNegotiation.updateAvailable:
        if (state.disabledByUser) {
          return unavailable(EngineUnavailableReason.disabledByUser);
        }
        if (requiredVersion != null &&
            state.packageInfo != null &&
            _versionBelow(state.packageInfo!.versionName, requiredVersion)) {
          return unavailable(EngineUnavailableReason.versionTooOld);
        }
        return EngineRuntimeStatus(engineName: name, available: true);
    }
  }

  static bool _versionBelow(String installed, String required) =>
      compareEngineVersions(installed, required) < 0;
}
