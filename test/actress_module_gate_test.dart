// 演员库门控读账口径验收（2026-12-05 修复批）。
//
// 背景：门控 ActressModuleGate 的 installed 半边原先探测一个
// 伴生安卓 APK（com.fanren.yingshi.actressmodule，产品里没有
// 任何装机路），+2 模块安装器写的 FXP 已装账它根本不读，
// 页签被恒摘。本文件钉死修复后的新口径：
//
// 1. FXP 账有 moduleId=actress 条目 → 已装、页签显、版本号
//    取账面记录；
// 2. 账空 / 账里只有别的模块 → 未装、页签隐；
// 3. 入口开关关 → 已装但页签隐；开关打开即显；
// 4. load() 带缓存：非 force 不重读，force 重读后账面变化
//    立刻生效（市场装/卸后调 load(force: true) 的语义钉死）；
// 5. 真账路：经 SharedPreferences 写 fxp_module_installed_v1
//    真 JSON，门控（接缝全空）读得出、删键后读没。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fqapp/services/module_install.dart';
import 'package:fqapp/services/source_file_intake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final gate = ActressModuleGate.instance;

  FxpModuleRecord record({
    String pluginId = 'com.fanren.plugin.module.actress',
    String moduleId = 'actress',
    String version = '1.2.3',
  }) {
    return FxpModuleRecord(
      pluginId: pluginId,
      moduleId: moduleId,
      version: version,
      files: const ['module.json'],
      sourceIds: const ['seed_demo'],
      installedAtMs: 1,
    );
  }

  Map<String, FxpModuleRecord> fakeLedger = {};
  bool? visibleSetting;
  final savedVisible = <bool>[];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeLedger = {};
    visibleSetting = null;
    savedVisible.clear();
    ActressModuleGate.debugLedgerLoader = () async => fakeLedger;
    ActressModuleGate.debugLoadVisible = () async => visibleSetting;
    ActressModuleGate.debugSaveVisible = (value) async {
      savedVisible.add(value);
      visibleSetting = value;
    };
  });

  tearDown(() {
    ActressModuleGate.debugLedgerLoader = null;
    ActressModuleGate.debugLoadVisible = null;
    ActressModuleGate.debugSaveVisible = null;
  });

  test('FXP 账有 actress 条目：已装、页签显、版本号取账面', () async {
    fakeLedger = {'com.fanren.plugin.module.actress': record()};
    await gate.load(force: true);
    expect(gate.installed, isTrue);
    expect(gate.version, '1.2.3');
    expect(gate.entryVisible, isTrue);
    expect(gate.showsActressTab, isTrue);
  });

  test('FXP 账为空：未装、页签隐', () async {
    await gate.load(force: true);
    expect(gate.installed, isFalse);
    expect(gate.version, isNull);
    expect(gate.showsActressTab, isFalse);
  });

  test('FXP 账里只有别的模块（hiker）：未装、页签隐', () async {
    fakeLedger = {
      'com.fanren.plugin.module.hiker': record(
        pluginId: 'com.fanren.plugin.module.hiker',
        moduleId: 'hiker',
      ),
    };
    await gate.load(force: true);
    expect(gate.installed, isFalse);
    expect(gate.showsActressTab, isFalse);
  });

  test('入口开关关：已装但页签隐；打开即显且落账', () async {
    fakeLedger = {'com.fanren.plugin.module.actress': record()};
    visibleSetting = false;
    await gate.load(force: true);
    expect(gate.installed, isTrue);
    expect(gate.entryVisible, isFalse);
    expect(gate.showsActressTab, isFalse);

    await gate.setEntryVisible(true);
    expect(gate.entryVisible, isTrue);
    expect(gate.showsActressTab, isTrue);
    expect(savedVisible, [true]);
  });

  test('缓存口径：非 force 不重读，force 重读后账面变化立刻生效', () async {
    await gate.load(force: true);
    expect(gate.showsActressTab, isFalse);

    // 模拟市场装完模块（账面新增条目）：不 force 的 load
    // 仍走缓存——这正是市场必须调 force 的原因。
    fakeLedger = {'com.fanren.plugin.module.actress': record()};
    await gate.load();
    expect(gate.showsActressTab, isFalse);

    await gate.load(force: true);
    expect(gate.installed, isTrue);
    expect(gate.showsActressTab, isTrue);

    // 卸完（账面清空）force 重读：页签当场收。
    fakeLedger = {};
    await gate.load(force: true);
    expect(gate.installed, isFalse);
    expect(gate.showsActressTab, isFalse);
  });

  group('filterNavIds（壳与管理页共用口径）', () {
    const ids = ['home', 'drama', 'actress', 'live', 'library', 'mine'];

    test('已装且开关开：原样返回', () async {
      fakeLedger = {'com.fanren.plugin.module.actress': record()};
      await gate.load(force: true);
      expect(gate.filterNavIds(ids), ids);
    });

    test('未装：摘掉演员库，其余顺序不动', () async {
      await gate.load(force: true);
      expect(
        gate.filterNavIds(ids),
        ['home', 'drama', 'live', 'library', 'mine'],
      );
    });

    test('已装但开关关：同样摘掉演员库', () async {
      fakeLedger = {'com.fanren.plugin.module.actress': record()};
      visibleSetting = false;
      await gate.load(force: true);
      expect(
        gate.filterNavIds(ids),
        ['home', 'drama', 'live', 'library', 'mine'],
      );
    });
  });

  test('真账路：SharedPreferences 真 JSON 读得出、删键后读没', () async {
    ActressModuleGate.debugLedgerLoader = null;
    ActressModuleGate.debugLoadVisible = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      FxpModuleInstaller.ledgerKey,
      jsonEncode({
        'com.fanren.plugin.module.actress': record(version: '2.0.0').toJson(),
      }),
    );
    await gate.load(force: true);
    expect(gate.installed, isTrue);
    expect(gate.version, '2.0.0');
    expect(gate.showsActressTab, isTrue);

    await prefs.remove(FxpModuleInstaller.ledgerKey);
    await gate.load(force: true);
    expect(gate.installed, isFalse);
    expect(gate.showsActressTab, isFalse);
  });
}
