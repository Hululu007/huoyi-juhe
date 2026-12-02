import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'file_text_picker.dart';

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

/// 应用模块插件开关（2026-12-02）。
///
/// 形态照用户口径：像别的播放器那样，**装模块插件才有入口，装了就
/// 能在设置里自己关掉**。现在只有演员库一个模块：
///   - 已装 = PackageManager 查得到 [actressPluginPackage]；
///   - 开关 = 设置 → 外观 → 应用模块 里那一行，落 SharedPreferences，
///     默认开；
///   - 底栏「演员库」= 已装 && 开关开。关掉只是不收入口，模块数据
///     （数据库 / 收藏 / 名单）一条不动，随时能再打开；装了也照旧
///     可以在底栏长按把页签隐藏。
class ActressModuleGate extends ChangeNotifier {
  ActressModuleGate._();

  static final ActressModuleGate instance = ActressModuleGate._();

  /// 演员库模块插件包名（与 AndroidManifest 的 queries 声明一致）。
  static const String actressPluginPackage = 'com.fanren.yingshi.actressmodule';

  static const String _visibleKey = 'actress_module_entry_visible_v1';

  static const MethodChannel _channel = MethodChannel('fqapp/module_plugin');

  /// 测试接缝：非 null 时用它代替原生探测。
  static Future<String?> Function(String package)? debugProbe;

  /// 测试接缝：非 null 时用它代替 SharedPreferences。
  static Future<bool?> Function()? debugLoadVisible;
  static Future<void> Function(bool value)? debugSaveVisible;

  bool _loaded = false;
  String? _version;
  bool _entryVisible = true;

  bool get loaded => _loaded;

  /// 已装插件的版本号；没装是 null。
  String? get version => _version;

  bool get installed => _version != null;

  /// 设置里的开关（插件没装时无意义，但值保留）。
  bool get entryVisible => _entryVisible;

  /// 底栏是否收「演员库」入口。
  bool get showsActressTab => installed && _entryVisible;

  Future<void> load({bool force = false}) async {
    if (_loaded && !force) return;
    String? version;
    final probe = debugProbe;
    if (probe != null) {
      version = await probe(actressPluginPackage);
    } else {
      try {
        version = await _channel.invokeMethod<String>('isInstalled', {
          'package': actressPluginPackage,
        });
      } catch (_) {
        version = null;
      }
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
