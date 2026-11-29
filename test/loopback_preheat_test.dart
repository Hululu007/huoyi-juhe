import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:fqapp/services/local_media_proxy.dart';
import 'package:fqapp/services/local_proxy_preferences.dart';
import 'package:fqapp/services/loopback_preheat.dart';

void main() {
  final preheat = LoopbackPreheat.instance;

  setUp(() {
    preheat.resetForTest();
    LocalProxyPreferences.instance.enabled.value = true;
  });

  tearDown(() {
    preheat.resetForTest();
    LocalProxyPreferences.instance.enabled.value = true;
  });

  group('回环地址识别', () {
    test('127.0.0.1 / localhost / ::1 算回环', () {
      expect(
        LoopbackPreheat.isLoopbackUrl('http://127.0.0.1:9978/proxy?p=x'),
        isTrue,
      );
      expect(
        LoopbackPreheat.isLoopbackUrl('http://127.0.0.1:9999/r/tok/abc.m3u8'),
        isTrue,
      );
      expect(
        LoopbackPreheat.isLoopbackUrl('http://localhost:8080/live/tok'),
        isTrue,
      );
      expect(LoopbackPreheat.isLoopbackUrl('http://[::1]:9000/a'), isTrue);
      expect(LoopbackPreheat.isLoopbackUrl('https://127.0.0.1:443/a'), isTrue);
    });

    test('公网/局域网/非 http 形态不算回环', () {
      expect(LoopbackPreheat.isLoopbackUrl('https://example.com/a.m3u8'), isFalse);
      expect(
        LoopbackPreheat.isLoopbackUrl('http://192.168.1.5:9978/proxy'),
        isFalse,
      );
      expect(
        LoopbackPreheat.isLoopbackUrl('http://127.0.0.1.evil.com/a'),
        isFalse,
      );
      expect(LoopbackPreheat.isLoopbackUrl('file:///data/movie.mp4'), isFalse);
      expect(LoopbackPreheat.isLoopbackUrl('pics://a&&b'), isFalse);
      expect(LoopbackPreheat.isLoopbackUrl(''), isFalse);
      expect(LoopbackPreheat.isLoopbackUrl('not a url'), isFalse);
    });
  });

  test('公网地址零动作：探活与拉起都不调用', () async {
    var probes = 0;
    var starts = 0;
    preheat.debugProbeOverride = (host, port) async {
      probes++;
      return true;
    };
    preheat.debugStartProxyOverride = () async {
      starts++;
      return true;
    };
    final outcome = await preheat.ensureForUrl('https://cdn.example.com/v.m3u8');
    expect(outcome, LoopbackPreheatOutcome.notLoopback);
    expect(probes, 0);
    expect(starts, 0);
  });

  test('探活一次通：不拉起、判已就绪', () async {
    var starts = 0;
    preheat.debugProbeOverride = (host, port) async => true;
    preheat.debugStartProxyOverride = () async {
      starts++;
      return true;
    };
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.alreadyReady);
    expect(starts, 0);
  });

  test('探活不通 → 拉起 → 复探通：判预热完成（预热后可取流）', () async {
    var probeCalls = 0;
    var starts = 0;
    preheat.debugProbeOverride = (host, port) async {
      probeCalls++;
      return probeCalls >= 2;
    };
    preheat.debugStartProxyOverride = () async {
      starts++;
      return true;
    };
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.warmed);
    expect(starts, 1);
    expect(probeCalls, 2);
    // 预热完紧接着再来一程：防抖窗口内直接判就绪，不再探活。
    final again =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(again, LoopbackPreheatOutcome.alreadyReady);
    expect(probeCalls, 2);
  });

  test('拉起后仍不通：失败放行、不抛错', () async {
    preheat.debugProbeOverride = (host, port) async => false;
    preheat.debugStartProxyOverride = () async => true;
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.stillDown);
  });

  test('拉起失败：失败放行、不抛错', () async {
    preheat.debugProbeOverride = (host, port) async => false;
    preheat.debugStartProxyOverride = () async => false;
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.stillDown);
  });

  test('探活抛异常：吞掉放行、不抛错', () async {
    preheat.debugProbeOverride = (host, port) async {
      throw StateError('boom');
    };
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.stillDown);
  });

  test('本地代理开关关着：不偷偷拉起、判跳过', () async {
    LocalProxyPreferences.instance.enabled.value = false;
    var starts = 0;
    preheat.debugProbeOverride = (host, port) async => false;
    preheat.debugStartProxyOverride = () async {
      starts++;
      return true;
    };
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(outcome, LoopbackPreheatOutcome.skippedDisabled);
    expect(starts, 0);
  });

  test('直播中继域地址探活不通：不拉本地代理、判未就绪放行', () async {
    var starts = 0;
    preheat.debugProbeOverride = (host, port) async => false;
    preheat.debugStartProxyOverride = () async {
      starts++;
      return true;
    };
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:45678/live/deadbeef');
    expect(outcome, LoopbackPreheatOutcome.stillDown);
    expect(starts, 0);
  });

  test('防抖：窗口内不重复探活，窗口过后重新探活', () async {
    var now = DateTime(2026, 11, 30, 1, 0, 0);
    preheat.debugNowOverride = () => now;
    var probes = 0;
    preheat.debugProbeOverride = (host, port) async {
      probes++;
      return true;
    };
    const url = 'http://127.0.0.1:9978/proxy?p=x';
    expect(await preheat.ensureForUrl(url), LoopbackPreheatOutcome.alreadyReady);
    expect(await preheat.ensureForUrl(url), LoopbackPreheatOutcome.alreadyReady);
    expect(probes, 1);
    now = now.add(LoopbackPreheat.debounceWindow + const Duration(seconds: 1));
    expect(await preheat.ensureForUrl(url), LoopbackPreheatOutcome.alreadyReady);
    expect(probes, 2);
  });

  test('并发同 authority：合并成一程探活', () async {
    final gate = Completer<bool>();
    var probes = 0;
    preheat.debugProbeOverride = (host, port) {
      probes++;
      return gate.future;
    };
    const url = 'http://127.0.0.1:9978/proxy?p=x';
    final first = preheat.ensureForUrl(url);
    final second = preheat.ensureForUrl(url);
    gate.complete(true);
    expect(await first, LoopbackPreheatOutcome.alreadyReady);
    expect(await second, LoopbackPreheatOutcome.alreadyReady);
    expect(probes, 1);
  });

  test('真套接字探活：在听的端口判就绪、无服务的端口判未就绪', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final livePort = server.port;
    try {
      final up = await preheat.ensureForUrl('http://127.0.0.1:$livePort/live/tok');
      expect(up, LoopbackPreheatOutcome.alreadyReady);
    } finally {
      await server.close(force: true);
    }
    // 绑一个端口再放掉，得到「确定没人听」的端口号。
    final tmp = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final deadPort = tmp.port;
    await tmp.close(force: true);
    preheat.resetForTest();
    final down =
        await preheat.ensureForUrl('http://127.0.0.1:$deadPort/live/tok');
    expect(down, LoopbackPreheatOutcome.stillDown);
  });

  test('真实本地代理：预热拉起服务、随后可取到探活口', () async {
    await LocalMediaProxy.instance.stop();
    preheat.resetForTest();
    expect(LocalMediaProxy.instance.isRunning, isFalse);
    final outcome =
        await preheat.ensureForUrl('http://127.0.0.1:9978/proxy?p=x');
    expect(
      outcome,
      isIn([
        LoopbackPreheatOutcome.warmed,
        LoopbackPreheatOutcome.alreadyReady,
      ]),
    );
    if (outcome == LoopbackPreheatOutcome.warmed) {
      expect(LocalMediaProxy.instance.isRunning, isTrue);
      // 预热后取流面可用：代理根路径探活口回 local-proxy-ok。
      final res = await http.get(Uri.parse(LocalMediaProxy.instance.baseUrl));
      expect(res.statusCode, 200);
      expect(res.body, contains('local-proxy-ok'));
    }
    await LocalMediaProxy.instance.stop();
  });
}
