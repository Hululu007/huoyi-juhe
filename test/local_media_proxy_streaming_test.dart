import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:fqapp/services/local_media_proxy.dart';
import 'package:shared_preferences/shared_preferences.dart';

// 2026-12-02 流式改造的钉子：/r/ 路不再整包缓冲——
// Range 206 透传、超 8MB 体量门不进缓存、流式正文逐字完整。
// 脚手架同 local_media_proxy_test：只给 SharedPreferences 打内存
// 桩，不初始化 TestWidgetsFlutterBinding（它会拦真回环请求）。
void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  /// 按路径供字节的源站：默认带 content-length 并认 Range；
  /// [chunked] 里的路径不设长度、分块写出（响应走 chunked）。
  Future<HttpServer> serveBytes(
    Map<String, List<int>> files, {
    Set<String> chunked = const {},
  }) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final bytes = files[request.uri.path];
      if (bytes == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      request.response.headers.set(
        HttpHeaders.contentTypeHeader,
        'application/octet-stream',
      );
      if (chunked.contains(request.uri.path)) {
        for (var i = 0; i < bytes.length; i += 65536) {
          final end = i + 65536 > bytes.length ? bytes.length : i + 65536;
          request.response.add(bytes.sublist(i, end));
        }
        await request.response.close();
        return;
      }
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) {
        final match = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range);
        if (match != null) {
          final start = int.parse(match.group(1)!);
          var end = match.group(2)!.isEmpty
              ? bytes.length - 1
              : int.parse(match.group(2)!);
          if (end >= bytes.length) end = bytes.length - 1;
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes $start-$end/${bytes.length}',
          );
          request.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
          request.response.add(bytes.sublist(start, end + 1));
          await request.response.close();
          return;
        }
      }
      request.response.headers.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
    });
    addTearDown(() async {
      await server.close(force: true);
      LocalMediaProxy.instance.debugResetForTest();
    });
    return server;
  }

  test('流式直通：Range 206 与 content-range 透传、切片逐字一致', () async {
    final media = List<int>.generate(1000, (i) => i % 256);
    final origin = await serveBytes({'/media.mp4': media});
    final proxy = LocalMediaProxy.instance;
    final proxyUrl = await proxy.register(
      targetUrl: 'http://127.0.0.1:${origin.port}/media.mp4',
      headers: const {},
    );

    // 先打 Range（缓存还空）：走流式路从上游透传 206。
    final ranged = await http.get(
      Uri.parse(proxyUrl),
      headers: {HttpHeaders.rangeHeader: 'bytes=100-199'},
    );
    expect(ranged.statusCode, HttpStatus.partialContent);
    expect(
      ranged.headers[HttpHeaders.contentRangeHeader],
      'bytes 100-199/1000',
    );
    expect(ranged.bodyBytes, media.sublist(100, 200));

    // 整包 GET 正文逐字一致。
    final full = await http.get(Uri.parse(proxyUrl));
    expect(full.statusCode, HttpStatus.ok);
    expect(full.bodyBytes, media);
  });

  test('体量门：超 8MB 直取不进缓存、小体量照常进缓存', () async {
    final small = List<int>.filled(512, 7);
    final big = List<int>.generate(8 * 1024 * 1024 + 4096, (i) => i % 251);
    final origin = await serveBytes({'/small.bin': small, '/big.bin': big});
    final proxy = LocalMediaProxy.instance;

    final smallUrl = await proxy.register(
      targetUrl: 'http://127.0.0.1:${origin.port}/small.bin',
      headers: const {},
    );
    final smallRes = await http.get(Uri.parse(smallUrl));
    expect(smallRes.statusCode, HttpStatus.ok);
    expect(smallRes.bodyBytes, small);
    var stats = proxy.prefetchStatsForTest();
    expect(stats['cachedEntries'], 1);
    expect(stats['cachedBytes'], small.length);

    final bigUrl = await proxy.register(
      targetUrl: 'http://127.0.0.1:${origin.port}/big.bin',
      headers: const {},
    );
    final bigRes = await http.get(Uri.parse(bigUrl));
    expect(bigRes.statusCode, HttpStatus.ok);
    expect(bigRes.bodyBytes.length, big.length);
    expect(bigRes.bodyBytes.first, big.first);
    expect(bigRes.bodyBytes.last, big.last);
    // 大正文只过路不留：缓存条目与字节数都不许涨。
    stats = proxy.prefetchStatsForTest();
    expect(stats['cachedEntries'], 1);
    expect(stats['cachedBytes'], small.length);
  });

  test('无声明长度的大正文：边收边量超门不进缓存、正文完整', () async {
    final chunkedBytes = List<int>.generate(
      9 * 1024 * 1024,
      (i) => (i * 7) % 253,
    );
    final origin = await serveBytes(
      {'/chunked.bin': chunkedBytes},
      chunked: {'/chunked.bin'},
    );
    final proxy = LocalMediaProxy.instance;
    final proxyUrl = await proxy.register(
      targetUrl: 'http://127.0.0.1:${origin.port}/chunked.bin',
      headers: const {},
    );
    final res = await http.get(Uri.parse(proxyUrl));
    expect(res.statusCode, HttpStatus.ok);
    expect(res.bodyBytes.length, chunkedBytes.length);
    expect(res.bodyBytes.first, chunkedBytes.first);
    expect(res.bodyBytes[4 * 1024 * 1024], chunkedBytes[4 * 1024 * 1024]);
    expect(res.bodyBytes.last, chunkedBytes.last);
    final stats = proxy.prefetchStatsForTest();
    expect(stats['cachedEntries'], 0);
    expect(stats['cachedBytes'], 0);
  });
}
