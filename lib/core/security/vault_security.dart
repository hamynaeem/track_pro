import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class VaultSecurity {
  VaultSecurity() : _storage = const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  final _random = Random.secure();
  List<int>? _masterKey;

  bool get isUnlocked => _masterKey != null;
  List<int>? get masterKey => _masterKey == null ? null : List<int>.unmodifiable(_masterKey!);

  Future<bool> hasPin() async =>
      await _storage.read(key: 'private_vault_pin_salt') != null &&
      await _storage.read(key: 'private_vault_pin_verifier') != null;

  Future<void> createPin(String pin) async {
    final salt = List<int>.generate(32, (_) => _random.nextInt(256));
    final key = await _deriveArgon2id(pin, salt);
    final verifier = await _deriveArgon2id(base64Url.encode(key), salt);
    await _storage.write(key: 'private_vault_pin_salt', value: base64Url.encode(salt));
    await _storage.write(key: 'private_vault_pin_verifier', value: base64Url.encode(verifier));
    _masterKey = key;
  }

  Future<bool> unlockWithPin(String pin) async {
    final saltText = await _storage.read(key: 'private_vault_pin_salt');
    final verifierText = await _storage.read(key: 'private_vault_pin_verifier');
    if (saltText == null || verifierText == null) return false;
    final salt = base64Url.decode(saltText);
    final expected = base64Url.decode(verifierText);
    final key = await _deriveArgon2id(pin, salt);
    final actual = await _deriveArgon2id(base64Url.encode(key), salt);
    if (!_constantTimeEquals(actual, expected)) {
      _masterKey = null;
      return false;
    }
    _masterKey = key;
    return true;
  }

  Future<bool> changePin(String oldPin, String newPin) async {
    if (!await unlockWithPin(oldPin)) return false;
    await createPin(newPin);
    return true;
  }

  void lock() => _masterKey = null;

  Future<List<int>> deriveBackupKey(String password, List<int> salt) async =>
      _deriveArgon2id(password, salt);

  Future<String> encryptText(String plainText) async {
    final key = _masterKey;
    if (key == null) throw StateError('Vault is locked');
    final nonce = List<int>.generate(12, (_) => _random.nextInt(256));
    final box = await AesGcm.with256bits().encrypt(
      utf8.encode(plainText),
      secretKey: SecretKey(key),
      nonce: nonce,
    );
    return base64Url.encode([
      ...nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }

  Future<String> decryptText(String encryptedText) async {
    final key = _masterKey;
    if (key == null) throw StateError('Vault is locked');
    final bytes = base64Url.decode(encryptedText);
    if (bytes.length < 28) throw const FormatException('Invalid encrypted value');
    final nonce = bytes.sublist(0, 12);
    final cipherText = bytes.sublist(12, bytes.length - 16);
    final mac = bytes.sublist(bytes.length - 16);
    final clear = await AesGcm.with256bits().decrypt(
      SecretBox(cipherText, nonce: nonce, mac: Mac(mac)),
      secretKey: SecretKey(key),
    );
    return utf8.decode(clear);
  }

  Future<List<int>> _deriveArgon2id(String password, List<int> salt) async {
    final algorithm = Argon2id(
      parallelism: 2,
      memory: 64 * 1024,
      iterations: 3,
      hashLength: 32,
    );
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return key.extractBytes();
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var difference = 0;
    for (var i = 0; i < a.length; i++) {
      difference |= a[i] ^ b[i];
    }
    return difference == 0;
  }
}
