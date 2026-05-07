import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// macOS에서 Keychain 접근 불가 시 SharedPreferences로 폴백하는 스토리지
class SecureStorageHelper {
  static final SecureStorageHelper _instance = SecureStorageHelper._();
  static SecureStorageHelper get instance => _instance;
  factory SecureStorageHelper() => _instance;
  SecureStorageHelper._();

  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage(
    mOptions: MacOsOptions(useDataProtectionKeyChain: true),
  );

  bool get _useFallback =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  Future<void> write({required String key, required String? value}) async {
    if (_useFallback) {
      final prefs = await SharedPreferences.getInstance();
      if (value != null) {
        await prefs.setString(key, value);
      } else {
        await prefs.remove(key);
      }
    } else {
      await _secureStorage.write(key: key, value: value);
    }
  }

  Future<String?> read({required String key}) async {
    if (_useFallback) {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } else {
      return await _secureStorage.read(key: key);
    }
  }

  Future<void> delete({required String key}) async {
    if (_useFallback) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(key);
    } else {
      await _secureStorage.delete(key: key);
    }
  }

  Future<void> deleteAll() async {
    if (_useFallback) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
    } else {
      await _secureStorage.deleteAll();
    }
  }
}
