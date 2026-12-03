import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/builtin_stations.dart';
import 'package:fqapp/services/live_platform.dart';
import 'package:fqapp/services/live_sources.dart';

void main() {
  // 2026-11-30 内置站改版：内置直播源改由 BuiltinStations
  // 读 manifest 组装进 LiveSources.manifestSources。本文件验的是
  // 装载后的完整源表，故先经接缝真装载一次（资产从盘上读、
  // 落盘到临时目录），用完还原。2026-12-03 瘦身步骤 3 后
  // manifest 只剩 3 个平台行，23 个清单源改走直播插件包
  // （组装进 pluginSources，见 apk_plugin_data_live 测试）。
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final supportDir = await Directory.systemTemp.createTemp(
      'live_sources_test_',
    );
    addTearDown(() async {
      BuiltinStations.debugAssetLoader = null;
      BuiltinStations.debugAssetBytesLoader = null;
      BuiltinStations.debugSupportDirectoryProvider = null;
      BuiltinStations.instance.debugResetForTest();
      LiveSources.manifestSources = [];
      if (await supportDir.exists()) {
        await supportDir.delete(recursive: true);
      }
    });
    BuiltinStations.debugAssetLoader =
        (asset) async => File(asset).readAsString();
    BuiltinStations.debugAssetBytesLoader = (asset) async {
      final bytes = await File(asset).readAsBytes();
      return ByteData.sublistView(bytes);
    };
    BuiltinStations.debugSupportDirectoryProvider = () async => supportDir;
    await BuiltinStations.instance.ensureLoaded();
  });

  test('m3u 解析：EXTINF 标题与分组、非 http 行跳过', () {
    const text = '''
#EXTM3U
#EXTINF:-1 group-title="卫视",央视一套
https://example.test/cctv1.m3u8
#EXTINF:-1,地方台
https://example.test/local.m3u8
notaurl
''';
    final channels = parseM3u(text);
    expect(channels.length, 2);
    expect(channels.first.title, '央视一套');
    expect(channels.first.group, '卫视');
    expect(channels.last.title, '地方台');
  });

  test('内置源：平台三源为成人直播，清单源已摘走插件包', () {
    expect(
      LiveSources.builtin.map((source) => source.id),
      ['whos_lib', 'xiuguo', 'maiyoux', 'bnzb', 'bilibili'],
    );
    expect(LiveSources.byId('user_m3u'), isNull);
    expect(LiveSources.byId('xiuguo')!.paginated, false);
    expect(LiveSources.byId('bnzb')!.adult, true);
    expect(LiveSources.byId('bnzb')!.paginated, false);
    // 全新未装态默认源＝第一个平台源，直播区不是死区。
    expect(LiveSources.defaultSource.id, 'xiuguo');
  });

  test('聚合分类解析：失效分类剔除、计数取大', () {
    const body =
        '{"pingtai":[{"address":"cat1","title":"花名1","Number":"0",'
        '"xinimg":""},'
        '{"address":"weishizhibo","title":"卫视","Number":"99"},'
        '{"address":"cat1","title":"花名1","Number":"77"}]}';
    final platforms = parsePingtaiPlatforms(body, 'http://e1');
    expect(platforms.map((p) => p.id), ['cat1']);
    expect(platforms.first.count, 77);
  });

  test('聚合频道解析：央视跳过、rtmp 沉底、重名去重', () {
    const body =
        '{"zhubo":[{"title":"CCTV-1","address":"https://x/cctv.m3u8"},'
        '{"title":"主播A","address":"rtmp://x/a"},'
        '{"title":"主播B","address":"https://x/b.m3u8"},'
        '{"title":"主播B","address":"https://x/b2.m3u8"}]}';
    final source = LiveSources.byId('xiuguo')!;
    final channels = parsePingtaiChannels(
      source,
      const LivePlatform(id: 'cat1', name: '花名1'),
      body,
    );
    expect(channels.map((c) => c.title), ['主播B', '主播A']);
  });

  test('午夜源只含成人源', () {
    expect(
      LiveSources.midnightSources.map((source) => source.id),
      containsAll(['xiuguo', 'maiyoux']),
    );
    expect(
      LiveSources.midnightSources.any((source) => !source.adult),
      false,
    );
  });
}
