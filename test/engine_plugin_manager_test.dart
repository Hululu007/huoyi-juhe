import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 引擎外置第 0 步：版本协商状态机与账目落盘。协商先安全后
/// 版本：占名的外来包（签名不符）必须先于一切状态被拦出来。
void main() {
  final own = 'cd' * 32;

  EnginePluginEntry entry({
    String version = '1.0.0',
    String? pkg = 'com.fanren.engine.python',
    String minApp = '',
    String type = 'apk',
    String category = 'env',
  }) => EnginePluginEntry(
    id: 'fanren-py',
    name: 'Python 引擎（凡人）',
    version: version,
    type: type,
    category: category,
    url: Uri.parse('https://example.com/py.apk'),
    pkg: pkg,
    minApp: minApp,
  );

  EnginePackageInfo pkgInfo({
    bool installed = false,
    String versionName = '',
    String? cert,
    bool enabled = true,
  }) => EnginePackageInfo(
    packageName: 'com.fanren.engine.python',
    installed: installed,
    versionName: versionName,
    certSha256: cert,
    enabled: enabled,
  );

  group('negotiateEngine', () {
    test('未装＋官方条目 → notInstalled；无条目 → notOffered', () {
      expect(
        negotiateEngine(
          entry: entry(),
          installed: pkgInfo(),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.notInstalled,
      );
      expect(
        negotiateEngine(
          entry: null,
          installed: pkgInfo(),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.notOffered,
      );
    });

    test('未装＋非官方条目（DS 包名/无 pkg）→ notOfficial', () {
      expect(
        negotiateEngine(
          entry: entry(pkg: 'com.dsplayer.plugin.python'),
          installed: pkgInfo(),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.notOfficial,
      );
      expect(
        negotiateEngine(
          entry: entry(pkg: null),
          installed: pkgInfo(),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.notOfficial,
      );
    });

    test('未装＋minApp 高于宿主 → hostTooOld', () {
      expect(
        negotiateEngine(
          entry: entry(minApp: '2027.1.1'),
          installed: pkgInfo(),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.hostTooOld,
      );
    });

    test('已装同版 → current；索引更高版 → updateAvailable', () {
      expect(
        negotiateEngine(
          entry: entry(version: '1.0.0'),
          installed: pkgInfo(installed: true, versionName: '1.0.0', cert: own),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.current,
      );
      expect(
        negotiateEngine(
          entry: entry(version: '1.1.0'),
          installed: pkgInfo(installed: true, versionName: '1.0.0', cert: own),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.updateAvailable,
      );
      // 索引版本带 +构建号：归一化后同版，不误判更新（DS 前科）。
      expect(
        negotiateEngine(
          entry: entry(version: '1.0.0+7'),
          installed: pkgInfo(installed: true, versionName: '1.0.0', cert: own),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.current,
      );
    });

    test('已装但签名不符 → untrustedInstalled，先于版本判定', () {
      expect(
        negotiateEngine(
          entry: entry(version: '9.9.9'),
          installed: pkgInfo(
            installed: true,
            versionName: '1.0.0',
            cert: 'ef' * 32,
          ),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.untrustedInstalled,
      );
    });

    test('已装旧钥引擎包＋轮换宿主（传血统）→ 不误判外来包', () {
      // own 在此充当轮换前旧钥；宿主现行签名者已是新钥。若不传
      // 血统，旧钥包会被判 untrustedInstalled（2026-12-04 实报
      // 的同族病：宿主升 +6 后已装引擎包被判不可信）。
      final rotatedOwn = 'ab' * 32;
      expect(
        negotiateEngine(
          entry: entry(),
          installed: pkgInfo(installed: true, versionName: '1.0.0', cert: own),
          ownCertSha256: rotatedOwn,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.untrustedInstalled,
      );
      expect(
        negotiateEngine(
          entry: entry(),
          installed: pkgInfo(installed: true, versionName: '1.0.0', cert: own),
          ownCertSha256: rotatedOwn,
          hostVersion: '2026.12.2',
          ownCertLineageSha256: [own, rotatedOwn],
        ),
        EngineNegotiation.current,
      );
    });

    test('已装但被系统停用 → disabledBySystem', () {
      expect(
        negotiateEngine(
          entry: entry(),
          installed: pkgInfo(
            installed: true,
            versionName: '1.0.0',
            cert: own,
            enabled: false,
          ),
          ownCertSha256: own,
          hostVersion: '2026.12.2',
        ),
        EngineNegotiation.disabledBySystem,
      );
    });
  });

  group('账目落盘', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('记账→读回→停用开关→删账全程', () async {
      final manager = EnginePluginManager();
      expect(await manager.readRecords(), isEmpty);
      await manager.recordInstall(
        packageName: 'com.fanren.engine.python',
        indexId: 'fanren-py',
        pluginVersion: '1.0.0',
      );
      final record = await manager.recordOf('com.fanren.engine.python');
      expect(record, isNotNull);
      expect(record!.indexId, 'fanren-py');
      expect(record.enabled, isTrue);
      await manager.setRecordEnabled('com.fanren.engine.python', false);
      expect(
        (await manager.recordOf('com.fanren.engine.python'))!.enabled,
        isFalse,
      );
      // 覆盖装新版保停用开关（与站点包保 enabled 同口径）。
      await manager.recordInstall(
        packageName: 'com.fanren.engine.python',
        indexId: 'fanren-py',
        pluginVersion: '1.1.0',
      );
      final upgraded = await manager.recordOf('com.fanren.engine.python');
      expect(upgraded!.pluginVersion, '1.1.0');
      expect(upgraded.enabled, isFalse);
      await manager.dropRecord('com.fanren.engine.python');
      expect(await manager.recordOf('com.fanren.engine.python'), isNull);
    });

    test('refreshStates 对账：建账→收口→占名包拦截全程', () async {
      final own = 'cd' * 32;
      final host = _FakeHost({}, own);
      final manager = EnginePluginManager(host: host);
      Future<EngineState> pythonState() async => (await manager
              .refreshStates(index: null, hostVersion: '2026.12.2'))
          .firstWhere((s) => s.spec.kind == 'python');
      // 未装：无账。
      expect((await pythonState()).record, isNull);
      // 装上（同证书）：自动建账、来源 local、状态 current。
      host.infos['com.fanren.engine.python'] = EnginePackageInfo(
        packageName: 'com.fanren.engine.python',
        installed: true,
        versionName: '1.0.0',
        certSha256: own,
      );
      final installed = await pythonState();
      expect(installed.negotiation, EngineNegotiation.current);
      expect(installed.record, isNotNull);
      expect(installed.record!.source, 'local');
      expect(await manager.recordOf('com.fanren.engine.python'), isNotNull);
      // 系统侧卸载：账目自动收口。
      host.infos.clear();
      expect((await pythonState()).record, isNull);
      expect(await manager.recordOf('com.fanren.engine.python'), isNull);
      // 占名外来包（证书不符）：判 untrustedInstalled 且不建账。
      host.infos['com.fanren.engine.python'] = EnginePackageInfo(
        packageName: 'com.fanren.engine.python',
        installed: true,
        versionName: '1.0.0',
        certSha256: 'ef' * 32,
      );
      final rogue = await pythonState();
      expect(rogue.negotiation, EngineNegotiation.untrustedInstalled);
      expect(rogue.record, isNull);
      expect(await manager.recordOf('com.fanren.engine.python'), isNull);
    });

    test('记录 JSON 往返不丢字段', () {
      const record = EngineInstallRecord(
        packageName: 'com.fanren.engine.mpv',
        indexId: 'fanren-mpv',
        pluginVersion: '1.0.5',
        enabled: false,
        source: 'local',
        installedAtMs: 123,
      );
      final back = EngineInstallRecord.fromJson(record.toJson());
      expect(back.packageName, record.packageName);
      expect(back.indexId, record.indexId);
      expect(back.pluginVersion, record.pluginVersion);
      expect(back.enabled, isFalse);
      expect(back.source, 'local');
      expect(back.installedAtMs, 123);
    });
  });
}

/// 假原生通道：按表回包登记值，表可变以模拟装/卸变化。
class _FakeHost extends EnginePluginHost {
  _FakeHost(this.infos, this.cert);

  final Map<String, EnginePackageInfo> infos;
  final String? cert;

  @override
  Future<String?> ownCertSha256() async => cert;

  @override
  Future<EnginePackageInfo> packageInfo(String packageName) async =>
      infos[packageName] ?? EnginePackageInfo(packageName: packageName);
}
