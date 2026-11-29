import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/net_resilience.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// 回归：全局 ResilientHttpOverrides 安装后的客户端构造（20261129+1
/// 真机首页/短剧整页灰的根因）。
///
/// 旧实现里 ResilientHttpOverrides.createHttpClient 调
/// createResilientHttpClient，后者又经 HttpClient() 工厂构造——工厂
/// 分发回 overrides 本身，无限递归 StackOverflowError。覆写在启动
/// 装配段（main.dart）一装上，全应用任何 HttpClient()/http.Client()
/// 构造必爆：首页/短剧的 provider 构造期摸 ApiClient、网盘账号区构造
/// http.Client()，build 同步抛错被 release 的 ErrorWidget 吞成灰盒；
/// 不构造客户端的页（我的/书架）则正常。此前的 net_resilience 测试
/// 全部先把 HttpOverrides.global 置空再调 createResilientHttpClient，
/// 恰好绕开了这条递归，所以一直没测出来。
///
/// 本文件反过来：先装真实覆写，再构造各类客户端，并验证经覆写拿到
/// 的客户端在 DoH 开时真的挂着容灾连接工厂（功能级、非仅构造级）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  HttpOverrides? savedOverrides;

  setUp(() {
    savedOverrides = HttpOverrides.current;
    SharedPreferences.setMockInitialValues({});
    NetResiliencePreferences.instance.resetForTest();
    DohResolver.resetForTest();
    ResilientConnectionFactory.resetForTest();
    HttpOverrides.global = ResilientHttpOverrides();
  });

  tearDown(() {
    HttpOverrides.global = savedOverrides;
    DohResolver.resetForTest();
    ResilientConnectionFactory.resetForTest();
  });

  test('覆写安装后四类客户端构造都不递归爆栈', () async {
    await NetResiliencePreferences.instance.load();

    // dart:io 原生客户端（图片缓存、DohResolver 自身等都走这条）。
    final raw = HttpClient();
    raw.close(force: true);

    // package:http 客户端（ApiClient 旧远程字段、网盘账号区都走这条）。
    final pkg = http.Client();
    pkg.close();

    // 容灾工厂函数：经 HttpClient() 工厂 → 全局覆写，必须终止。
    final resilient = createResilientHttpClient();
    resilient.close(force: true);

    // 生产首屏链的原爆点：首页 provider 构造期摸 ApiClient.instance，
    // 其默认构造在旧代码里当场构造 http.Client()。默认构造本身现在
    // 不再构造任何 http 客户端，但仍断言它在覆写环境下可安全构造，
    // 防将来再有字段回到构造期建客户端的老路。
    expect(() => ApiClient(), returnsNormally);
  });

  test('覆写给出的客户端在 DoH 开时真走容灾工厂取到内容', () async {
    await NetResiliencePreferences.instance.load();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..write('override-ok')
        ..close();
    });
    // 系统解析注入失败、DoH 桩给回环：只有连接工厂真挂上、真咨询
    // DoH 时才拿得到夹具内容。
    ResilientConnectionFactory.debugSystemLookup = (host) async =>
        throw const SocketException('系统解析失败（模拟）');
    DohResolver.debugQuery = (host) async => [InternetAddress('127.0.0.1')];

    // 不显式设 connectionFactory：客户端完全由全局覆写给出。
    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      Uri.parse('http://blocked.example:${server.port}/'),
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    expect(response.statusCode, 200);
    expect(body, 'override-ok');
  });

  test('覆写给出的客户端在 DoH 关时不挂工厂、拿不到 DoH 桩内容', () async {
    final prefs = NetResiliencePreferences.instance;
    await prefs.load();
    await prefs.setDohEnabled(false);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..write('override-ok')
        ..close();
    });
    ResilientConnectionFactory.debugSystemLookup = (host) async =>
        throw const SocketException('系统解析失败（模拟）');
    DohResolver.debugQuery = (host) async => [InternetAddress('127.0.0.1')];

    final client = HttpClient();
    client.findProxy = (_) => 'DIRECT';
    client.connectionTimeout = const Duration(seconds: 5);
    addTearDown(() => client.close(force: true));
    // 与 net_resilience_test 同款断言口径：不断言必然抛错（本机出口
    // 对任意连接可能假接），只断言得不到 200+夹具正文——DoH 关着时
    // 覆写不挂工厂，原生解析 blocked.example 到不了夹具。
    String outcome;
    try {
      final request = await client
          .getUrl(Uri.parse('http://blocked.example:${server.port}/'))
          .timeout(const Duration(seconds: 10));
      final response = await request.close().timeout(
        const Duration(seconds: 10),
      );
      final body = await response
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 10));
      outcome = '${response.statusCode}:$body';
    } catch (error) {
      outcome = 'error:$error';
    }
    expect(outcome, isNot('200:override-ok'));
  });

  test('覆写委托回 helper 的原事故形状下构造仍终止（守卫建法）', () async {
    await NetResiliencePreferences.instance.load();
    // 原事故的覆写形状：createHttpClient 委托 createResilientHttpClient。
    // helper 旧写法经工厂构造时与这种覆写互相递归；守卫建法
    // （runWithHttpOverrides + 空覆写）在 zone 内建裸客户端，
    // helper 的终止性不再依赖覆写怎么写。
    HttpOverrides.global = _DelegatingHttpOverrides();
    addTearDown(() => HttpOverrides.global = ResilientHttpOverrides());

    final viaHelper = createResilientHttpClient();
    viaHelper.close(force: true);

    // 经工厂构造同样终止：委托一层就落到守卫建出的裸客户端。
    final viaFactory = HttpClient();
    viaFactory.close(force: true);

    final pkg = http.Client();
    pkg.close();
  });

  test('createResilientHttpClient 给出的客户端真走容灾工厂取到内容', () async {
    await NetResiliencePreferences.instance.load();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      request.response
        ..statusCode = 200
        ..write('override-ok')
        ..close();
    });
    ResilientConnectionFactory.debugSystemLookup = (host) async =>
        throw const SocketException('系统解析失败（模拟）');
    DohResolver.debugQuery = (host) async => [InternetAddress('127.0.0.1')];

    final client = createResilientHttpClient();
    client.findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(
      Uri.parse('http://blocked.example:${server.port}/'),
    );
    final response = await request.close();
    final body = await response.transform(utf8.decoder).join();
    expect(response.statusCode, 200);
    expect(body, 'override-ok');
  });
}

/// 原事故形状的覆写：`createHttpClient` 委托 [createResilientHttpClient]。
/// 配合 helper 的守卫建法验证互相委托不再递归。
class _DelegatingHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      createResilientHttpClient(context: context);
}
