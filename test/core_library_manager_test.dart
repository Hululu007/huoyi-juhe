import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/core_library_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('core-library-manager-');
  });

  tearDown(() async {
    if (await support.exists()) await support.delete(recursive: true);
  });

  Future<CoreLibraryManager> managerWithState({
    required String importedFile,
    required bool attempting,
  }) async {
    final backend = Directory('${support.path}/backend');
    await backend.create(recursive: true);
    await File('${backend.path}/$importedFile').writeAsString('native core');
    await File('${backend.path}/core_library.json').writeAsString(
      jsonEncode({
        'selected': true,
        'attempting': attempting,
        'importedFile': importedFile,
        'version': 'test-version',
      }),
    );
    return CoreLibraryManager(supportDirectory: () async => support);
  }

  test(
    'FRB and desktop media resolve the same selected library path',
    () async {
      final manager = await managerWithState(
        importedFile: 'imported-core.so',
        attempting: false,
      );

      await manager.prepareForStartup();

      expect(
        manager.activeImportedPath,
        '${support.path}/backend/imported-core.so',
      );
      expect(
        manager.resolveDesktopLibraryPath('/bundled/libfqapi_core.so'),
        manager.activeImportedPath,
      );
      expect(manager.currentState.source, CoreLibrarySource.imported);
    },
  );

  test('a healthy bundled fallback preserves the recovery notice', () async {
    final manager = await managerWithState(
      importedFile: 'crashing-core.dll',
      attempting: true,
    );

    await manager.prepareForStartup();
    await manager.markStartupHealthy();

    expect(manager.activeImportedPath, isNull);
    expect(manager.currentState.source, CoreLibrarySource.bundled);
    expect(manager.currentState.recoveryNotice, isTrue);
    expect(await manager.takeRecoveryNotice(), isTrue);
    expect(await manager.takeRecoveryNotice(), isFalse);
  });
}
