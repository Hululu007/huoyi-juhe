import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/pages/video_page.dart';
import 'package:fqapp/services/drama_site_search.dart';
import 'package:fqapp/services/drama_sites.dart';
import 'package:fqapp/services/idj_plugin_store.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:fqapp/widgets/plugin_zone_view.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

/// 无门禁口径（用户 2026-11-30 17:38 令：取消所有门禁）：内容侧
/// 不再有任何按境界/进度设的锁。本文件钉死此前各处过滤路径在
/// 「零进度」下全数放行：①切站弹窗统一表与分区划分（原先内置区
/// 高档站在零进度隐藏）；②VideoPage 用户网格；③全局搜索；
/// ④插件区条目。站源自身的启用开关（用户开关）不在此列、照旧。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  group('切站弹窗：零进度下导入/插件/内置站全数可见', () {
    final userJarTier4 = entry(
      id: 'jar:user_jar:ZakaJavrate',
      name: '用户导入的 jar 站',
      kind: SourceKind.jarImport,
    );
    // 用户自导站行（无内置标记）：canon 是第 3 档的 rouvideo，
    // 分区归导入区、不受门禁（2026-11-30 改版后旧 sqlManaged
    // 行形态已不存在，用户行就是普通登记行）。
    final userLibTier3 = entry(
      id: 'seed_rouvideo',
      name: '用户库里的肉视频站',
      kind: SourceKind.pyImport,
      extra: const {'sqlCanon': 'rouvideo'},
    );
    final pluginRow = entry(
      id: 'idj:com.idj.ext.demo',
      name: '插件站',
      kind: SourceKind.idjPlugin,
    );
    // 包内 manifest 内置行：missav 原先钉在最高档、零进度不可见，
    // 门禁取消后同样默认可见。
    final bundledTier4 = entry(
      id: 'seed_missav',
      name: '🔞MissAV',
      kind: SourceKind.pyImport,
      extra: const {
        'builtin': true,
        'builtinManaged': true,
        'sqlCanon': 'missav',
      },
    );
    final rows = [userJarTier4, userLibTier3, pluginRow, bundledTier4];

    test('四站全在，分区归属不变', () {
      final visibleIds = visibleVideoZoneSites(rows)
          .map((site) => site.id)
          .toSet();
      expect(visibleIds.length, 4);
      expect(visibleIds, contains('seed_missav'));

      final zoned = videoZoneSiteEntries(rows);
      final byId = {for (final e in zoned) e.id: e.zone};
      expect(byId['jar:user_jar:ZakaJavrate'], SiteGridZone.import);
      expect(byId['seed_rouvideo'], SiteGridZone.import);
      expect(byId['idj:com.idj.ext.demo'], SiteGridZone.plugin);
      expect(byId['seed_missav'], SiteGridZone.builtin);
    });
  });

  test('VideoPage 用户网格：零进度全数可见', () {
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
    ]);
    expect(visible.length, 2);
  });

  test('全局搜索：零进度下用户导入与内置打包行都可搜', () {
    final targetIds = globalSearchTargets(
      dramaSiteRows: const <DramaSite>[],
      customEntries: [
        entry(id: 'seed_missav', name: '用户导入的同名站', kind: SourceKind.pyImport),
        // 内置 manifest 行（同名对照）：builtinManaged + builtin。
        entry(
          id: 'seed_aiwu',
          name: '内置爱污站',
          kind: SourceKind.pyImport,
          extra: const {
            'builtin': true,
            'builtinManaged': true,
            'sqlCanon': 'aiwu',
          },
        ),
      ],
      isBuiltinEnabled: (_) => true,
      includeReadingCore: false,
    ).map((t) => t.id).toList();

    expect(targetIds, contains('seed_missav'));
    expect(targetIds, contains('seed_aiwu'));
  });

  test('插件区条目：成人插件默认入列', () {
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
    final entries = pluginZoneEntriesFromInstalled([installed]);
    expect(entries.map((e) => e.id), contains('idj:com.idj.ext.adult'));
  });
}
