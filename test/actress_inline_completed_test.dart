// 演员库内嵌播放器（ActressInlinePlayer）的完播态（无缝连播批）：
// 作品是单片没有下一集——播完要停在明确的完播态（「已播完」+ 重播
// 钮），点重播先 seek 回零再播，不靠播放器对 ended 状态的兜底。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_inline_player.dart';

import 'support/controlled_player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('播完出已播完态，点重播 seek 回零再播', (tester) async {
    final players = <ControlledNativePlayer>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: 800,
              child: ActressInlinePlayer(
                url: 'https://example.invalid/a.mp4',
                title: 'TEST-001',
                playerFactory: () {
                  final player = ControlledNativePlayer();
                  players.add(player);
                  return player;
                },
                onFullscreen: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(players, hasLength(1));
    players.single.emitFirstFrame();
    await tester.pump();
    expect(find.text('已播完'), findsNothing);

    players.single.emitCompleted();
    await tester.pump();
    expect(find.text('已播完'), findsOneWidget);
    expect(find.byKey(const ValueKey('inline-player-replay')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('inline-player-replay')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(players.single.calls, contains('seek:0ms'));
    expect(find.text('已播完'), findsNothing);
  });
}
