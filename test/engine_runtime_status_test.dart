import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_manager.dart';
import 'package:fqapp/services/engine_runtime_status.dart';

/// 引擎外置第 0 步：缺失分因文案——每因一条、带落点、带引擎名；
/// 状态映射与协商结果一一对应，用户停用与版本过低优先于可用。
void main() {
  const pythonSpec = FanrenEngineSpec(
    kind: 'python',
    packageName: 'com.fanren.engine.python',
    displayName: 'Python 引擎',
  );

  EngineState state(
    EngineNegotiation negotiation, {
    bool disabledByUser = false,
    String installedVersion = '',
  }) => EngineState(
    spec: pythonSpec,
    negotiation: negotiation,
    record: disabledByUser
        ? const EngineInstallRecord(
            packageName: 'com.fanren.engine.python',
            enabled: false,
          )
        : null,
    packageInfo: installedVersion.isEmpty
        ? null
        : EnginePackageInfo(
            packageName: 'com.fanren.engine.python',
            installed: true,
            versionName: installedVersion,
          ),
  );

  group('message 分因', () {
    test('每种不可用因都有带引擎名与落点的文案', () {
      for (final reason in EngineUnavailableReason.values) {
        final status = EngineRuntimeStatus(
          engineName: 'Python 引擎',
          available: false,
          reason: reason,
        );
        expect(status.message, contains('Python 引擎'), reason: '$reason');
        expect(status.message.length, greaterThan(10), reason: '$reason');
      }
    });

    test('可用时文案为空；detail 追加在括号里', () {
      expect(
        const EngineRuntimeStatus(
          engineName: 'Python 引擎',
          available: true,
        ).message,
        isEmpty,
      );
      const status = EngineRuntimeStatus(
        engineName: 'Python 引擎',
        available: false,
        reason: EngineUnavailableReason.bindFailed,
        detail: '绑定超时',
      );
      expect(status.message, contains('（绑定超时）'));
    });

    test('未装文案指向插件管理的引擎区段', () {
      const status = EngineRuntimeStatus(
        engineName: 'Python 引擎',
        available: false,
        reason: EngineUnavailableReason.notInstalled,
      );
      expect(status.message, contains('插件管理'));
      expect(status.message, contains('引擎插件'));
    });
  });

  group('fromState 映射', () {
    test('协商结果逐项对因', () {
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.notInstalled),
        ).reason,
        EngineUnavailableReason.notInstalled,
      );
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.notOffered),
        ).reason,
        EngineUnavailableReason.notInstalled,
      );
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.hostTooOld),
        ).reason,
        EngineUnavailableReason.hostTooOld,
      );
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.disabledBySystem),
        ).reason,
        EngineUnavailableReason.disabledBySystem,
      );
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.untrustedInstalled),
        ).reason,
        EngineUnavailableReason.untrusted,
      );
    });

    test('current 可用；用户停用优先判 disabledByUser', () {
      expect(
        EngineRuntimeStatus.fromState(
          state(EngineNegotiation.current, installedVersion: '1.0.0'),
        ).available,
        isTrue,
      );
      final disabled = EngineRuntimeStatus.fromState(
        state(
          EngineNegotiation.current,
          disabledByUser: true,
          installedVersion: '1.0.0',
        ),
      );
      expect(disabled.available, isFalse);
      expect(disabled.reason, EngineUnavailableReason.disabledByUser);
    });

    test('已装版本低于宿主要求判 versionTooOld，达标则可用', () {
      final low = EngineRuntimeStatus.fromState(
        state(EngineNegotiation.current, installedVersion: '1.0.0'),
        requiredVersion: '1.2.0',
      );
      expect(low.reason, EngineUnavailableReason.versionTooOld);
      final ok = EngineRuntimeStatus.fromState(
        state(EngineNegotiation.current, installedVersion: '1.2.0+3'),
        requiredVersion: '1.2.0',
      );
      expect(ok.available, isTrue);
    });
  });
}
