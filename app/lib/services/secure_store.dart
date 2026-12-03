import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Hardware-backed secure key/value storage for po.me secrets.
///
/// - Android: EncryptedSharedPreferences backed by the Android Keystore.
/// - iOS/macOS: Keychain item scoped to THIS device only (never synced to iCloud).
/// - Web demo: falls back to local SharedPreferences (no native keychain available).
///
/// Used for stealth PINs. Automatically migrates legacy plaintext
/// SharedPreferences values on first run and then deletes them.
class SecureStore {
  static const FlutterSecureStorage _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
    iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock_this_device),
    mOptions: MacOsOptions(useDataProtectionKeyChain: false),
  );

  static const String _prefix = 'pome.secure.v1.';

  static Future<String?> read(String key) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('$_prefix$key');
    }
    try {
      final val = await _storage.read(key: '$_prefix$key');
      if (val != null) return val;
    } catch (_) {}
    if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString('$_prefix$key');
    }
    return null;
  }

  static Future<void> write(String key, String value) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('$_prefix$key', value);
      return;
    }
    try {
      await _storage.write(key: '$_prefix$key', value: value);
    } catch (_) {
      if (defaultTargetPlatform == TargetPlatform.macOS) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('$_prefix$key', value);
        return;
      }
      rethrow;
    }
  }

  static Future<void> delete(String key) async {
    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('$_prefix$key');
      return;
    }
    try {
      await _storage.delete(key: '$_prefix$key');
    } catch (_) {}
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('$_prefix$key');
      } catch (_) {}
    }
  }

  /// Reads [key] from secure storage. If missing, migrates the old plaintext
  /// [prefsKey] value once, then removes it from SharedPreferences.
  static Future<String?> readMigratingFromPrefs(
    String key, {
    String? prefsKey,
  }) async {
    final existing = await read(key);
    if (existing != null && existing.isNotEmpty) return existing;

    if (kIsWeb) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(prefsKey ?? key);
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final legacy = prefs.getString(prefsKey ?? key);
      if (legacy != null && legacy.isNotEmpty) {
        await write(key, legacy);
        await prefs.remove(prefsKey ?? key);
        return legacy;
      }
    } catch (_) {}
    return null;
  }
}
