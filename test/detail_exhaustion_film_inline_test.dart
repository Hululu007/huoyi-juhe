// 片库内联播放器取流全灭落点（自 detail_exhaustion_landing_test.dart
// 拆出独立成文，2026-11-30 测试侧隔离批）：
//
// 本例与演员页用例同文件连跑必败、单跑必过。定案：演员页用例
// 真起播后，内嵌播放器的进度补报（销毁/生命周期回调）会往
// LibraryStore 单例的 PlayerHistory 写链上挂一笔迟到的 save；
// 这笔写的完成绑定在该用例已被弃置的假时钟区上，永不完成，
// 写链就此被毒死。片库内联播放器起播前先要 await 同一条写链
// 上的历史 load，于是干等到超时——contentLoader 根本没被调用、
// 「重试」钮永不出现。写链是生产侧私有静态 Expando 链，测试
// 侧既清不掉、也无法替已弃置的区继续驱动；12 秒纯真时间等待、
// addTearDown 内再驱动均实证无效。故按文件隔离：独立文件＝
// 独立测试 isolate，静态写链天然干净。用例正文与原文件逐字
// 相同，不放水。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart' hide Episode;
import 'package:fqapp/widgets/series_detail/film_inline_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';

/// 等真异步：真时间轮询 + pump，直到条件成立或轮次耗尽。
Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  int rounds = 40,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('片库内联播放器取流全灭：错误浮层留屏、点重试重新取流', (
    tester,
  ) async {
    var loads = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FilmInlinePlayer(
            seriesId: 'film-exhaust-1',
            title: '全灭样本',
            coverUrl: '',
            episodes: [
              Chapter(itemId: 'ep-1', title: '正片', volumeName: ''),
            ],
            episodeIndex: 0,
            contentLoader: (itemId, tab) async {
              loads++;
              throw Exception('test-no-stream');
            },
            playerFactory: () => ControlledNativePlayer(),
          ),
        ),
      ),
    );
    await tester.pump();
    await _until(
      tester,
      () => find.byKey(const ValueKey('film-inline-play')).evaluate().isNotEmpty,
    );
    await tester.tap(find.byKey(const ValueKey('film-inline-play')));
    await _until(
      tester,
      () =>
          find.byKey(const ValueKey('film-inline-retry')).evaluate().isNotEmpty,
    );
    // 落点钉死：播放器本体还在钉顶区、错误浮层与重试钮在屏上。
    expect(find.byKey(const ValueKey('film-inline-player')), findsOneWidget);
    expect(find.byKey(const ValueKey('film-inline-retry')), findsOneWidget);
    expect(loads, greaterThanOrEqualTo(1));
    final loadsBefore = loads;
    await tester.tap(find.byKey(const ValueKey('film-inline-retry')));
    await _until(tester, () => loads > loadsBefore);
    expect(loads, greaterThan(loadsBefore));
  });
}
