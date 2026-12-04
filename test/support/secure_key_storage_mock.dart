import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Installs an in-memory stand-in for the platform secure store used by
/// [FlutterSecureKeyStorage] (`flutter_secure_storage` 9.x, channel
/// `plugins.it_nomads.com/flutter_secure_storage`).
///
/// Tests that need to control individual reads (fail once, then succeed)
/// install their own handler on the same channel afterwards; the later
/// `setMockMethodCallHandler` call replaces this one.
void mockSecureKeyStorage() {
  final values = <String, String>{};
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          final args = call.arguments as Map?;
          switch (call.method) {
            case 'read':
              return values[args?['key'] as String?];
            case 'write':
              values[args?['key'] as String? ?? ''] =
                  args?['value'] as String? ?? '';
              return null;
            case 'delete':
              values.remove(args?['key'] as String?);
              return null;
            case 'containsKey':
              return values.containsKey(args?['key'] as String?);
            case 'readAll':
              return Map<String, String>.of(values);
            case 'deleteAll':
              values.clear();
              return null;
            default:
              return null;
          }
        },
      );
}
