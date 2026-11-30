// 切站弹窗右上角导入入口（2026-11-29 用户令，照魔蚁站点列
// 表同位钮）：
// ① 传 onImport 时标题行右上角出现导入钮，点钮先关弹窗再
//    触发回调（调用方走导入分流框——本地多选 / 远程配置，
//    见 site_import_flow_test.dart——导完重开弹窗落区定位）；
// ② 不传 onImport 时无钮（直播/阅读等旧调用点行为不变）；
// ③ 三区全空（用户真机状态）时弹窗照常打开、导入钮可达。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/widgets/site_grid_dialog.dart';

class _Host extends StatelessWidget {
  const _Host({this.onImport, this.entries = const []});

  final Future<void> Function()? onImport;
  final List<SiteGridEntry> entries;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ElevatedButton(
          onPressed: () => showSiteGridDialog(
            context: context,
            sites: entries,
            enablePluginZone: true,
            onImport: onImport,
          ),
          child: const Text('打开切站'),
        ),
      ),
    );
  }
}

void main() {
  testWidgets('传 onImport：右上角导入钮出现，点击关弹窗并触发回调', (
    tester,
  ) async {
    var importCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: _Host(
          onImport: () async => importCalls++,
          entries: const [
            (
              id: 'a',
              name: '甲站',
              zone: SiteGridZone.builtin,
              group: SiteGridGroup.video,
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('打开切站'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
    final button = find.byKey(const ValueKey('site-grid-import'));
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('site-grid-dialog')), findsNothing);
    expect(importCalls, 1);
  });

  testWidgets('不传 onImport：无导入钮', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: _Host(
          entries: [
            (
              id: 'a',
              name: '甲站',
              zone: SiteGridZone.builtin,
              group: SiteGridGroup.video,
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('打开切站'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
    expect(find.byKey(const ValueKey('site-grid-import')), findsNothing);
  });

  testWidgets('三区全空：弹窗照常打开、导入钮可达', (tester) async {
    var importCalls = 0;
    await tester.pumpWidget(
      MaterialApp(home: _Host(onImport: () async => importCalls++)),
    );
    await tester.tap(find.text('打开切站'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('site-grid-dialog')), findsOneWidget);
    // 2026-11-30 改版：内置区空态文案改为「内置区还没有站」
    //（旧 builtinEmptyHint 链已摘除）。
    expect(find.text('内置区还没有站'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('site-grid-import')));
    await tester.pumpAndSettle();
    expect(importCalls, 1);
  });
}
