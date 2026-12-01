import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/apk_plugin_repo.dart';
import 'package:fqapp/services/apk_plugin_stations.dart';
import 'package:fqapp/widgets/plugin_zone_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 仓库区段三排网格（用户 2026-12-01 18:07 点名）：钉住三列
/// 几何、条目全数渲染成卡、已装卡显「已安装」、未装卡显
/// 版本·大小状态行、长名不溢出。仓库走注入假索引、已装账目
/// 预置在临时支持目录里，不真联网。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const installedId = 'com.fanren.plugin.py.installed1';
  const ids = [
    installedId,
    'com.fanren.plugin.py.a',
    'com.fanren.plugin.py.b',
    'com.fanren.plugin.py.c',
    'com.fanren.plugin.py.long',
    'com.fanren.plugin.py.d',
    'com.fanren.plugin.py.e',
  ];

  late Directory supportDir;
  final stations = ApkPluginStations.instance;

  String indexJson() {
    Map<String, Object?> entry(String id, String name, int sizeKb) => {
      'pluginId': id,
      'name': name,
      'version': '1.0.0',
      'url': 'packages/$id.exe',
      'sha256': 'a' * 64,
      'size': sizeKb * 1024,
      'stations': 1,
      'updatedAt': '2026-12-01',
    };
    return jsonEncode({
      'name': '凡人站点插件仓库',
      'plugins': [
        entry(installedId, '已装站', 15),
        entry(ids[1], '甲站', 16),
        entry(ids[2], '乙站', 17),
        entry(ids[3], '丙站', 18),
        entry(ids[4], '一个非常非常长的站点包名字长到一行肯定放不下', 19),
        entry(ids[5], '丁站', 20),
        entry(ids[6], '戊站', 21),
      ],
    });
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    supportDir = await Directory.systemTemp.createTemp('apk_repo_grid');
    ApkPluginStations.debugSupportDirectoryProvider = () async => supportDir;
    stations.debugResetForTest();
    // 预置一个已装账目：与索引同版本（静默对账不装新版），
    // 卡面应显「已安装」。
    final dir = Directory('${supportDir.path}/apk_plugins/$installedId');
    await dir.create(recursive: true);
    await File('${dir.path}/installed.json').writeAsString(
      jsonEncode({
        'pluginId': installedId,
        'name': '已装站',
        'version': '1.0.0',
        'stations': ['s1'],
        'jarSha256s': <String>[],
        'idjBroughtIn': <String>[],
        'idjPreExisting': <String>[],
        'packageSha256': 'b' * 64,
      }),
    );
  });

  tearDown(() async {
    ApkPluginStations.debugSupportDirectoryProvider = null;
    stations.debugResetForTest();
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
  });

  Future<void> pumpSection(WidgetTester tester) async {
    // 手机竖屏逻辑尺寸 360×800 → 网格三列。
    tester.view.devicePixelRatio = 3.0;
    tester.view.physicalSize = const Size(1080, 2400);
    addTearDown(tester.view.reset);
    final repo = ApkPluginRepo(
      indexFetcher: (uri) async => indexJson(),
      packageFetcher: (uri) async => const [],
    );
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: ApkPluginRepoSection(repo: repo, onChanged: () {}),
            ),
          ),
        ),
      );
      // _load 里有真文件 IO（扫账目目录），在真时间里等它落定。
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets('仓库三排网格：三列、7 条目全成卡、已安装态与版本状态行', (
    tester,
  ) async {
    await pumpSection(tester);
    expect(tester.takeException(), isNull);

    final gridFinder = find.byKey(const ValueKey('apk-repo-grid'));
    expect(gridFinder, findsOneWidget);
    final gridView = tester.widget<GridView>(gridFinder);
    final delegate =
        gridView.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(delegate.crossAxisCount, 3);

    for (final id in ids) {
      expect(
        find.byKey(ValueKey('apk-repo-row-$id')),
        findsOneWidget,
        reason: '条目 $id 应渲染成卡',
      );
    }

    // 几何钉死一行三卡：前三张同顶，第四张落到下一行。
    double topOf(String id) =>
        tester.getTopLeft(find.byKey(ValueKey('apk-repo-row-$id'))).dy;
    expect(topOf(ids[1]), topOf(ids[0]));
    expect(topOf(ids[2]), topOf(ids[0]));
    expect(topOf(ids[3]), greaterThan(topOf(ids[0])));

    // 状态行：已装的显「已安装」，未装的显版本·大小。
    expect(find.text('已安装'), findsOneWidget);
    expect(find.text('v1.0.0 · 16 KB'), findsOneWidget);
  });

  testWidgets('仓库网格：长包名截断不溢出', (tester) async {
    await pumpSection(tester);
    expect(
      find.byKey(const ValueKey('apk-repo-row-com.fanren.plugin.py.long')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
