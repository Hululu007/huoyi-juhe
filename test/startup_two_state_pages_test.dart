import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/channel_tab.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/pages/drama_page.dart';
import 'package:fqapp/pages/home_page.dart';
import 'package:fqapp/pages/home_provider.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/digg_store.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/net_resilience.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/swipe_guide_store.dart';

import 'support/controlled_player.dart';

/// 两态启动验收（20261129+1 空白页修复批）：降级态与非降级态下，
/// 首页与短剧页的内容必须正常出、不许整页灰。
///
/// 真机事故的完整环境在这里复齐三件（此前没有任何一个测试同时
/// 具备）：①安全存储读不到密钥 → 两库真降级（用户那台设备的日常
/// 路径）；②启动装配段装上的真实全局 ResilientHttpOverrides
/// （旧实现下任何 HttpClient 构造递归爆栈、build 同步抛错被吞成
/// 灰盒）；③页面按生产方式构建（provider 构造 + 首屏加载）。
/// 数据经各页既有的 loader 注入缝喂入（测试环境没有 Rust 核心），
/// 断言落在页面层：无 ErrorWidget、无未捕获异常、内容真的渲染。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final secureBacking = <String, String>{};
  var secureDown = false;

  late Directory directory;
  HttpOverrides? savedOverrides;

  MediaItem item(String label, {String kind = 'video'}) => MediaItem(
    id: label,
    title: '$label 作品',
    cover: '',
    author: '演员',
    badge: '',
    ep: '',
    kind: kind,
  );

  HomeNotifier notifier({int initialTabIndex = 0}) => HomeNotifier(
    initialTabIndex: initialTabIndex,
    homepageLoader:
        ({int tabType = 2, int offset = 0, String? sessionId}) async {
          // kind 必须与页签对位（tabType 2=小说→book、8=短剧→video），
          // 否则 feed 按 kind 过滤后卡片不渲染——与 home_page_test 同款。
          final label = HomeNotifier.tabTypes.entries
              .firstWhere((entry) => entry.value == tabType)
              .key;
          return HomepagePage(
            items: [
              item('两态验收-$tabType', kind: HomeNotifier.tabKinds[label]!),
            ],
            nextOffset: null,
            sessionId: null,
          );
        },
    searchLoader: (query, {int page = 1}) async => const [],
  );

  ProviderScope scope({required Widget child, int initialTabIndex = 0}) =>
      ProviderScope(
        overrides: [
          homeProvider.overrideWith(
            () => notifier(initialTabIndex: initialTabIndex),
          ),
          dramaProvider.overrideWith(
            () => notifier(initialTabIndex: dramaTabIndex),
          ),
        ],
        child: child,
      );

  /// 先以密钥可用状态把两库真箱建好（降级触发的前提是盘上已有
  /// 加密箱），关箱后按 [degraded] 决定密钥通道是否可用再重开。
  Future<void> initStores({required bool degraded}) async {
    secureDown = false;
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    await Hive.close();
    Hive.init(directory.path);
    SecureKeyProvider.instance.resetForTest();
    secureDown = degraded;
    await LibraryStore.instance.init();
    await ShelfStore.instance.init();
    expect(LibraryStore.instance.initDegraded, degraded);
    expect(ShelfStore.instance.initDegraded, degraded);
    // 辅助库在重开后才初始化：Hive.close() 会关掉全部箱子，
    // 提前初始化的句柄会失效（手势引导的已显示标记读不到，
    // 短剧页就会挂上 8 秒引导定时器、收尾残留）。
    await DiggStore.instance.init();
    await SwipeGuideStore.instance.init();
    await SwipeGuideStore.instance.markShown();
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    secureBacking.clear();
    secureDown = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, (call) async {
          if (secureDown) {
            throw PlatformException(
              code: 'keystore_down',
              message: 'simulated secure storage failure',
            );
          }
          final args = (call.arguments as Map).cast<String, dynamic>();
          switch (call.method) {
            case 'read':
              return secureBacking[args['key']];
            case 'write':
              secureBacking[args['key'] as String] = args['value'] as String;
              return null;
            case 'delete':
              secureBacking.remove(args['key']);
              return null;
            case 'readAll':
              return Map<String, String>.from(secureBacking);
            case 'containsKey':
              return secureBacking.containsKey(args['key']);
            case 'deleteAll':
              secureBacking.clear();
              return null;
          }
          return null;
        });
    directory = await Directory.systemTemp.createTemp('fqapp-two-state-');
    Hive.init(directory.path);
    SecureKeyProvider.instance.resetForTest();
    // 生产启动装配段的真实环境：网络容灾覆写全程在场。
    savedOverrides = HttpOverrides.current;
    await NetResiliencePreferences.instance.load();
    HttpOverrides.global = ResilientHttpOverrides();
  });

  tearDown(() async {
    HttpOverrides.global = savedOverrides;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {
      // 临时目录清理失败只是噪声。
    }
  });

  for (final degraded in [false, true]) {
    final stateLabel = degraded ? '降级态' : '非降级态';

    testWidgets('$stateLabel：首页构建出内容、无灰盒', (tester) async {
      await tester.runAsync(() => initStores(degraded: degraded));
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      await tester.pumpWidget(
        scope(child: const MaterialApp(home: HomePage())),
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 60),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.textContaining('两态验收'), findsWidgets);
    });

    testWidgets('$stateLabel：短剧页构建出内容、无灰盒', (tester) async {
      await tester.runAsync(() => initStores(degraded: degraded));
      await tester.binding.setSurfaceSize(const Size(360, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final players = <ControlledNativePlayer>[];
      await tester.pumpWidget(
        scope(
          initialTabIndex: dramaTabIndex,
          child: MaterialApp(
            home: DramaPage(
              // 频道表走注入缝：默认实现会摸 ApiClient 真发请求，
              // 在测试环境留下 20 秒超时定时器（drama_page_test 同款处理）。
              channelLoader: () async => const ChannelTable(tabs: []),
              // 取址故意失败：卡片停在封面态、不建播放器（与
              // drama_page_test 的 failContent 口径一致）。
              contentLoader: (itemId, tab) async =>
                  throw const ApiException('内联取址不可用'),
              historyStore: ControlledReaderStore(),
              playerFactory: () {
                final player = ControlledNativePlayer();
                players.add(player);
                return player;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle(
        const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate,
        const Duration(seconds: 60),
      );
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.byKey(const Key('drama_feed')), findsOneWidget);
      expect(find.textContaining('两态验收'), findsWidgets);
      // 收尾冲刷：激活卡片会真发两条 ApiClient 请求（弹幕/热评），
      // 假时钟下真 socket 永不完成、其超时定时器会残留到不变量
      // 检查。卸掉页面后给真实时间让连接以真实速度失败收口。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
      await tester.pump();
    });
  }
}
