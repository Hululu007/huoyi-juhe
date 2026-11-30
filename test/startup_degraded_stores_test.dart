import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/library_store.dart';
import 'package:fqapp/services/secure_key_provider.dart';
import 'package:fqapp/services/shelf_store.dart';
import 'package:fqapp/services/builtin_stations.dart';

/// 20261129 启动门加固回归：复现真机事故链——安全存储里的
/// Hive 加密密钥一时读不到（平台通道抛错）时，EncryptedHive
/// 的 fail-closed 会让 LibraryStore/ShelfStore 的 init 抛错，
/// 旧行为直接把整个 App 挡死在「无法读取本地数据」整屏门外，
/// 重试与重装都绕不过。新行为：init 不抛、降级为临时空箱、
/// 真数据一字不动；密钥恢复后再次 init 回到真数据。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const secureChannel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );
  final secureBacking = <String, String>{};
  var secureDown = false;

  late Directory directory;

  Future<void> reopenHive() async {
    await Hive.close();
    Hive.init(directory.path);
    SecureKeyProvider.instance.resetForTest();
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
    directory = await Directory.systemTemp.createTemp('fqapp-degraded-');
    Hive.init(directory.path);
    SecureKeyProvider.instance.resetForTest();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(secureChannel, null);
    await Hive.close().timeout(
      const Duration(seconds: 10),
      onTimeout: () => const <void>[],
    );
    try {
      await directory.delete(recursive: true);
    } catch (_) {}
  });

  test('LibraryStore：密钥不可用时降级不抛、密钥恢复后真数据回归', () async {
    final store = LibraryStore.instance;

    // 第一程：密钥可用，正常建库并写入一条历史（模拟旧版数据）。
    await store.init();
    expect(store.initDegraded, isFalse);
    await store.addHistory({
      'id': 'kept',
      'kind': 'book',
      'title': '已保存作品',
      'time': 7,
    });
    expect((await store.historyEntry('kept'))?['title'], '已保存作品');

    // 第二程：模拟新进程 + 安全存储读不到密钥。真加密箱还在盘
    // 上，旧实现在这里抛 StateError 砸穿启动门；新实现必须完成
    // init 并进入降级态，真数据本程不可见但一字未动。
    secureDown = true;
    await reopenHive();
    await store.init();
    expect(store.initDegraded, isTrue);
    expect(store.historySnapshot(), isEmpty);
    expect(await store.historyEntry('kept'), isNull);
    // 降级箱本程可写（历史继续记，只是落在临时箱）。
    await store.addHistory({
      'id': 'session-only',
      'kind': 'book',
      'title': '降级期间作品',
      'time': 9,
    });
    expect((await store.historyEntry('session-only'))?['title'], '降级期间作品');
    // 真箱文件仍在盘上（没被删、没被明文覆盖）。
    expect(
      File('${directory.path}/history_enc.hive').existsSync(),
      isTrue,
    );

    // 第三程：密钥恢复，再次 init 必须回到真数据；降级期间写
    // 的临时记录不回灌真箱。
    secureDown = false;
    await reopenHive();
    await store.init();
    expect(store.initDegraded, isFalse);
    expect((await store.historyEntry('kept'))?['title'], '已保存作品');
    expect(await store.historyEntry('session-only'), isNull);
  });

  test('ShelfStore：密钥不可用时降级不抛、密钥恢复后真数据回归', () async {
    final store = ShelfStore.instance;

    await store.init();
    expect(store.initDegraded, isFalse);
    await store.add(_item('kept', title: '已保存作品'));
    expect(store.contains('book', 'kept'), isTrue);

    secureDown = true;
    await reopenHive();
    await store.init();
    expect(store.initDegraded, isTrue);
    expect(store.records(), isEmpty);
    await store.add(_item('session-only'));
    expect(store.contains('book', 'session-only'), isTrue);
    expect(File('${directory.path}/shelf_enc.hive').existsSync(), isTrue);

    secureDown = false;
    await reopenHive();
    await store.init();
    expect(store.initDegraded, isFalse);
    expect(store.contains('book', 'kept'), isTrue);
    expect(store.contains('book', 'session-only'), isFalse);
  });

  test('内置站 manifest 装载失败不抛、loadFailed 置真（fail-soft）', () async {
    addTearDown(() {
      BuiltinStations.debugAssetLoader = null;
      BuiltinStations.instance.debugResetForTest();
    });
    BuiltinStations.instance.debugResetForTest();
    BuiltinStations.debugAssetLoader =
        (path) async => throw StateError('simulated asset read failure');

    // fail-soft：装载失败不许冒泡，只置 loadFailed（对账据此
    // 保留存量行不撤，见 builtin_stations_test 的护栏用例）。
    await BuiltinStations.instance.ensureLoaded();
    expect(BuiltinStations.instance.loadFailed, isTrue);
    expect(BuiltinStations.instance.entries, isEmpty);
  });
}

MediaItem _item(String id, {String? title, String kind = 'book'}) => MediaItem(
  id: id,
  title: title ?? id,
  cover: '',
  author: '测试作者',
  badge: '',
  ep: '120',
  kind: kind,
);
