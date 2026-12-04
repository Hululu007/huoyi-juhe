import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/cultivation.dart';
import 'package:fqapp/services/drama_site_search.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/plugin_zone_view.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 境界分档锁的适用范围（用户 2026-11-29 19:49 令）：**只有内置区**
/// 受境界控制；导入区、插件区的站在最低境界（xp=0、门禁开启）下
/// 必须全数可见。本文件逐条钉死此前漏出内置区的过滤路径：
/// ①切站弹窗统一表（visibleVideoZoneSites / videoZoneSiteEntries）
/// 曾对整表过 visibleSiteIds——用户导入站、用户自导站点库行只要
/// id 归一化撞上分档表就被拦；②VideoPage 用户网格
/// （visibleVideoPagePlayableSites）同样按档位拦用户自导站；
/// ③全局搜索对非内置侧登记条目同样按档位拦；④插件区另挂过一道
/// 跟第 1 档走的成人闸（已装网格、市场、我的页插件管理三处）。
/// 同时钉住内置侧不放松：打包站点库的第 4 档站在 xp=0 仍不可见。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // 门禁开启态下断言（关掉时全放行、测不出范围）。
    cultivationAdultTierGateDisabledForTesting = false;
  });

  tearDown(() {
    cultivationAdultTierGateDisabledForTesting = false;
  });

  SourceEntry entry({
    required String id,
    required String name,
    required SourceKind kind,
    Map<String, Object?> extra = const {},
  }) {
    return SourceEntry(
      id: id,
      name: name,
      kind: kind,
      address: '$id.addr',
      detail: '',
      extra: extra,
    );
  }

  group('切站弹窗：导入/插件站不受境界控制，内置站仍分档', () {
    // 用户导入的 jar 站，类名归一化后撞第 4 档末尾钉位 javrate。
    final userJarTier4 = entry(
      id: 'jar:user_jar:ZakaJavrate',
      name: '用户导入的 jar 站',
      kind: SourceKind.jarImport,
    );
    // 用户自导站点库行（sqlManaged、无 bundled）：canon 是第 3 档
    // 的 rouvideo，分区归导入区。
    final userLibTier3 = entry(
      id: 'seed_rouvideo',
      name: '用户库里的肉视频站',
      kind: SourceKind.pyImport,
      extra: const {'sqlManaged': true, 'sqlCanon': 'rouvideo'},
    );
    // 插件站行（统一表里 kind=idjPlugin 的行由插件同步产生）。
    final pluginRow = entry(
      id: 'idj:com.idj.ext.demo',
      name: '插件站',
      kind: SourceKind.idjPlugin,
    );
    // 包内打包站点库行：missav 钉第 4 档——内置区分档的对照组。
    final bundledTier4 = entry(
      id: 'seed_missav',
      name: '🔞MissAV',
      kind: SourceKind.pyImport,
      extra: const {
        'sqlManaged': true,
        'sqlCanon': 'missav',
        'bundled': true,
      },
    );
    final rows = [userJarTier4, userLibTier3, pluginRow, bundledTier4];

    test('xp=0：导入区/插件区全数可见，打包内置第 4 档仍隐藏', () {
      final visibleIds = visibleVideoZoneSites(rows, 0)
          .map((site) => site.id)
          .toSet();
      expect(visibleIds, contains('jar:user_jar:ZakaJavrate'));
      expect(visibleIds, contains('seed_rouvideo'));
      expect(visibleIds, contains('idj:com.idj.ext.demo'));
      expect(visibleIds, isNot(contains('seed_missav')));

      final zoned = videoZoneSiteEntries(rows, 0);
      final byId = {for (final e in zoned) e.id: e.zone};
      expect(byId['jar:user_jar:ZakaJavrate'], SiteGridZone.import);
      expect(byId['seed_rouvideo'], SiteGridZone.import);
      expect(byId['idj:com.idj.ext.demo'], SiteGridZone.plugin);
      expect(byId.containsKey('seed_missav'), isFalse);
    });

    test('xp=15000：打包内置第 4 档解开，四站全在', () {
      final visibleIds = visibleVideoZoneSites(rows, 15000)
          .map((site) => site.id)
          .toSet();
      expect(visibleIds.length, 4);
    });
  });

  test('VideoPage 用户网格：撞分档表的用户自导站 xp=0 也全数可见', () {
    final visible = visibleVideoPagePlayableSites([
      entry(
        id: 'jar:user_jar:ZakaJavrate',
        name: '用户导入的 jar 站',
        kind: SourceKind.jarImport,
      ),
      entry(
        id: 'jar:user_jar:ZakaMjv011',
        name: '用户导入的 jar 站 2',
        kind: SourceKind.jarImport,
      ),
    ], 0);
    expect(visible.length, 2);
  });

  test('全局搜索：用户导入条目撞分档表也可搜，内置打包行仍按档拦', () {
    List<String> targetIdsAt(int xp) => globalSearchTargets(
      dramaSiteRows: const <DramaSite>[],
      customEntries: [
        // 用户 py 导入，id 直接用分档第 4 档的种子形态也不许拦。
        entry(id: 'seed_missav', name: '用户导入的同名站', kind: SourceKind.pyImport),
        // 内置打包行（同名对照）：sqlManaged + bundled。
        entry(
          id: 'seed_aiwu',
          name: '打包库爱污站',
          kind: SourceKind.pyImport,
          extra: const {
            'sqlManaged': true,
            'sqlCanon': 'aiwu',
            'bundled': true,
          },
        ),
      ],
      isBuiltinEnabled: (_) => true,
      xp: xp,
      includeReadingCore: false,
    ).map((t) => t.id).toList();

    expect(targetIdsAt(0), contains('seed_missav'));
    expect(targetIdsAt(0), isNot(contains('seed_aiwu')));
    expect(targetIdsAt(15000), contains('seed_aiwu'));
  });

  test('插件区条目：成人插件 xp=0 也入列', () {
    final manifest = IdjPluginManifest.fromJson({
      'schema': 1,
      'id': 'com.idj.ext.adult',
      'name': '成人插件',
      'version': '1.0.0',
      'entry': 'main.js',
      'type': 'video',
      'adult': true,
      'capabilities': ['home', 'category', 'detail', 'play'],
      'permissions': {
        'http': ['example.com'],
        'media': ['example.com'],
        'cloudflare': false,
        'storage': false,
        'login': false,
      },
    });
    final installed = IdjInstalledPlugin(
      entry: IdjPluginIndexEntry(
        pluginId: 'com.idj.ext.adult',
        name: '成人插件',
        version: '1.0.0',
        type: 'video',
        adult: true,
        enabled: true,
        origin: 'import',
        fileHash: '',
        siteKey: 'idj:com.idj.ext.adult',
        installedAt: 0,
      ),
      manifest: manifest,
      damaged: false,
    );
    final entries = pluginZoneEntriesFromInstalled([installed], 0);
    expect(entries.map((e) => e.id), contains('idj:com.idj.ext.adult'));
  });
}
