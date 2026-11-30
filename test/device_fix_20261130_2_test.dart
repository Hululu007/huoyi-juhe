// 真机三报修复批（2026-11-30）新测：
// ① 工作库路径统一：读库路径必须与导入落点（ActressDbSource
//    导入槽）完全一致——三报第 2/4 件的共同根因（整搬新造的
//    actressWorkingDbPath 漏了 actress/ 子目录，导入写一处、
//    读库找另一处）。
// ② 站点打开失败原因（第 1 件保留项）：clientUnavailable-
//    ReasonZh 对未登记站、py 站代码未落盘两条分支给具体中文
//    原因，不再只有「该站源当前不可用」。
// ③ 作品卡封面（第 2 件）：AvWorkCard 非空封面一律走
//    ActressNetImage（JavDB 加密图解密路），空封面出番号占位。
// ④ 女优详情页（第 3 件）：查人抛错不再静默死掉吊死整页，
//    落到「原因＋重试」失败态。
// ⑤ JavDB 演员页（第 3 件）：actorMovies 永不返回时 20 秒
//    超时落失败态，不再无限转圈。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/actress/actress_adapter_store.dart';
import 'package:fqapp/actress/actress_av_style.dart';
import 'package:fqapp/actress/actress_database.dart';
import 'package:fqapp/actress/actress_db_source.dart';
import 'package:fqapp/actress/actress_detail_page.dart';
import 'package:fqapp/actress/actress_javdb_image.dart';
import 'package:fqapp/actress/actress_models.dart';
import 'package:fqapp/actress/actress_working_db.dart';
import 'package:fqapp/actress/javdb_api.dart';
import 'package:fqapp/actress/javdb_view.dart';
import 'package:fqapp/services/source_registry.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'actress_fixtures.dart';

class _ThrowingPersonDb extends MemoryActressDatabase {
  @override
  Future<ActressPerson?> personById(int localId) async {
    throw StateError('测试故障：查人失败');
  }
}

class _HangingJavdbClient extends JavdbApiClient {
  @override
  Future<List<JavdbMovie>> actorMovies(String actorId, {int page = 1}) {
    return Completer<List<JavdbMovie>>().future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('工作库路径统一（第 2/4 件根因）', () {
    late Directory temp;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      temp = await Directory.systemTemp.createTemp('working_db_path_');
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getApplicationDocumentsDirectory' ||
            call.method == 'getApplicationSupportDirectory') {
          return temp.path;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
    });

    tearDown(() async {
      if (await temp.exists()) await temp.delete(recursive: true);
    });

    test('读库路径与导入落点是同一条路径', () async {
      final working = await actressWorkingDbPath();
      final imported = await ActressDbSource.instance.importedDbPath();
      expect(working, imported);
      expect(working, '${temp.path}/actress/女优库.db');
    });
  });

  group('站点打开失败原因（第 1 件保留项）', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      SourceRegistry.instance.debugResetForTest();
    });

    test('未登记站：给出具体原因、不再是兜底话', () async {
      final reason = await SourceRegistry.instance.clientUnavailableReasonZh(
        'no_such_site_xyz',
      );
      // 本机测试环境里内置装载本身会失败、原因先落到装载失败
      // 提示分支；真机装载正常时落「找不到这一站」。两条都是
      // 具体原因，共同点是不再是那句兜底话。
      expect(reason, isNot('该站源当前不可用'));
      expect(
        reason.contains('找不到这一站') || reason.contains('装载失败'),
        isTrue,
        reason: '实际原因：$reason',
      );
    });

    test('py 站代码没落盘：给出代码文件没有落盘的原因', () async {
      // 集成对账改写（2026-12-01）：站点库体系已删，原
      // debugSqlStationsOverride 注入路不存在；改走登记表正
      // 路——把一行 extra 不带 path 的 pyImport 登记行放进
      // 持久化自定义源，再 load 进登记表（path 留空 = 装载
      // 时代码没能落盘，与生产同形）。
      final registry = SourceRegistry.instance;
      SharedPreferences.setMockInitialValues({
        'juhe_custom_sources': jsonEncode([
          const SourceEntry(
            id: 'seed_nocode1',
            name: '没代码的站',
            kind: SourceKind.pyImport,
            extra: {'builtin': true, 'contentType': 'video'},
          ).toJson(),
        ]),
      });
      await registry.load();
      // 先坐实这一站确实打开失败（客户端为空）。
      expect(await registry.clientFor('seed_nocode1'), isNull);
      final reason = await registry.clientUnavailableReasonZh('seed_nocode1');
      expect(reason, contains('代码文件没有落盘'));
      expect(reason, contains('没代码的站'));
    });
  });

  group('作品卡封面（第 2 件）', () {
    testWidgets('非空封面走 ActressNetImage、空封面出番号占位', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 300,
              child: AvWorkCard(
                cover: 'https://cdn.example.com/poster.jpg',
                title: '测试作品',
                code: 'ABC-123',
                date: '2025-01-01',
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ActressNetImage), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 180,
              height: 300,
              child: AvWorkCard(
                cover: '',
                title: '测试作品',
                code: 'ABC-123',
                date: '2025-01-01',
                onTap: () {},
              ),
            ),
          ),
        ),
      );
      expect(find.byType(ActressNetImage), findsNothing);
      expect(find.text('ABC-123'), findsWidgets);
    });

    test('JavDB 图床地址被认作加密图（走解密路）', () {
      expect(
        javdbIsImageUrl('https://jdbstatic.com/covers/abc.jpg'),
        isTrue,
      );
      expect(javdbIsImageUrl('https://cdn.example.com/a.jpg'), isFalse);
    });
  });

  group('女优详情页失败态（第 3 件）', () {
    testWidgets('查人抛错：落原因＋重试，不再无限转圈', (tester) async {
      final store = LocalStore();
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ActressDetailPage(
            localId: 42,
            repository: FixtureRepository(),
            store: store,
            database: _ThrowingPersonDb(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('读取女优资料失败'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
    });
  });

  group('JavDB 演员页超时（第 3 件）', () {
    testWidgets('actorMovies 永不返回：20 秒后落超时失败态', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: JavdbActorPage(
            actor: const JavdbActor(id: 'a1', name: '测试女优'),
            client: _HangingJavdbClient(),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsWidgets);
      await tester.pump(const Duration(seconds: 21));
      expect(find.textContaining('JavDB 作品加载超时'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      // 本地合并段是串联的 15 秒超时（重载→计数→列表），把假
      // 时钟推到底排空定时器，免得收尾报「仍有定时器未决」。
      await tester.pump(const Duration(seconds: 40));
    });
  });
}
