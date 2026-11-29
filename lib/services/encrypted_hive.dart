import 'dart:io';

import 'package:hive_ce/hive.dart';

import 'app_log.dart';
import 'secure_key_provider.dart';

/// Opens every Hive box encrypted (hive_ce, AES-256 `HiveAesCipher`).
///
/// Layout: the encrypted box lives at `<name>_enc`; the legacy plaintext box
/// at `<name>` is only ever read for migration. Migration is crash-safe:
/// copy the legacy entries into the encrypted box (merging keys the
/// encrypted box is still missing after a crash), and only then delete the
/// legacy box. A crash mid-migration leaves the legacy box in place, so the
/// next launch retries instead of losing records.
///
/// Key loss: when secure storage returns a key that cannot open an existing
/// encrypted box (Keystore wiped, entry replaced), the unreadable box files
/// are renamed to `<name>.unreadable-<timestamp>` and kept for recovery, and
/// a fresh empty box is opened — treated as empty, never silently downgraded
/// to plaintext. Callers that must never write plaintext pass
/// [requireEncryption]: when no key can be obtained at all (secure storage
/// unavailable) they fail closed instead of opening the legacy box.
///
/// The plaintext fallback is only for "no key *and* no encrypted box yet".
/// Finding an encrypted box with no available key also fails closed (see
/// [openBox]): opening the legacy box there would hide existing records
/// behind an empty one and write plaintext beside them.
class EncryptedHive {
  EncryptedHive._();

  /// Name of the encrypted box for a legacy box [name].
  static String encryptedBoxName(String name) => '${name}_enc';

  static bool isBoxOpen(HiveInterface hive, String name) =>
      hive.isBoxOpen(encryptedBoxName(name)) || hive.isBoxOpen(name);

  /// Whether the encrypted box is already on disk.
  ///
  /// Mirrors hive's own layout (`<homePath>/<lowercased name>.hive`, or its
  /// `.hivec`/`.lock` siblings) but is **synchronous on purpose**: this runs
  /// while local data is being initialized, and widget tests drive that inside
  /// a fake-async zone, where a real async file probe never completes
  /// (CRIT-014 in docs/规范/踩坑判据.md).
  static bool _encryptedBoxOnDisk(String encName, [String? path]) {
    if (Hive.isBoxOpen(encName)) return true;
    final base = _boxFileBase(encName, path);
    if (base == null) return false;
    return File('$base.hive').existsSync() ||
        File('$base.hivec').existsSync() ||
        File('$base.lock').existsSync();
  }

  /// `<homePath>/<lowercased name>`, the base of a box's on-disk files:
  /// `<base>.hive` plus optional `.hivec` / `.lock` siblings
  /// (hive_ce `BackendManager`). [path] overrides the global home path
  /// for boxes opened at a custom location.
  static String? _boxFileBase(String name, [String? pathOverride]) {
    // `Hive` is typed as `HiveInterface`, which exposes no path accessor; the
    // concrete implementation that the global always is carries `homePath`.
    final home =
        pathOverride ?? ((Hive as dynamic).homePath as String?);
    if (home == null || home.isEmpty) return null;
    final delimiter = Platform.isWindows ? '\\' : '/';
    return '$home$delimiter${name.toLowerCase()}';
  }

  /// Renames every on-disk file of [encName] to
  /// `<base>.unreadable-<timestamp><extension>`, so Hive no longer sees the
  /// unreadable box while its ciphertext stays on disk for recovery.
  ///
  /// Never deletes. A rename that fails bubbles up (leaving the box as it
  /// was), so an I/O error can never be mistaken for a wiped box. Synchronous
  /// on purpose, like [_encryptedBoxOnDisk]: this can run inside a widget
  /// test's fake-async zone, where real async file operations never complete.
  static List<File> _quarantineUnreadableBox(String encName, [String? path]) {
    final base = _boxFileBase(encName, path);
    if (base == null) return const [];
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final preserved = <File>[];
    for (final extension in const ['.hive', '.hivec', '.lock']) {
      final file = File('$base$extension');
      if (!file.existsSync()) continue;
      final target = File('$base.unreadable-$stamp$extension');
      file.renameSync(target.path);
      preserved.add(target);
    }
    return preserved;
  }

  /// Directory holding throwaway boxes for the degraded session when
  /// the real encrypted boxes cannot be opened (see the fail-closed
  /// branches in [openBox]): stores open same-named plain boxes here so
  /// the app stays usable for the session without touching the real
  /// files. Lives under the Hive home so it shares the volume and is
  /// cleaned up by the owning store once a real open succeeds again.
  static Future<Directory> degradedFallbackDir({
    bool create = true,
    String? segment,
  }) async {
    final home = (Hive as dynamic).homePath as String?;
    if (home == null || home.isEmpty) {
      throw StateError('Hive 尚未初始化，无法定位降级目录');
    }
    var path = '$home${Platform.pathSeparator}degraded_fallback';
    if (segment != null) path = '$path${Platform.pathSeparator}$segment';
    final dir = Directory(path);
    if (create) await dir.create(recursive: true);
    return dir;
  }

  /// The open box, preferring the encrypted one. Callers must check
  /// [isBoxOpen] first.
  static Box<E> box<E>(HiveInterface hive, String name) =>
      hive.isBoxOpen(encryptedBoxName(name))
      ? hive.box<E>(encryptedBoxName(name))
      : hive.box<E>(name);

  static Future<Box<E>> openBox<E>(
    HiveInterface hive,
    String name, {
    SecureKeyProvider? keys,
    bool requireEncryption = false,
    CompactionStrategy? compactionStrategy,

    /// Custom on-disk directory for this box; null keeps the global
    /// Hive home path. Only the m3u export db uses a custom path
    /// (the public 火蚁聚合 folder).
    String? path,
  }) async {
    // hive_ce's openBox takes a non-nullable compaction strategy (its
    // default is internal, so reproduce it here: compact once 15% of the
    // entries and at least 60 entries have been deleted).
    final strategy =
        compactionStrategy ??
        (int entries, int deleted) => deleted > 60 && deleted / entries > 0.15;
    final encName = encryptedBoxName(name);
    if (hive.isBoxOpen(encName)) return hive.box<E>(encName);

    final key = await (keys ?? SecureKeyProvider.instance).getOrCreateKey();
    if (key == null) {
      if (requireEncryption) {
        throw StateError('加密密钥不可用，拒绝以明文打开 $name');
      }
      // An encrypted box already on disk means an earlier session did have a
      // key and the data is still there. Degrading to the legacy plaintext box
      // in that case shows an empty library, hides the real records, and starts
      // writing in parallel beside them - so fail closed instead. Callers sit
      // under a retryable bootstrap, so the user can retry once the key is
      // available and nothing is lost.
      if (_encryptedBoxOnDisk(encName, path)) {
        throw StateError('加密密钥不可用，而 $encName 已存在，拒绝以明文回落');
      }
      // Degraded path (tests, a first run before any key existed, a broken
      // Keystore with no encrypted data yet): plaintext legacy box, so the app
      // keeps working. Never used when a key is available.
      return hive.openBox<E>(
        name,
        compactionStrategy: strategy,
        path: path,
      );
    }

    final cipher = HiveAesCipher(key);
    if (await hive.boxExists(encName, path: path)) {
      try {
        final box = await hive.openBox<E>(
          encName,
          encryptionCipher: cipher,
          compactionStrategy: strategy,
          path: path,
        );
        await _reconcileLegacy(hive, name, box, path);
        return box;
      } on HiveError catch (e) {
        if (!_looksLikeDecryptionFailure(e)) rethrow;
        // Key lost or encrypted file corrupt. Secure storage can transiently
        // answer with a key that no longer matches (entry wiped or replaced);
        // deleting the box would turn that hiccup into permanent data loss.
        // Move the unreadable files out of Hive's lookup names instead, keep
        // them for recovery, then continue with a fresh empty box.
        final preserved = _quarantineUnreadableBox(encName, path);
        if (preserved.isEmpty) {
          AppLog.w('hive', '加密箱 $encName 无法解密，且未找到可保留的箱文件');
        } else {
          final names = preserved
              .map((file) => file.uri.pathSegments.last)
              .join('、');
          AppLog.w('hive', '加密箱 $encName 无法解密，原文件已保留：$names');
        }
      }
    }

    if (await hive.boxExists(name, path: path)) {
      final legacy = await hive.openBox<E>(name, path: path);
      final entries = <dynamic, dynamic>{};
      for (final legacyKey in legacy.keys) {
        entries[legacyKey] = legacy.get(legacyKey);
      }
      await legacy.close();
      final box = await hive.openBox<E>(
        encName,
        encryptionCipher: cipher,
        compactionStrategy: strategy,
        path: path,
      );
      if (entries.isNotEmpty) {
        await box.putAll(Map<dynamic, E>.from(entries));
      }
      await _reconcileLegacy(hive, name, box, path);
      return box;
    }

    return hive.openBox<E>(
      encName,
      encryptionCipher: cipher,
      compactionStrategy: strategy,
      path: path,
    );
  }

  /// Lazy variant of [openBox] for large chapter bodies.
  ///
  /// Values are decrypted on demand, so migration can inspect keys and copy
  /// records without loading every chapter body into memory at once.
  static Future<LazyBox<E>> openLazyBox<E>(
    HiveInterface hive,
    String name, {
    SecureKeyProvider? keys,
    bool requireEncryption = false,
    CompactionStrategy? compactionStrategy,
  }) async {
    final strategy =
        compactionStrategy ??
        (int entries, int deleted) => deleted > 60 && deleted / entries > 0.15;
    final encName = encryptedBoxName(name);
    if (hive.isBoxOpen(encName)) return hive.lazyBox<E>(encName);

    final key = await (keys ?? SecureKeyProvider.instance).getOrCreateKey();
    if (key == null) {
      if (requireEncryption) {
        throw StateError('加密密钥不可用，拒绝以明文打开 $name');
      }
      if (_encryptedBoxOnDisk(encName)) {
        throw StateError('加密密钥不可用，而 $encName 已存在，拒绝以明文回落');
      }
      return hive.openLazyBox<E>(name, compactionStrategy: strategy);
    }

    final cipher = HiveAesCipher(key);
    LazyBox<E>? box;
    if (await hive.boxExists(encName)) {
      try {
        box = await hive.openLazyBox<E>(
          encName,
          encryptionCipher: cipher,
          compactionStrategy: strategy,
        );
      } on HiveError catch (e) {
        if (!_looksLikeDecryptionFailure(e)) rethrow;
        final preserved = _quarantineUnreadableBox(encName);
        if (preserved.isEmpty) {
          AppLog.w('hive', '加密箱 $encName 无法解密，且未找到可保留的箱文件');
        } else {
          final names = preserved
              .map((file) => file.uri.pathSegments.last)
              .join('、');
          AppLog.w('hive', '加密箱 $encName 无法解密，原文件已保留：$names');
        }
      }
    }

    box ??= await hive.openLazyBox<E>(
      encName,
      encryptionCipher: cipher,
      compactionStrategy: strategy,
    );
    try {
      await _reconcileLegacyLazy(hive, name, box);
      return box;
    } catch (_) {
      await box.close();
      rethrow;
    }
  }

  static Future<void> _reconcileLegacyLazy<E>(
    HiveInterface hive,
    String name,
    LazyBox<E> encrypted,
  ) async {
    if (!await hive.boxExists(name)) return;
    final legacy = await hive.openLazyBox<E>(name);
    try {
      final missing = <dynamic, E>{};
      for (final key in legacy.keys) {
        if (!encrypted.containsKey(key)) {
          missing[key] = await legacy.get(key) as E;
        }
        if (missing.length >= 64) {
          await encrypted.putAll(missing);
          missing.clear();
        }
      }
      if (missing.isNotEmpty) {
        await encrypted.putAll(missing);
      }
      await encrypted.flush();
    } finally {
      await legacy.close();
    }
    await hive.deleteBoxFromDisk(name);
  }

  /// Reconciles a leftover legacy box with the encrypted box.
  ///
  /// A crash between the copy and the delete can leave a partial encrypted
  /// box next to the full legacy box. Missing keys are copied from the
  /// legacy box (never overwriting: a key already present in the encrypted
  /// box may hold a newer write from after the migration started). Once
  /// every legacy key is present in the encrypted box, the legacy box is
  /// deleted; otherwise it is kept so the next launch can retry.
  static Future<void> _reconcileLegacy<E>(
    HiveInterface hive,
    String name,
    Box<E> encrypted, [
    String? path,
  ]) async {
    if (!await hive.boxExists(name, path: path)) return;
    final legacy = await hive.openBox<E>(name, path: path);
    try {
      final missing = <dynamic, dynamic>{};
      for (final key in legacy.keys) {
        if (!encrypted.containsKey(key)) {
          missing[key] = legacy.get(key);
        }
      }
      if (missing.isNotEmpty) {
        await encrypted.putAll(Map<dynamic, E>.from(missing));
      }
    } finally {
      await legacy.close();
    }
    await hive.deleteBoxFromDisk(name, path: path);
  }

  /// Only decryption failures may delete an encrypted box. Anything else
  /// (Hive not initialized, I/O errors) is rethrown so a transient failure
  /// can never look like a lost key and wipe user data.
  static bool _looksLikeDecryptionFailure(HiveError error) {
    final message = error.message.toLowerCase();
    return const [
      'checksum',
      'decrypt',
      'cipher',
      'corrupt',
      'authentication',
      'wrong key',
      'invalid key',
      'bad key',
      'tag mismatch',
      'mac mismatch',
    ].any(message.contains);
  }
}
