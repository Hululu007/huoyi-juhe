import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

enum CoreLibrarySource { bundled, imported }

class CoreLibraryState {
  const CoreLibraryState({
    this.source = CoreLibrarySource.bundled,
    this.version,
    this.importedFileName,
    this.pendingRestart = false,
    this.recoveryNotice = false,
  });

  final CoreLibrarySource source;
  final String? version;
  final String? importedFileName;
  final bool pendingRestart;
  final bool recoveryNotice;

  bool get hasImportedCore => importedFileName != null;
}

/// Owns the selected core file and its startup recovery journal.
///
/// The selected import only becomes the active runtime after a fresh App
/// process starts. This keeps FRB and desktop media on the same library for
/// the entire lifetime of a process.
class CoreLibraryManager {
  CoreLibraryManager({Future<Directory> Function()? supportDirectory})
    : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  static final instance = CoreLibraryManager();

  static const _stateFileName = 'core_library.json';

  final Future<Directory> Function() _supportDirectory;
  final ValueNotifier<CoreLibraryState> state = ValueNotifier(
    const CoreLibraryState(),
  );

  Future<void>? _initializing;
  Directory? _backendDirectory;
  String? _activeImportedPath;
  bool _startupUsesImportedCore = false;
  bool _initialized = false;

  CoreLibraryState get currentState => state.value;
  String? get activeImportedPath => _activeImportedPath;
  bool get startupUsesImportedCore => _startupUsesImportedCore;

  /// Resolves the one desktop library path shared by FRB and media FFI.
  ///
  /// The process's runtime selection is frozen at startup. A newly staged
  /// import must not make desktop media load a different library while FRB is
  /// still using the bundled core.
  String resolveDesktopLibraryPath(String bundledPath) =>
      _activeImportedPath ?? bundledPath;

  Future<Directory> _backendDir() async {
    final existing = _backendDirectory;
    if (existing != null) return existing;
    final support = await _supportDirectory();
    final directory = Directory('${support.path}/backend');
    await directory.create(recursive: true);
    return _backendDirectory = directory;
  }

  Future<File> _stateFile() async =>
      File('${(await _backendDir()).path}/$_stateFileName');

  /// Selects and journals the core that will be used by this process.
  ///
  /// A journal left in `attempting` means the previous process did not finish
  /// the backend health check. In that case the import is disabled before the
  /// bundled core is initialized.
  Future<void> prepareForStartup() {
    if (_initialized) return Future<void>.value();
    return _initializing ??= _prepareForStartup().whenComplete(() {
      _initializing = null;
    });
  }

  Future<void> _prepareForStartup() async {
    var saved = await _readState();
    final importedName = saved['importedFile'] as String?;
    final selected = saved['selected'] == true && importedName != null;

    if (selected && saved['attempting'] == true) {
      await _deleteManagedFile(importedName);
      saved = {
        'selected': false,
        'attempting': false,
        'recoveryNotice': true,
        'version': saved['version'],
      };
      await _writeState(saved);
    } else if (selected) {
      final file = await _managedFile(importedName);
      if (await file.exists()) {
        _activeImportedPath = file.path;
        _startupUsesImportedCore = true;
        saved['attempting'] = true;
        await _writeState(saved);
      } else {
        saved = {
          'selected': false,
          'attempting': false,
          'recoveryNotice': true,
          'version': saved['version'],
        };
        await _writeState(saved);
      }
    }

    _publish(saved);
    _initialized = true;
  }

  /// Stores the reported version after FRB has completed its interface check.
  Future<void> recordVersion(String version) async {
    await prepareForStartup();
    final saved = await _readState();
    saved['version'] = version;
    await _writeState(saved);
    _publish(saved);
  }

  /// Commits the attempted import after the existing backend health check.
  Future<void> markStartupHealthy() async {
    await prepareForStartup();
    if (!_startupUsesImportedCore) return;
    final saved = await _readState();
    saved['attempting'] = false;
    saved['recoveryNotice'] = false;
    await _writeState(saved);
    _publish(saved);
  }

  /// Disables an import after its runtime initialization or health check fails.
  Future<void> rollBackImportedCore() async {
    await prepareForStartup();
    final saved = await _readState();
    final importedName = saved['importedFile'] as String?;
    saved
      ..['selected'] = false
      ..['attempting'] = false
      ..['recoveryNotice'] = true;
    await _writeState(saved);
    await _deleteManagedFile(importedName);
    _activeImportedPath = null;
    _startupUsesImportedCore = false;
    _publish(saved);
  }

  /// Returns and clears the one-time notice for a previous failed launch.
  Future<bool> takeRecoveryNotice() async {
    await prepareForStartup();
    final saved = await _readState();
    if (saved['recoveryNotice'] != true) return false;
    saved['recoveryNotice'] = false;
    await _writeState(saved);
    _publish(saved);
    return true;
  }

  Future<Map<String, dynamic>> _readState() async {
    try {
      final file = await _stateFile();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) return decoded;
    } on FileSystemException {
      // First launch or inaccessible app-private state uses the bundled core.
    } on FormatException {
      // A damaged journal must never select an unverified library.
    }
    return <String, dynamic>{'selected': false, 'attempting': false};
  }

  Future<void> _writeState(Map<String, dynamic> saved) async {
    final file = await _stateFile();
    final temporary = File('${file.path}.tmp');
    if (await temporary.exists()) await temporary.delete();
    await temporary.writeAsString(jsonEncode(saved), flush: true);
    await temporary.rename(file.path);
  }

  Future<File> _managedFile(String fileName) async {
    if (fileName.contains('/') || fileName.contains('\\')) {
      throw const FormatException('Invalid imported core path');
    }
    return File('${(await _backendDir()).path}/$fileName');
  }

  Future<void> _deleteManagedFile(String? fileName) async {
    if (fileName == null) return;
    try {
      final file = await _managedFile(fileName);
      if (await file.exists()) await file.delete();
    } on FileSystemException {
      // A library already mapped by the platform can remain until process exit.
    } on FormatException {
      // Ignore malformed paths from an invalid journal.
    }
  }

  void _publish(Map<String, dynamic> saved) {
    final importedName = saved['selected'] == true
        ? saved['importedFile'] as String?
        : null;
    state.value = CoreLibraryState(
      source: importedName == null
          ? CoreLibrarySource.bundled
          : CoreLibrarySource.imported,
      version: saved['version'] as String?,
      importedFileName: importedName,
      pendingRestart: importedName != null && !_startupUsesImportedCore,
      recoveryNotice: saved['recoveryNotice'] == true,
    );
  }
}
