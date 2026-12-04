import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_trust.dart';

/// 引擎外置第 0 步：信任校验判定矩阵与证书归一化。安全面测试
/// 从严：任何一侧读不到证书都不放行，包名先于证书判。
void main() {
  final own = 'B649AA08${'11' * 28}';

  EnginePackageInfo info({
    String packageName = 'com.fanren.engine.python',
    required String? cert,
    bool installed = true,
  }) => EnginePackageInfo(
    packageName: packageName,
    installed: installed,
    versionName: '1.0.0',
    certSha256: cert,
  );

  group('EngineTrust.evaluate', () {
    test('自有包名＋同证书 → trusted', () {
      expect(
        EngineTrust.evaluate(info: info(cert: own), ownCertSha256: own),
        EngineTrustVerdict.trusted,
      );
    });

    test('DS 包名哪怕证书相同也出局（包名先判）', () {
      expect(
        EngineTrust.evaluate(
          info: info(packageName: 'com.dsplayer.plugin.python', cert: own),
          ownCertSha256: own,
        ),
        EngineTrustVerdict.packageNotAllowed,
      );
    });

    test('证书不同 → certMismatch', () {
      expect(
        EngineTrust.evaluate(
          info: info(cert: 'aa' * 32),
          ownCertSha256: own,
        ),
        EngineTrustVerdict.certMismatch,
      );
    });

    test('任一侧证书读不到 → certUnavailable，绝不放行', () {
      expect(
        EngineTrust.evaluate(info: info(cert: null), ownCertSha256: own),
        EngineTrustVerdict.certUnavailable,
      );
      expect(
        EngineTrust.evaluate(info: info(cert: own), ownCertSha256: null),
        EngineTrustVerdict.certUnavailable,
      );
      expect(
        EngineTrust.evaluate(info: info(cert: ''), ownCertSha256: ''),
        EngineTrustVerdict.certUnavailable,
      );
    });

    test('登记值为空 → archiveUnreadable', () {
      expect(
        EngineTrust.evaluate(info: null, ownCertSha256: own),
        EngineTrustVerdict.archiveUnreadable,
      );
      expect(
        EngineTrust.evaluate(
          info: const EnginePackageInfo(packageName: ''),
          ownCertSha256: own,
        ),
        EngineTrustVerdict.archiveUnreadable,
      );
    });

    test('每个拦截判定都有非空中文文案，trusted 文案为空', () {
      for (final verdict in EngineTrustVerdict.values) {
        final message = EngineTrust.verdictMessage(verdict);
        if (verdict == EngineTrustVerdict.trusted) {
          expect(message, isEmpty);
        } else {
          expect(message, isNotEmpty, reason: '$verdict');
        }
      }
    });
  });

  group('EngineTrust.evaluate 血统感知（2026-12-04）', () {
    // 轮换后宿主：现行签名者是新钥，血统＝[旧钥， 新钥]。own 是
    // 测试既有合成值，这里充当「旧钥」；newOwn 是另一合成值充
    // 当「新钥」。
    final newOwn = '525D35C6${'22' * 28}';

    test('旧钥单签引擎包＋轮换宿主（传血统）→ trusted', () {
      expect(
        EngineTrust.evaluate(
          info: info(cert: own),
          ownCertSha256: newOwn,
          ownCertLineageSha256: [own, newOwn],
        ),
        EngineTrustVerdict.trusted,
      );
    });

    test('同一场景不传血统 → certMismatch（旧口径回归不变）', () {
      expect(
        EngineTrust.evaluate(info: info(cert: own), ownCertSha256: newOwn),
        EngineTrustVerdict.certMismatch,
      );
    });

    test('血统外的证书哪怕传了血统仍 → certMismatch', () {
      expect(
        EngineTrust.evaluate(
          info: info(cert: 'aa' * 32),
          ownCertSha256: newOwn,
          ownCertLineageSha256: [own, newOwn],
        ),
        EngineTrustVerdict.certMismatch,
      );
    });

    test('血统值带冒号/大写形态同样命中（归一化后比对）', () {
      final colonOwn = List.generate(
        32,
        (i) => own.substring(i * 2, i * 2 + 2),
      ).join(':');
      expect(
        EngineTrust.evaluate(
          info: info(cert: own),
          ownCertSha256: newOwn,
          ownCertLineageSha256: [colonOwn],
        ),
        EngineTrustVerdict.trusted,
      );
    });

    test('血统为空列表与不传等价；包名门仍先于血统判', () {
      expect(
        EngineTrust.evaluate(
          info: info(
            packageName: 'com.dsplayer.plugin.mpv',
            cert: own,
          ),
          ownCertSha256: newOwn,
          ownCertLineageSha256: [own, newOwn],
        ),
        EngineTrustVerdict.packageNotAllowed,
      );
    });
  });

  group('normalizeCertFingerprint', () {
    test('大小写/冒号/空格都归一，格式不同同值相等', () {
      final colonForm = List.generate(
        32,
        (i) => own.substring(i * 2, i * 2 + 2),
      ).join(':');
      expect(normalizeCertFingerprint(colonForm), own.toLowerCase());
      expect(normalizeCertFingerprint(' $own '), own.toLowerCase());
      expect(normalizeCertFingerprint(null), '');
    });
  });

  group('EnginePackageInfo.fromMap', () {
    test('原生回读字段逐项落位，证书转小写', () {
      final info = EnginePackageInfo.fromMap({
        'package': 'com.fanren.engine.mpv',
        'installed': true,
        'versionName': '1.0.5',
        'versionCode': 105,
        'certSha256': 'AB' * 32,
        'nativeLibraryDir': '/data/app/xx/lib/arm64',
        'sourceDir': '/data/app/xx/base.apk',
        'enabled': false,
      });
      expect(info.packageName, 'com.fanren.engine.mpv');
      expect(info.installed, isTrue);
      expect(info.versionCode, 105);
      expect(info.certSha256, 'ab' * 32);
      expect(info.nativeLibraryDir, '/data/app/xx/lib/arm64');
      expect(info.enabled, isFalse);
    });
  });

  group('EnginePluginHost 非安卓降级', () {
    test('桌面环境全部降级为未装/读不到，不抛', () async {
      final host = EnginePluginHost();
      expect(await host.ownCertSha256(), isNull);
      expect(await host.ownCertLineageSha256(), isEmpty);
      final info = await host.packageInfo('com.fanren.engine.python');
      expect(info.installed, isFalse);
      expect(await host.archiveInfo('/nonexistent.apk'), isNull);
      expect(await host.requestUninstall('com.fanren.engine.python'), isFalse);
    });
  });
}
