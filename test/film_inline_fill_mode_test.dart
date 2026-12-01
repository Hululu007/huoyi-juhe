// 影视内嵌播放器（FilmInlinePlayer）画面口径单例测：全局落盘开关
// （SP is_fill_screen）为铺满时，本面跟随铺满几何；默认完整显示的
// 路径与改前逐字一致、由既有用例覆盖，故这里只走铺满一例。
//
// 只写一个用例：本控件起播经 LibraryStore 单例写链，同文件多个
// 用例连续起播有挂死前科（见 film_inline_autoplay_test.dart 文件头）。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:fqapp/widgets/series_detail/film_inline_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({'is_fill_screen': true});
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  tearDown(() {
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  testWidgets('落盘为铺满时：竖屏视频在本面 16:9 盒内放大盖满、溢出裁切', (
    tester,
  ) async {
    final players = <ControlledNativePlayer>[];
    final episodes = [
      Chapter(itemId: 'film-1', title: '第1集', volumeName: '剧集'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 800,
              child: FilmInlinePlayer(
                seriesId: 'film',
                title: '测试片',
                coverUrl: '',
                episodes: episodes,
                episodeIndex: 0,
                contentLoader: (itemId, tab) async => {
                  'video_url': 'https://example.invalid/$itemId.mp4',
                },
                playerFactory: () {
                  // 竖屏片源 720×1280（9:16）。
                  final player = ControlledNativePlayer()
                    ..width = 720
                    ..height = 1280;
                  players.add(player);
                  return player;
                },
                onFullscreen: () {},
              ),
            ),
          ),
        ),
      ),
    );
    // 等落盘开关读入（initState 异步读 SP）后再起播。
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(find.byKey(const ValueKey('film-inline-play')));
    for (var i = 0; i < 50 && players.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players, hasLength(1));
    players.single.emitFirstFrame();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));

    // 本面盒子 800×450（16:9）。完整显示（默认档）会把 9:16 画面
    // 收成 253×450 的竖条居中；铺满档按宽放大到 800×1422、上下溢
    // 出被裁——纹理布局高远超盒高即铺满几何生效的实证。
    final texture = find.byKey(const ValueKey('film-inline-texture'));
    expect(texture, findsOneWidget);
    final size = tester.getSize(texture);
    expect(size.width, closeTo(800, 1));
    expect(size.height, greaterThan(1000));
    expect(tester.takeException(), isNull);
  });
}
