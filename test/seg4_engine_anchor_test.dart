import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_manager.dart';
import 'package:fqapp/services/engine_plugin_trust.dart';

/// 段4 R11 验收锚点：已上架的 fanren-mpv 1.0.1（双签带血统）在
/// 新底信任链上的判定。证书值全部是真包实测（apksigner 对
/// fanren-mpv 1.0.1 / 1.0.0 与宿主 +6 包实读，2026-12-04）：
/// - 宿主现行签名者（API 33+）＝新钥 525d35c6…58b3b；
/// - 宿主血统全量＝[旧钥 b649aa08…4219, 新钥 525d35c6…58b3b]；
/// - 引擎包 1.0.1 的现行签名者＝新钥（与宿主同值）；
/// - 引擎包 1.0.0 的签名者＝旧钥（轮换前出厂、仅 v2 单签）；
/// - DS mpv 1.0.5 的签名者＝调试证 342f445d…7b7f3（异钥）。
void main() {
  const oldCert =
      'b649aa086946a4ba56b969d04d7017039081f6a119d656d7bd54ed2ce2b74219';
  const newCert =
      '525d35c64cd4f6ad561b33e534ce448210678e6bd115894b6dc745e48ec58b3b';
  const dsDebugCert =
      '342f445d72d45c2b00796a6a4f2ca77eb42297495121c6bf44b61f8228f7b7f3';
  const hostLineage = [oldCert, newCert];

  EnginePackageInfo archive({
    required String pkg,
    required String version,
    required String cert,
  }) => EnginePackageInfo(
    packageName: pkg,
    versionName: version,
    certSha256: cert,
  );

  group('fanren-mpv 1.0.1 点装验通（锚点）', () {
    test('1.0.1 现行签名者与宿主同值 → trusted', () {
      final verdict = EngineTrust.evaluate(
        info: archive(
          pkg: 'com.fanren.engine.mpv',
          version: '1.0.1',
          cert: newCert,
        ),
        ownCertSha256: newCert,
        ownCertLineageSha256: hostLineage,
      );
      expect(verdict, EngineTrustVerdict.trusted);
    });

    test('1.0.0 旧钥单签靠血统放行；不传血统必拒（+6 事故回归哨）', () {
      final info = archive(
        pkg: 'com.fanren.engine.mpv',
        version: '1.0.0',
        cert: oldCert,
      );
      expect(
        EngineTrust.evaluate(
          info: info,
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
        ),
        EngineTrustVerdict.trusted,
      );
      expect(
        EngineTrust.evaluate(info: info, ownCertSha256: newCert),
        EngineTrustVerdict.certMismatch,
      );
    });

    test('血统外证书（DS 调试证冒充凡人包名）→ certMismatch', () {
      expect(
        EngineTrust.evaluate(
          info: archive(
            pkg: 'com.fanren.engine.mpv',
            version: '9.9.9',
            cert: dsDebugCert,
          ),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
        ),
        EngineTrustVerdict.certMismatch,
      );
    });

    test('DS 包名在登记表外 → packageNotAllowed（证书再对也不看）', () {
      expect(
        EngineTrust.evaluate(
          info: archive(
            pkg: 'com.dsplayer.plugin.mpv',
            version: '1.0.5',
            cert: dsDebugCert,
          ),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
        ),
        EngineTrustVerdict.packageNotAllowed,
      );
    });
  });

  group('MPV 引擎就绪判定（协商层）', () {
    EnginePluginEntry entry(String version) => EnginePluginEntry(
      id: 'fanren-mpv',
      name: 'MPV 播放内核',
      version: version,
      type: 'apk',
      category: 'env',
      url: Uri.parse('https://example.com/fanren-mpv.apk'),
      pkg: 'com.fanren.engine.mpv',
      platforms: const ['android'],
      abis: const ['arm64-v8a'],
    );

    EnginePackageInfo installed(String version, String cert) =>
        EnginePackageInfo(
          packageName: 'com.fanren.engine.mpv',
          installed: true,
          versionName: version,
          certSha256: cert,
        );

    test('已装 1.0.1 且索引同版 → current（就绪）', () {
      expect(
        negotiateEngine(
          entry: entry('1.0.1'),
          installed: installed('1.0.1', newCert),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
          hostVersion: '2026.12.4',
          abi: 'arm64-v8a',
        ),
        EngineNegotiation.current,
      );
    });

    test('已装 1.0.0（旧钥）＋索引 1.0.1 → updateAvailable，不误判外来包', () {
      expect(
        negotiateEngine(
          entry: entry('1.0.1'),
          installed: installed('1.0.0', oldCert),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
          hostVersion: '2026.12.4',
          abi: 'arm64-v8a',
        ),
        EngineNegotiation.updateAvailable,
      );
    });

    test('已装异签占名包 → untrustedInstalled（必须拦下停用）', () {
      expect(
        negotiateEngine(
          entry: entry('1.0.1'),
          installed: installed('1.0.1', dsDebugCert),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
          hostVersion: '2026.12.4',
          abi: 'arm64-v8a',
        ),
        EngineNegotiation.untrustedInstalled,
      );
    });

    test('未装＋索引有 1.0.1 → notInstalled（可点装）', () {
      expect(
        negotiateEngine(
          entry: entry('1.0.1'),
          installed: const EnginePackageInfo(
            packageName: 'com.fanren.engine.mpv',
          ),
          ownCertSha256: newCert,
          ownCertLineageSha256: hostLineage,
          hostVersion: '2026.12.4',
          abi: 'arm64-v8a',
        ),
        EngineNegotiation.notInstalled,
      );
    });
  });
}
