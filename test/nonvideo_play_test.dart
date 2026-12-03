import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/nonvideo_play.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('播放地址分类：小说、图片、音频、视频', () {
    expect(classifyPlayUrl('novel://{"title":"t","content":"c"}'), PlayUrlKind.novel);
    expect(classifyPlayUrl('pics://a.jpg&&b.jpg'), PlayUrlKind.pics);
    expect(classifyPlayUrl('https://x.com/a.mp3'), PlayUrlKind.audio);
    expect(classifyPlayUrl('https://x.com/a.m4a?token=1'), PlayUrlKind.audio);
    expect(classifyPlayUrl('https://x.com/a.m3u8'), PlayUrlKind.video);
    expect(classifyPlayUrl('https://x.com/a.mp4'), PlayUrlKind.video);
  });

  test('小说载荷解析：标题与正文', () {
    final payload = parseNovelPayload('novel://{"title":"第一章","content":"正文"}');
    expect(payload.title, '第一章');
    expect(payload.content, '正文');
    expect(() => parseNovelPayload('novel://not-json'), throwsA(anything));
  });

  test('图片地址解析：按 && 拆分并去空', () {
    expect(
      parsePicsUrls('pics://a.jpg&&b.jpg&&'),
      ['a.jpg', 'b.jpg'],
    );
    expect(parsePicsUrls('pics://'), isEmpty);
  });

  group('声明类型感知分流', () {
    test('听书站回 m3u8/无扩展名直链判听书（旧口径判视频）', () {
      expect(
        classifyPlayForDeclaredKind('https://x.com/book/1.m3u8', 'audio'),
        PlayUrlKind.audio,
      );
      expect(
        classifyPlayForDeclaredKind('https://cdn.x.com/play?id=42', 'audio'),
        PlayUrlKind.audio,
      );
      expect(
        classifyPlayForDeclaredKind('https://x.com/a.mp3', 'audio'),
        PlayUrlKind.audio,
      );
    });

    test('小说站回 http 正文页判小说、漫画站回图片页判漫画', () {
      expect(
        classifyPlayForDeclaredKind('https://x.com/book/1/1.html', 'novel'),
        PlayUrlKind.novel,
      );
      expect(
        classifyPlayForDeclaredKind('https://x.com/comic/1/1.html', 'comic'),
        PlayUrlKind.pics,
      );
    });

    test('显式契约形态恒优先于声明类型', () {
      expect(
        classifyPlayForDeclaredKind('novel://{"content":"c"}', 'audio'),
        PlayUrlKind.novel,
      );
      expect(
        classifyPlayForDeclaredKind('pics://a.jpg', 'novel'),
        PlayUrlKind.pics,
      );
    });

    test('无声明（mixed/视频/未知）与旧口径完全一致', () {
      for (final declared in <String?>[null, 'mixed', 'video', 'music']) {
        expect(
          classifyPlayForDeclaredKind('https://x.com/a.m3u8', declared),
          PlayUrlKind.video,
        );
        expect(
          classifyPlayForDeclaredKind('https://x.com/a.mp3', declared),
          PlayUrlKind.audio,
        );
        expect(
          classifyPlayForDeclaredKind('novel://{"content":"c"}', declared),
          PlayUrlKind.novel,
        );
      }
    });
  });

  group('小说正文归一', () {
    test('JSON 对象取 content 字段', () {
      expect(novelContentFromBody('{"content":"第一章正文"}'), '第一章正文');
      expect(novelContentFromBody('{"text":"另一章"}'), '另一章');
    });

    test('HTML 文档剥标签取文本', () {
      final body =
          '<html><head><style>.a{color:red}</style>'
          '<script>var x=1;</script></head>'
          '<body><div class="c"><p>第一段</p><p>第二段&nbsp;续</p></div>'
          '</body></html>';
      expect(novelContentFromBody(body), '第一段\n第二段 续');
    });

    test('纯文本原样、空正文抛错', () {
      expect(novelContentFromBody('  纯文本正文  '), '纯文本正文');
      expect(() => novelContentFromBody('   '), throwsStateError);
      expect(
        () => novelContentFromBody('<div><script>only()</script></div>'),
        throwsStateError,
      );
    });

    test('novelChapterText：契约形态直解、http 取回归一、404 抛错', () async {
      expect(
        await novelChapterText('novel://{"title":"t","content":"正文"}'),
        '正文',
      );
      final okClient = MockClient((request) async {
        return http.Response.bytes(
          utf8.encode('<div class="c">网页正文</div>'),
          200,
        );
      });
      expect(
        await novelChapterText('https://x.com/1.html', client: okClient),
        '网页正文',
      );
      final failClient = MockClient((request) async {
        return http.Response.bytes(utf8.encode('nope'), 404);
      });
      await expectLater(
        novelChapterText('https://x.com/1.html', client: failClient),
        throwsStateError,
      );
      // 无 scheme 的串按蜘蛛直回正文处理。
      expect(await novelChapterText('直接就是正文'), '直接就是正文');
    });
  });

  group('漫画图片列归一', () {
    test('契约形态与既有解析一致', () {
      expect(picsUrlsForChapter('pics://a.jpg&&b.jpg'), ['a.jpg', 'b.jpg']);
    });

    test('JSON 数组与 && 拼接与单图', () {
      expect(
        picsUrlsForChapter('["https://x.com/1.jpg", "https://x.com/2.jpg"]'),
        ['https://x.com/1.jpg', 'https://x.com/2.jpg'],
      );
      expect(
        picsUrlsForChapter('https://x.com/1.jpg&&https://x.com/2.jpg'),
        ['https://x.com/1.jpg', 'https://x.com/2.jpg'],
      );
      expect(
        picsUrlsForChapter('https://x.com/1.png?t=1'),
        ['https://x.com/1.png?t=1'],
      );
    });

    test('网页地址不猜图、回空表', () {
      expect(picsUrlsForChapter('https://x.com/comic/1/1.html'), isEmpty);
      expect(picsUrlsForChapter('not-a-url'), isEmpty);
    });
  });
}
