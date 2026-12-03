
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_host.dart';
import 'package:fqapp/services/engine_plugin_manager.dart';
import 'package:fqapp/services/engine_plugin_index.dart';
import 'package:fqapp/services/engine_plugin_repo.dart';
import 'package:fqapp/widgets/engine_plugin_section.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 引擎外置第 0 步：引擎区段组件——未装行给安装钮且点按走完
/// 安装链；已装行给启停开关与卸载钮；索引拉不到时已装照常管。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final own = 'ab' * 32;
  final bytes = [9, 8, 7];
  final bytesMd5 = md5.convert(bytes).toString();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  String indexJson() =>
      '{"plugins":[{"id":"fanren-py","name":"Python 引擎","version":"1.0.0",'
      '"type":"apk","category":"env","url":"https://example.com/py.apk",'
      '"pkg":"com.fanren.engine.python","md5":"$bytesMd5"}]}';

  // 区段只测组件行为：仓库换假的（记录 install 调用、直接回
  // 成功）；安装链本身的闸口由 engine_plugin_repo_test 用真实
  // 异步验过（组件测试的假时钟区里真实文件 IO 不完成）。
  EnginePluginRepo fakeRepo(List<String> installerCalls) =>
      _FakeRepo(indexJson(), installerCalls);

  Widget wrap(EnginePluginRepo repo, EnginePluginManager manager) =>
      MaterialApp(
        home: Scaffold(
          body: EnginePluginSection(
            repo: repo,
            manager: manager,
            hostVersionLoader: () async => '2026.12.2',
            abiLoader: () => 'arm64-v8a',
            onChanged: () {},
          ),
        ),
      );

  testWidgets('未装：行内给安装钮，点按走完链调起安装器', (tester) async {
    final calls = <String>[];
    final manager = EnginePluginManager(host: _FakeHost(cert: own));
    await tester.pumpWidget(wrap(fakeRepo(calls), manager));
    await tester.pumpAndSettle();
    expect(find.text('Python 引擎'), findsOneWidget);
    expect(find.text('未安装 · 仓库 v1.0.0'), findsOneWidget);
    await tester.tap(find.text('安装'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(calls.length, 1);
  });

  testWidgets('已装：行内给已装状态、启停开关与卸载钮', (tester) async {
    final manager = EnginePluginManager(
      host: _FakeHost(
        cert: own,
        infos: {
          'com.fanren.engine.python': EnginePackageInfo(
            packageName: 'com.fanren.engine.python',
            installed: true,
            versionName: '1.0.0',
            certSha256: own,
          ),
        },
      ),
    );
    await tester.pumpWidget(wrap(fakeRepo(<String>[]), manager));
    await tester.pumpAndSettle();
    expect(find.text('已装 v1.0.0'), findsOneWidget);
    expect(find.byType(Switch), findsOneWidget);
    expect(find.text('卸载'), findsOneWidget);
    // 停用开关落账：拨关后管理器账目 enabled=false。
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    final record = await manager.recordOf('com.fanren.engine.python');
    expect(record, isNotNull);
    expect(record!.enabled, isFalse);
  });
}

class _FakeHost extends EnginePluginHost {
  _FakeHost({this.archive, required this.cert, this.infos = const {}});

  final EnginePackageInfo? archive;
  final String? cert;
  final Map<String, EnginePackageInfo> infos;

  @override
  Future<String?> ownCertSha256() async => cert;

  @override
  Future<EnginePackageInfo> packageInfo(String packageName) async =>
      infos[packageName] ?? EnginePackageInfo(packageName: packageName);

  @override
  Future<EnginePackageInfo?> archiveInfo(String path) async => archive;
}

/// 假仓库：fetchIndex 回固定索引文本，install 记一笔直接成功。
class _FakeRepo extends EnginePluginRepo {
  _FakeRepo(this.indexText, this.calls);

  final String indexText;
  final List<String> calls;

  @override
  Future<EnginePluginIndex> fetchIndex() async => parseEnginePluginIndex(
    indexText,
    indexUrl: 'https://example.com/index.json',
  );

  @override
  Future<String?> install(EnginePluginEntry entry) async {
    calls.add(entry.pkg ?? '');
    return null;
  }
}
