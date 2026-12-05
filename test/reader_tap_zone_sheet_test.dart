import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/services/reader_tap_zones.dart';
import 'package:fqapp/widgets/reader/reader_material_localizations.dart';
import 'package:fqapp/widgets/reader/reader_tap_zone_sheet.dart';
import 'package:fqapp/widgets/xp/xp_window_kit.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Future<List<ReaderTapZoneAction>?>> openEditor(
    WidgetTester tester,
    List<ReaderTapZoneAction> initial,
  ) async {
    // The editor dialog plus the action picker bottom sheet are taller than
    // the default 800x600 test surface; give the test a phone-sized viewport.
    tester.view.physicalSize = const Size(1080, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Future<List<ReaderTapZoneAction>?>? result;
    await tester.pumpWidget(
      MaterialApp(
        // 假调用方也要包 mui 本地化：真调用方是更多设置面板内容（已包），
        // mui 的 showDialog/showModalBottomSheet 在打开时就用调用方
        // context 取 mui 本地化；builder 包在 Navigator 之上，面板路由
        // 也能拿到这份本地化，光包 home 不够。
        builder: (context, child) => ReaderMaterialLocalizations(child: child!),
        home: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () {
              result = showReaderTapZoneEditor(
                context: context,
                initialZones: initial,
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return result!;
  }

  testWidgets('tapping a cell and picking an action changes that cell', (
    tester,
  ) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    // Top-left cell shows 上一页; change it to 下一章.
    await tester.tap(find.text('上一页').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一章'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final zones = await pending;
    expect(zones, isNotNull);
    expect(zones![0], ReaderTapZoneAction.nextChapter);
    expect(zones.sublist(1), defaultReaderTapZones.sublist(1));
  });

  testWidgets('one-hand preset turns both side columns into next page', (
    tester,
  ) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('单手模式'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(await pending, oneHandReaderTapZones);
  });

  testWidgets('fullscreen preset turns every cell but the center into next '
      'page', (tester) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('全屏翻页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(await pending, fullscreenReaderTapZones);
  });

  testWidgets('closing without 完成 discards the edits', (tester) async {
    final pending = await openEditor(tester, defaultReaderTapZones);
    await tester.tap(find.text('单手模式'));
    await tester.pumpAndSettle();
    // 内容区不再自带 ✕ 图标钮（与标题栏重复已删）：关窗走
    // XP 标题栏 ✕（真关闭）。
    expect(find.byTooltip('关闭'), findsNothing);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is XpCaptionButton && w.glyph == XpCaptionGlyph.close,
      ),
    );
    await tester.pumpAndSettle();
    expect(await pending, isNull);
  });

  testWidgets('no-menu grid regains a menu zone in the center on 完成', (
    tester,
  ) async {
    final allNext = List<ReaderTapZoneAction>.filled(
      9,
      ReaderTapZoneAction.nextPage,
    );
    final pending = await openEditor(tester, allNext);
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    final zones = await pending;
    expect(zones, isNotNull);
    expect(zones![4], ReaderTapZoneAction.menu);
  });
}
