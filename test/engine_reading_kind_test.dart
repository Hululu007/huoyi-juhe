import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/drama_site_play.dart';
import 'package:fqapp/services/nonvideo_play.dart';

void main() {
  test('核心阅读站按品类归类', () {
    expect(engineReadingKindOf('ximalaya'), 'audio');
    expect(engineReadingKindOf('tingyou'), 'audio');
    expect(engineReadingKindOf('69story'), 'novel');
    expect(engineReadingKindOf('kmh001'), 'comic');
  });

  test('不在阅读站表里的站回 null，仍走影视详情', () {
    expect(engineReadingKindOf('no_such_site_id'), isNull);
  });

  test('听书站常见的 m3u8 / 无扩展名直链按扩展名仍是视频，由站点品类定性', () {
    expect(classifyPlayUrl('https://a.example/index.m3u8'), PlayUrlKind.video);
    expect(classifyPlayUrl('https://a.example/stream/12345'), PlayUrlKind.video);
    expect(classifyPlayUrl('https://a.example/1.mp3'), PlayUrlKind.audio);
    expect(classifyPlayUrl('novel://{"content":"x"}'), PlayUrlKind.novel);
    expect(classifyPlayUrl('pics://https://a.example/1.jpg'), PlayUrlKind.pics);
  });
}
