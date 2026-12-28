import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Hardware-backed secret vault for `GEMINI_API_KEY` and `GITHUB_PAT`.
///
/// On Android, uses the Android Keystore System via `RSA_ECB_OAEPwithSHA_256andMGF1Padding`
/// key wrapping + `AES_GCM_NoPadding` authenticated encryption.
/// On iOS/macOS, uses the native Keychain with `first_unlock_this_device`.
/// On Windows/Linux, uses Windows Credential Manager / libsecret.
///
/// Secrets are NEVER persisted in SharedPreferences, SQLite, or GitHub sync files.
class SecureStorageService {
  static const String _geminiApiKey = 'nutricut_gemini_api_key';
  static const String _githubPatKey = 'nutricut_github_pat';

  final FlutterSecureStorage _storage;

  SecureStorageService({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                resetOnError: true,
                keyCipherAlgorithm:
                    KeyCipherAlgorithm.RSA_ECB_OAEPwithSHA_256andMGF1Padding,
                storageCipherAlgorithm:
                    StorageCipherAlgorithm.AES_GCM_NoPadding,
                storageNamespace: 'nutricut_secure_vault',
              ),
              iOptions: IOSOptions(
                accessibility: KeychainAccessibility.first_unlock_this_device,
              ),
            );

  Future<String?> getGeminiApiKey() async {
    final value = await _storage.read(key: _geminiApiKey);
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  Future<void> saveGeminiApiKey(String key) async {
    final trimmed = key.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _geminiApiKey);
    } else {
      await _storage.write(key: _geminiApiKey, value: trimmed);
    }
  }

  Future<String?> getGithubPat() async {
    final value = await _storage.read(key: _githubPatKey);
    if (value == null || value.trim().isEmpty) return null;
    return value.trim();
  }

  Future<void> saveGithubPat(String token) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      await _storage.delete(key: _githubPatKey);
    } else {
      await _storage.write(key: _githubPatKey, value: trimmed);
    }
  }

  Future<bool> hasGeminiApiKey() async => (await getGeminiApiKey()) != null;
  Future<bool> hasGithubPat() async => (await getGithubPat()) != null;
}
