// 2026-12-05 whos 直爬取页多通道兜底的回归锁（鸿蒙影视
// 线 hy-crawl-spider-fix 取页 4 例的移植适配）：代取入
// 口一回 502 不再全灭——逐通道回退（代取一→代取二→直
// 连，与 who's.py 蜘蛛同路）、挑战页不算真页、全灭时
// 失败定级与重试日志只许中文短句（无服务名/英文原文/
// 状态码）。
//
// 本文件故意**不装** TestWidgetsFlutterBinding：装了它
// dart:io 的 HttpClient 会被测试框架接管成全 400 假响
// 应、真取页无从验起。取页器用本地 HttpServer 驱动
// （代取入口地址可注入，见 ValidatorWhosFetcher 的
// validatorBase/w3ValidatorBase）。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:fqapp/actress/whos_crawl.dart';

String _realPage() => '<html><body>${'片' * 400}</body></html>';

String _jsonWith(String code) => jsonEncode({
  'source': {'code': code},
});

void main() {
  group('多通道取页', () {
    late HttpServer server;
    late String base;
    late List<String> hits;

    Future<void> startServer(
      void Function(HttpRequest req, void Function(int, String) respond) route,
    ) async {
      hits = <String>[];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://${server.address.host}:${server.port}';
      server.listen((req) {
        hits.add(req.uri.path);
        route(req, (status, body) {
          req.response.statusCode = status;
          req.response.add(utf8.encode(body));
          unawaited(req.response.close());
        });
      });
    }

    ValidatorWhosFetcher fetcher({void Function(String)? log}) =>
        ValidatorWhosFetcher(
          sleep: (_) async {},
          validatorBase: '$base/v1/',
          w3ValidatorBase: '$base/w3/',
        )..onAttemptLog = log;

    tearDown(() async {
      await server.close(force: true);
    });

    test('第一通道回 502 → 第二通道取回真页即成功，通道序对平', () async {
      await startServer((req, respond) {
        if (req.uri.path.startsWith('/v1')) {
          respond(502, '<html>Bad Gateway</html>');
        } else {
          respond(200, _jsonWith(_realPage()));
        }
      });
      final page = await fetcher().call('$base/videos/page-1', minLength: 100);
      expect(page, isNotEmpty);
      expect(page.length, greaterThan(100));
      expect(hits, ['/v1/', '/v1/', '/w3/']);
    });

    test('挑战页不算真页：两代取都给挑战/空页 → 直连真页兜底', () async {
      final challenge = 'Just a moment...${'x' * 300}';
      await startServer((req, respond) {
        final p = req.uri.path;
        if (p.startsWith('/v1')) {
          respond(200, _jsonWith(challenge));
        } else if (p.startsWith('/w3')) {
          respond(200, _jsonWith(''));
        } else {
          respond(200, _realPage());
        }
      });
      final page = await fetcher().call('$base/videos/page-2', minLength: 100);
      expect(page, isNotEmpty);
      expect(page, isNot(contains('Just a moment')));
      expect(hits.length, 5);
      expect(hits.last, '/videos/page-2');
    });

    test('全通道全灭：回空串、失败原因是中文短句、重试日志无服务名/英文原文', () async {
      await startServer((req, respond) => respond(502, 'bad gateway'));
      final logs = <String>[];
      final f = fetcher(log: logs.add);
      // 直连目标指向没人听的端口（连接被拒＝网络类失败）：
      // 与代取 502 并存时，定级须报「通道不可用」而非误报没网。
      final page = await f.call('http://127.0.0.1:1/page-3', minLength: 100);
      expect(page, isEmpty);
      expect(f.lastFailure?.kind, WhosFetchFailureKind.badStatus);
      expect(f.lastFailure?.detail, '取页通道暂时不可用');
      expect(logs.length, 5);
      for (final line in logs) {
        expect(line, isNot(contains('validator')), reason: line);
        expect(line, isNot(contains('HTTP')), reason: line);
        expect(line, isNot(contains('Exception')), reason: line);
        expect(line, isNot(contains('502')), reason: line);
      }
    });

    test('第一通道第一试就取到真页：只发一次请求', () async {
      await startServer((req, respond) {
        respond(200, _jsonWith(_realPage()));
      });
      final page = await fetcher().call('$base/videos', minLength: 100);
      expect(page, isNotEmpty);
      expect(hits, ['/v1/']);
    });
  });
}
