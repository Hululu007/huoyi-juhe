// 影视内嵌播放器（FilmInlinePlayer）的完播连播组件测（无缝连播批）：
// 一集播完自动切下一集、父级集号经 onEpisodeChanged 对齐；最后一集
// 播完停在完播态（「已播完」+ 重播钮），点重播 seek 回零再播。
//
// 只写一个用例走完全程：这个控件起播要经 LibraryStore 单例写链，
// 同文件多个用例连续起播在本机有挂死前科（见
// embedded_controls_nine_test.dart 文件头），全程一例最稳。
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
    SharedPreferences.setMockInitialValues({});
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  tearDown(() {
    QualityMemory.clearForTesting();
    PlayerMenuPreferences.resetForTest();
  });

  testWidgets('完播自动连播下一集，末集完播出已播完并可重播', (tester) async {
    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final advancedTo = <int>[];
    final episodes = [
      Chapter(itemId: 'film-1', title: '第1集', volumeName: '剧集'),
      Chapter(itemId: 'film-2', title: '第2集', volumeName: '剧集'),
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
                contentLoader: (itemId, tab) async {
                  loadedItems.add(itemId);
                  return {'video_url': 'https://example.invalid/$itemId.mp4'};
                },
                playerFactory: () {
                  final player = ControlledNativePlayer();
                  players.add(player);
                  return player;
                },
                onFullscreen: () {},
                onEpisodeChanged: advancedTo.add,
              ),
            ),
          ),
        ),
      ),
    );

    // 点中央起播钮起播第 1 集。
    await tester.tap(find.byKey(const ValueKey('film-inline-play')));
    for (var i = 0; i < 50 && players.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players, hasLength(1));
    players.single.emitFirstFrame();
    await tester.pump();

    // 播放中第 2 集地址已被预解析（只解析、不建播放器）。
    for (var i = 0; i < 50 && !loadedItems.contains('film-2'); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(loadedItems, contains('film-2'));
    expect(players, hasLength(1));

    // 第 1 集播完 → 自动切第 2 集起播，父级集号跟着对齐。
    players[0].emitCompleted();
    for (var i = 0; i < 50 && players.length < 2; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players, hasLength(2));
    expect(advancedTo, [1]);
    expect(find.byKey(const ValueKey('film-inline-replay')), findsNothing);

    // 第 2 集（最后一集）播完 → 停完播态：出「已播完」+ 重播钮，
    // 不再建播放器、不回跳第一集。
    players[1].emitFirstFrame();
    players[1].emitCompleted();
    for (
      var i = 0;
      i < 50 &&
          find.byKey(const ValueKey('film-inline-replay')).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const ValueKey('film-inline-replay')), findsOneWidget);
    expect(find.textContaining('已播完'), findsOneWidget);
    expect(players, hasLength(2));

    // 点重播：seek 回零 + 恢复播放，完播态消失。
    await tester.tap(find.byKey(const ValueKey('film-inline-replay')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(players[1].calls, contains('seek:0ms'));
    expect(find.byKey(const ValueKey('film-inline-replay')), findsNothing);
  });
}
