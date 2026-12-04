import 'dart:convert' show jsonDecode, jsonEncode;

/// JSON 处理统一入口：容错解析（标准 JSON）与序列化。
///
/// 插件包头是标准 JSON，不需要 JSON5 兜底；解析失败一律返回 null，
/// 由调用方按各自语义报错，不在这一层抛。
abstract final class JsonUtils {
  static dynamic parse(String raw) {
    try {
      return jsonDecode(raw);
    } catch (_) {
      return null;
    }
  }

  static Map<String, dynamic>? parseMap(String raw) {
    final value = parse(raw);
    return value is Map ? Map<String, dynamic>.from(value) : null;
  }

  static List<dynamic>? parseList(String raw) {
    final value = parse(raw);
    return value is List ? List<dynamic>.from(value) : null;
  }

  static String encode(Object? value) => jsonEncode(value);
}
