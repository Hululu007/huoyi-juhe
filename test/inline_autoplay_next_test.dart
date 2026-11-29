// 内嵌播放会话的完播推进（无缝连播批）：
// - 播放中就把下一集地址预解析进缓存，完播后自动切下一集起播；
// - 最后一集完播停在完播态，不回跳第一集、不再建播放器；
// - 下一集地址解析失败走会话错误态（中文），不挂死不黑屏；
// - 播放顺序三档按全页播放页同一口径：播完暂停不连播、单集循环
//   回零重播本集。
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/inline_video_playback.dart';
import 'package:fqapp/services/player_menu_preferences.dart';
import 'package:fqapp/services/quality_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/controlled_player.dart';
import 'support/fakes.dart';

MediaItem _series(String id) => MediaItem(
  id: id,
  title: '$id 作品',
  cover: '',
  author: '演员',
  badge: '',
  ep: '全12集',
  kind: 'video',
  seriesId: id,
);

InlineVideoPlayback _session({
  required List<ControlledNativePlayer> players,
  required List<String> loadedItems,
  Set<String> failItems = const {},
}) {
  return InlineVideoPlayback(
    directoryLoader: (id, tab) async => [
      [
        Chapter(itemId: '$id-1', title: '第1集', volumeName: '剧集'),
        Chapter(itemId: '$id-2', title: '第2集', volumeName: '剧集'),
        Chapter(itemId: '$id-3', title: '第3集', volumeName: '剧集'),
      ],
    ],
    contentLoader: (itemId, tab) async {
      loadedItems.add(itemId);
      if (failItems.contains(itemId)) {
        throw const ApiException('获取播放地址失败');
      }
      return {'video_url': 'https://example.invalid/$itemId.mp4'};
    },
    playerFactory: () {
      final player = ControlledNativePlayer();
      players.add(player);
      return player;
    },
    historyStore: MemoryReaderStore(),
  );
}

Future<void> _until(bool Function() condition, {int rounds = 100}) async {
  for (var i = 0; i < rounds; i++) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
  fail('等待条件超时');
}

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

  test('播放中预解析下一集，完播后自动切到下一集起播', () async {
    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final session = _session(players: players, loadedItems: loadedItems);
    addTearDown(session.dispose);

    await session.activate(_series('s'));
    expect(session.activeEpisodeIndex, 0);
    expect(session.playing.value, isTrue);

    // 还没播完，下一集地址已经被预解析（只调解析链、不建播放器）。
    await _until(() => loadedItems.contains('s-2'));
    expect(players, hasLength(1));

    players.single.emitCompleted();
    await _until(() => players.length == 2);
    expect(session.activeEpisodeIndex, 1);
    expect(session.activeVid.value, 's-2');
    // 切集直接用预解析好的地址起播。
    expect(
      players[1].calls,
      contains('create:https://example.invalid/s-2.mp4'),
    );
    expect(session.playing.value, isTrue);
    expect(session.completed.value, isFalse);
    expect(session.error.value, isNull);
  });

  test('最后一集完播停在完播态：不建新播放器、不回跳第一集', () async {
    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final session = _session(players: players, loadedItems: loadedItems);
    addTearDown(session.dispose);

    await session.activate(_series('s'), startEpisodeIndex: 2);
    expect(session.activeEpisodeIndex, 2);
    // 已是最后一集：除激活本身加载 s-3 这一次外，不再有任何
    // 预解析调用（没有下一集可解析）。
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(loadedItems, ['s-3']);

    players.single.emitCompleted();
    await _until(() => session.completed.value);
    expect(session.activeEpisodeIndex, 2);
    expect(session.playing.value, isFalse);
    expect(players, hasLength(1));
    expect(session.error.value, isNull);
  });

  test('下一集解析失败：会话进中文错误态，不挂死', () async {
    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final session = _session(
      players: players,
      loadedItems: loadedItems,
      failItems: {'s-2'},
    );
    addTearDown(session.dispose);

    await session.activate(_series('s'));
    // 预解析失败静默：当前集照常播，不报错。
    await _until(() => loadedItems.contains('s-2'));
    expect(session.error.value, isNull);
    expect(session.playing.value, isTrue);

    players.single.emitCompleted();
    // 切集时按现行链现解析，失败落到会话错误态（宿主面出错误浮层）。
    await _until(() => session.error.value != null);
    expect(session.error.value, contains('播放地址'));
    expect(session.hasPlayer, isFalse);
    expect(session.completed.value, isFalse);
  });

  test('播放顺序=播完暂停：完播不连播、停完播态、也不预解析', () async {
    // 先把全局偏好读一次盘（空存档=默认自动连播），再改档——模拟
    // 用户在全页播放页菜单里存过的选择，冷启动读盘后就是这个值。
    await PlayerMenuPreferences.loadAll();
    PlayerMenuPreferences.playOrder.value = PlayOrderMode.stopAtEnd;

    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final session = _session(players: players, loadedItems: loadedItems);
    addTearDown(session.dispose);

    await session.activate(_series('s'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(loadedItems, isNot(contains('s-2')));

    players.single.emitCompleted();
    await _until(() => session.completed.value);
    expect(session.activeEpisodeIndex, 0);
    expect(players, hasLength(1));
    expect(session.error.value, isNull);
  });

  test('播放顺序=单集循环：完播回零重播本集，下一轮完播还能再循环', () async {
    await PlayerMenuPreferences.loadAll();
    PlayerMenuPreferences.playOrder.value = PlayOrderMode.singleLoop;

    final players = <ControlledNativePlayer>[];
    final loadedItems = <String>[];
    final session = _session(players: players, loadedItems: loadedItems);
    addTearDown(session.dispose);

    await session.activate(_series('s'));
    final player = players.single;

    player.emitCompleted();
    await _until(
      () => player.calls.where((c) => c == 'seek:0ms').length == 1,
    );
    expect(session.activeEpisodeIndex, 0);
    expect(players, hasLength(1));
    expect(session.completed.value, isFalse);
    expect(session.playing.value, isTrue);

    // 完播闩已复位：再播到结尾还能再循环一次。
    player.emitCompleted();
    await _until(
      () => player.calls.where((c) => c == 'seek:0ms').length == 2,
    );
    expect(session.activeEpisodeIndex, 0);
  });
}
