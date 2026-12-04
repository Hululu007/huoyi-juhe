import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/engine_plugin_index.dart';

/// 引擎外置第 0 步：DS 格式条目解析与可用性判定。固件照共用仓
/// 在架索引的真实形状缩编（fxp1 与 DS 两形状同卷、env/app 两
/// 类目、delisted/minApp/abis/pkg 各形态各留一条）。
const _indexUrl =
    'https://raw.githubusercontent.com/hoyittvggfh45/fanren-apk-plugins/main/index.json';

const _fixture = '''
{
  "name": "凡人APK站点插件仓库",
  "plugins": [
    {"pluginId": "com.fanren.plugin.py.chaoliu", "name": "潮流AV",
     "version": "1.0.0", "url": "packages/chaoliu.exe", "format": "fxp1",
     "sha256": "abc", "size": 100, "stations": 1},
    {"id": "py", "name": "Python 爬虫引擎", "version": "1.2.4",
     "type": "apk", "category": "env",
     "url": "packages/DsPlayer-Python-plugin-1.2.4-arm64.apk",
     "size": 17060640, "md5": "a5d0e71f28765ac400eda26296e0f176",
     "platforms": ["android"], "abis": ["arm64-v8a"]},
    {"id": "mpv", "name": "MPV 播放内核", "version": "1.0.5",
     "type": "import", "category": "env", "url": "packages/mpv.zip",
     "size": 10, "md5": "00", "platforms": ["android"],
     "abis": ["arm64-v8a", "x86_64"]},
    {"id": "fanren-py", "name": "Python 引擎（凡人）", "version": "1.0.0",
     "type": "apk", "category": "env", "url": "packages/fanren-py.apk",
     "size": 20, "md5": "11", "pkg": "com.fanren.engine.python",
     "platforms": ["android"], "abis": ["arm64-v8a"],
     "minApp": "2026.12.1", "sha256": "deadbeef"},
    {"id": "old-thing", "name": "下架条目", "version": "1.0.0",
     "type": "apk", "category": "env", "url": "packages/old.apk",
     "md5": "22", "delisted": true},
    {"id": "win-tool", "name": "Windows 工具", "version": "1.0.0",
     "type": "import", "category": "env", "url": "packages/win.zip",
     "md5": "33", "platforms": ["win32"]},
    {"id": "arm32-tool", "name": "32 位工具", "version": "1.0.0",
     "type": "import", "category": "env", "url": "packages/arm32.zip",
     "md5": "44", "platforms": ["android"], "abis": ["armeabi-v7a"]},
    {"id": "some-app", "name": "独立应用", "version": "2.0.0",
     "type": "apk", "category": "app", "url": "packages/app.apk",
     "md5": "55", "pkg": "com.example.app"},
    {"name": "残条无 id", "type": "apk", "url": "packages/x.apk"}
  ]
}
''';

void main() {
  group('parseEnginePluginIndex', () {
    test('只取 DS 形状条目，fxp1 与残条跳过', () {
      final index = parseEnginePluginIndex(_fixture, indexUrl: _indexUrl);
      expect(index.entries.map((e) => e.id), [
        'py',
        'mpv',
        'fanren-py',
        'old-thing',
        'win-tool',
        'arm32-tool',
        'some-app',
      ]);
    });

    test('字段逐项对实物：相对地址解析、md5 小写、pkg 可空', () {
      final index = parseEnginePluginIndex(_fixture, indexUrl: _indexUrl);
      final py = index.byId('py')!;
      expect(py.isApkType, isTrue);
      expect(py.isEnvCategory, isTrue);
      expect(
        py.url.toString(),
        'https://raw.githubusercontent.com/hoyittvggfh45/'
        'fanren-apk-plugins/main/packages/'
        'DsPlayer-Python-plugin-1.2.4-arm64.apk',
      );
      expect(py.pkg, isNull);
      final fanren = index.byId('fanren-py')!;
      expect(fanren.pkg, 'com.fanren.engine.python');
      expect(fanren.sha256, 'deadbeef');
      expect(fanren.minApp, '2026.12.1');
      expect(index.byPackage('com.example.app')!.id, 'some-app');
      expect(index.envEntries.length, 6);
    });

    test('整份不是 JSON 对象抛 FormatException', () {
      expect(
        () => parseEnginePluginIndex('[]', indexUrl: _indexUrl),
        throwsFormatException,
      );
    });
  });

  group('版本归一化与比较', () {
    test('剥 +构建号 后缀（DS 1.2.6 前科）', () {
      expect(normalizeEngineVersion('1.0.207+212'), '1.0.207');
      expect(normalizeEngineVersion(' 1.2.4 '), '1.2.4');
      expect(compareEngineVersions('1.0.207+212', '1.0.207'), 0);
      expect(compareEngineVersions('1.0.208+1', '1.0.207+212'), 1);
      expect(compareEngineVersions('1.2.3', '1.2.4'), -1);
    });
  });

  group('evaluateEngineEntryAvailability', () {
    final index = parseEnginePluginIndex(_fixture, indexUrl: _indexUrl);

    test('下架隐藏、平台/ABI 不符分开判', () {
      expect(
        evaluateEngineEntryAvailability(
          index.byId('old-thing')!,
          hostVersion: '2026.12.2',
          abi: 'arm64-v8a',
        ),
        EngineEntryAvailability.delisted,
      );
      expect(
        evaluateEngineEntryAvailability(
          index.byId('win-tool')!,
          hostVersion: '2026.12.2',
          abi: 'arm64-v8a',
        ),
        EngineEntryAvailability.wrongPlatform,
      );
      expect(
        evaluateEngineEntryAvailability(
          index.byId('arm32-tool')!,
          hostVersion: '2026.12.2',
          abi: 'arm64-v8a',
        ),
        EngineEntryAvailability.wrongAbi,
      );
    });

    test('minApp 高于宿主判 hostTooOld，同版与低版放行', () {
      final fanren = index.byId('fanren-py')!;
      expect(
        evaluateEngineEntryAvailability(
          fanren,
          hostVersion: '2026.11.30',
          abi: 'arm64-v8a',
        ),
        EngineEntryAvailability.hostTooOld,
      );
      expect(
        evaluateEngineEntryAvailability(
          fanren,
          hostVersion: '2026.12.2',
          abi: 'arm64-v8a',
        ),
        EngineEntryAvailability.available,
      );
    });
  });

  group('凡人官方引擎身份', () {
    test('只有 env＋apk＋自有包名三条全中才算官方', () {
      final index = parseEnginePluginIndex(_fixture, indexUrl: _indexUrl);
      expect(isFanrenOfficialEngine(index.byId('fanren-py')!), isTrue);
      // DS 自家 py：无 pkg 登记 → 不是。
      expect(isFanrenOfficialEngine(index.byId('py')!), isFalse);
      // mpv 条目是 import 型 → 不是（凡人只走 apk 型）。
      expect(isFanrenOfficialEngine(index.byId('mpv')!), isFalse);
      // app 类目哪怕包名像样也不是引擎。
      expect(isFanrenOfficialEngine(index.byId('some-app')!), isFalse);
      expect(
        fanrenEngineSpecForPackage('com.fanren.engine.mpv')!.kind,
        'mpv',
      );
      expect(fanrenEngineSpecForPackage('com.dsplayer.plugin.python'), isNull);
    });
  });
}
