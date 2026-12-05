import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'file_text_picker.dart';
import 'module_install.dart';

/// 选一个文件夹批量导入（2026-12-02）。
///
/// 走系统 SAF 目录授权，不做全盘扫描：用户亲手点哪棵树就读哪棵。
/// 原生侧递归列出 .py/.json/.js/.html 并把原始字节交回（见
/// FolderImportPlugin），这里只负责转成导入链认识的 [PickedTextFile]，
/// 由 [LocalFileImportService.importPickedFiles] 按内容嗅探分流。
/// 上限由原生侧把关（500 个文件 / 单文件 8MB / 合计 40MB），超出的
/// 置 truncated，调用方在汇总里说明。
class FolderSourceImport {
  FolderSourceImport._();

  static const MethodChannel _channel = MethodChannel('fqapp/folder_import');

  /// 测试接缝。
  static Future<({List<PickedTextFile> files, bool truncated})> Function()?
  debugPicker;

  /// 起系统选文件夹界面；用户取消回空表。界面起不来时抛中文原因。
  static Future<({List<PickedTextFile> files, bool truncated})> pick() async {
    final override = debugPicker;
    if (override != null) return override();
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('pickFolder');
      if (raw == null) {
        return (files: const <PickedTextFile>[], truncated: false);
      }
      final list = (raw['files'] as List?) ?? const [];
      final files = <PickedTextFile>[];
      for (final item in list) {
        if (item is! Map) continue;
        final name = item['name'] as String? ?? '未命名';
        final bytes = item['bytes'];
        if (bytes is Uint8List) {
          files.add((name: name, bytes: bytes, error: null));
        } else if (bytes is List<int>) {
          files.add((name: name, bytes: bytes, error: null));
        } else {
          files.add((name: name, bytes: null, error: '读不到文件内容'));
        }
      }
      return (files: files, truncated: raw['truncated'] == true);
    } on PlatformException catch (e) {
      throw StateError(e.message ?? '选文件夹失败');
    }
  }
}

/// 应用模块开关（2026-12-02 立、2026-12-05 改读 FXP 账）。
///
/// 形态照用户口径：像别的播放器那样，**装模块包才有入口，装了就
/// 能在设置里自己关掉**。现在只有演员库一个模块：
///   - 已装 = 模块安装器的已装账（[FxpModuleInstaller.ledger]）
///     里有 moduleId 为 [actressModuleId] 的记录——即用户在插件
///     市场装的演员库模块包（actress.exe），账面版本号一并取出
///     供设置页展示；
///   - 开关 = 设置 → 外观 → 应用模块 里那一行，落 SharedPreferences，
///     默认开；
///   - 底栏「演员库」= 已装 && 开关开。关掉只是不收入口，模块数据
///     （数据库 / 收藏 / 名单）一条不动，随时能再打开；装了也照旧
///     可以在底栏长按把页签隐藏。
///
/// 2026-12-02 的伴生 APK 探测口径（PackageManager 查
/// com.fanren.yingshi.actressmodule）已整段退役：产品里没有任何
/// 一条装机路会装那个 APK，探测恒空、页签被恒摘，与 FXP 模块包
/// 的已装账互不相认（2026-12-05 诊断坐实）。
class ActressModuleGate extends ChangeNotifier {
  ActressModuleGate._();

  static final ActressModuleGate instance = ActressModuleGate._();

  /// 本门认领的模块 id（与模块安装器认领集 fxpKnownModuleIds 对齐）。
  static const String actressModuleId = 'actress';

  /// 演员库底栏页签 id（底栏页签表 kBottomNavDefaultOrder 同值）。
  static const String actressTabId = 'actress';

  static const String _visibleKey = 'actress_module_entry_visible_v1';

  /// 测试接缝：非 null 时用它代替模块安装器读账。
  static Future<Map<String, FxpModuleRecord>> Function()? debugLedgerLoader;

  /// 测试接缝：非 null 时用它代替 SharedPreferences。
  static Future<bool?> Function()? debugLoadVisible;
  static Future<void> Function(bool value)? debugSaveVisible;

  bool _loaded = false;
  bool _installed = false;
  String? _version;
  bool _entryVisible = true;

  bool get loaded => _loaded;

  /// 已装模块包的版本号（账面记录，缺失时为 null）；没装是 null。
  String? get version => _version;

  bool get installed => _installed;

  /// 设置里的开关（模块没装时无意义，但值保留）。
  bool get entryVisible => _entryVisible;

  /// 底栏是否收「演员库」入口。
  bool get showsActressTab => installed && _entryVisible;

  /// 底栏可见页签过滤：壳的实际渲染与「底部导航管理」页的
  /// 「当前显示」共用这一口径，防两处分叉（2026-12-05 真机
  /// 实证：管理页按 BottomNavPrefs 账列着演员库、实际底栏
  /// 被门控摘掉，对不上）。门控显时原样返回；不显时摘掉
  /// 演员库，其余页签顺序不动。
  List<String> filterNavIds(List<String> ids) {
    if (showsActressTab) return ids;
    return [
      for (final id in ids)
        if (id != actressTabId) id,
    ];
  }

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    var installed = false;
    String? version;
    try {
      final loader = debugLedgerLoader;
      final records = loader != null
          ? await loader()
          : await FxpModuleInstaller.ledger();
      for (final record in records.values) {
        if (record.moduleId == actressModuleId) {
          installed = true;
          version = record.version.isEmpty ? null : record.version;
          break;
        }
      }
    } catch (_) {
      installed = false;
      version = null;
    }
    var visible = _entryVisible;
    try {
      final loader = debugLoadVisible;
      if (loader != null) {
        visible = await loader() ?? true;
      } else {
        final prefs = await SharedPreferences.getInstance();
        visible = prefs.getBool(_visibleKey) ?? true;
      }
    } catch (_) {}
    _installed = installed;
    _version = version;
    _entryVisible = visible;
    _loaded = true;
    notifyListeners();
  }

  Future<void> setEntryVisible(bool value) async {
    if (_entryVisible == value) return;
    _entryVisible = value;
    notifyListeners();
    try {
      final saver = debugSaveVisible;
      if (saver != null) {
        await saver(value);
      } else {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_visibleKey, value);
      }
    } catch (_) {}
  }
}
