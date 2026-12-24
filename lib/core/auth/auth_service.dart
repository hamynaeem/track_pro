import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../api/api_client.dart';
import '../database/app_database.dart';

class AuthValidationException implements Exception {
  const AuthValidationException(this.message);
  final String message;

  @override
  String toString() => message;
}

abstract class SessionStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class SecureSessionStorage implements SessionStorage {
  const SecureSessionStorage([this._storage = const FlutterSecureStorage()]);
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class InMemorySessionStorage implements SessionStorage {
  final Map<String, String> _map = {};

  @override
  Future<String?> read(String key) async => _map[key];

  @override
  Future<void> write(String key, String value) async => _map[key] = value;

  @override
  Future<void> delete(String key) async => _map.remove(key);
}

class AuthService {
  AuthService({
    required this.db,
    SessionStorage? sessionStorage,
    this.apiClient,
  }) : _sessionStorage = sessionStorage ?? const SecureSessionStorage();

  final AppDatabase db;
  final SessionStorage _sessionStorage;
  final TrackProApiClient? apiClient;
  final Random _random = Random.secure();

  static const String _rememberedUserIdKey = 'trackpro_remembered_user_id';
  static const String _rememberedTokenKey = 'trackpro_remembered_session_token';
  static const int _pbkdf2Iterations = 60000;

  static String? validateFullName(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return 'Full name is required';
    if (trimmed.length < 2) return 'Full name must be at least 2 characters';
    if (trimmed.length > 80) return 'Full name is too long';
    return null;
  }

  static String normalizeUsername(String? value) {
    return (value ?? '')
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .trim()
        .replaceFirst(RegExp(r'^@+'), '')
        .trim();
  }

  static String normalizeEmail(String? value) {
    return (value ?? '')
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .trim()
        .toLowerCase();
  }

  static String? validateUsername(String? value) {
    final trimmed = normalizeUsername(value);
    if (trimmed.isEmpty) return 'Username is required';
    if (trimmed.length < 3) return 'Username must be at least 3 characters';
    if (trimmed.length > 32) return 'Username must be under 32 characters';
    if (!RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(trimmed)) {
      return 'Use only letters, numbers, dots, hyphens, or underscores';
    }
    return null;
  }

  static String? validateEmail(String? value) {
    final trimmed = normalizeEmail(value);
    if (trimmed.isEmpty) return 'Email address is required';
    final emailRegex = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]{2,}$');
    if (!emailRegex.hasMatch(trimmed)) {
      return 'Enter a valid email address';
    }
    return null;
  }

  static String? validatePassword(String? value) {
    final raw = (value ?? '').trim();
    if (raw.isEmpty) return 'Password is required';
    if (raw.length < 6) return 'Password must be at least 6 characters';
    if (!RegExp(r'[A-Za-z]').hasMatch(raw) || !RegExp(r'[0-9]').hasMatch(raw)) {
      return 'Password must contain at least one letter and one number';
    }
    return null;
  }

  Future<UserRow> signUp({
    required String fullName,
    required String username,
    required String email,
    required String password,
    required String confirmPassword,
    bool rememberSession = true,
  }) async {
    await db.initialize();
    final cleanFullName = fullName.trim();
    final cleanUsername = normalizeUsername(username);
    final cleanEmail = normalizeEmail(email);
    final cleanPassword = password.trim();
    final cleanConfirm = confirmPassword.trim();

    final nameErr = validateFullName(cleanFullName);
    if (nameErr != null) throw AuthValidationException(nameErr);
    final userErr = validateUsername(cleanUsername);
    if (userErr != null) throw AuthValidationException(userErr);
    final emailErr = validateEmail(cleanEmail);
    if (emailErr != null) throw AuthValidationException(emailErr);
    final passErr = validatePassword(cleanPassword);
    if (passErr != null) throw AuthValidationException(passErr);
    if (cleanPassword != cleanConfirm) {
      throw const AuthValidationException('Passwords do not match');
    }

    if (apiClient != null) {
      await apiClient!.loadBaseUrl();
      if (apiClient!.hasConfiguredServer) {
        try {
          await apiClient!.register(
            fullName: cleanFullName,
            email: cleanEmail,
            username: cleanUsername,
            password: cleanPassword,
          );
        } on ApiException catch (e) {
          throw AuthValidationException(e.message);
        }
      }
    }

    if (await db.isUsernameTaken(cleanUsername)) {
      throw const AuthValidationException('That username is already taken');
    }
    if (await db.isEmailTaken(cleanEmail)) {
      throw const AuthValidationException(
        'An account with this email already exists',
      );
    }

    final saltBytes = List<int>.generate(32, (_) => _random.nextInt(256));
    final hashBytes = await _derivePasswordHash(cleanPassword, saltBytes);
    const palette = [
      0xFF315C9F,
      0xFF2E7D6B,
      0xFF6A4C93,
      0xFFB55D3D,
      0xFF1E6F8E,
    ];
    final user = await db.createUser(
      fullName: cleanFullName,
      username: cleanUsername,
      email: cleanEmail,
      passwordHash: base64Url.encode(hashBytes),
      passwordSalt: base64Url.encode(saltBytes),
      avatarColor: palette[_random.nextInt(palette.length)],
    );

    if (rememberSession) {
      await _persistSession(user);
    } else {
      await clearPersistedSession();
    }
    return user;
  }

  Future<UserRow> login({
    required String usernameOrEmail,
    required String password,
    bool rememberSession = true,
  }) async {
    await db.initialize();
    final identifier = usernameOrEmail
        .replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '')
        .trim();
    if (identifier.isEmpty) {
      throw const AuthValidationException('Enter your username or email');
    }
    if (password.isEmpty) {
      throw const AuthValidationException('Enter your password');
    }

    if (apiClient != null) {
      await apiClient!.loadBaseUrl();
      if (apiClient!.hasConfiguredServer) {
        try {
          await apiClient!.login(
            usernameOrEmail: identifier,
            password: password,
          );
          final remoteUser = await apiClient!.me();
          final remoteEmail = (remoteUser['email'] as String? ?? identifier)
              .trim()
              .toLowerCase();
          final remoteUsername =
              (remoteUser['username'] as String? ?? remoteEmail.split('@').first)
                  .trim();
          final remoteFullName =
              (remoteUser['full_name'] as String? ?? remoteUsername).trim();

          var localUser = await db.findUserByUsernameOrEmail(remoteEmail);
          localUser ??= await db.findUserByUsernameOrEmail(remoteUsername);
          if (localUser == null) {
            final saltBytes = List<int>.generate(
              32,
              (_) => _random.nextInt(256),
            );
            final hashBytes = await _derivePasswordHash(password, saltBytes);
            localUser = await db.createUser(
              fullName: remoteFullName,
              username: remoteUsername,
              email: remoteEmail,
              passwordHash: base64Url.encode(hashBytes),
              passwordSalt: base64Url.encode(saltBytes),
            );
          }
          if (rememberSession) {
            await _persistSession(localUser);
          } else {
            await clearPersistedSession();
          }
          return localUser;
        } on ApiException catch (e) {
          throw AuthValidationException(e.message);
        }
      }
    }

    final candidates = await db.findUsersForLogin(identifier);
    if (candidates.isEmpty) {
      throw AuthValidationException(
        'No account found for "$identifier". Check your email/username or tap Sign Up.',
      );
    }

    final trimmedPassword = password.trim();
    UserRow? authenticatedUser;
    for (final candidate in candidates) {
      final salt = base64Url.decode(base64Url.normalize(candidate.passwordSalt));
      final expected = base64Url.decode(
        base64Url.normalize(candidate.passwordHash),
      );
      final actualExact = await _derivePasswordHash(password, salt);
      if (_constantTimeEquals(actualExact, expected)) {
        authenticatedUser = candidate;
        break;
      }
      if (trimmedPassword != password && trimmedPassword.isNotEmpty) {
        final actualTrimmed = await _derivePasswordHash(trimmedPassword, salt);
        if (_constantTimeEquals(actualTrimmed, expected)) {
          authenticatedUser = candidate;
          break;
        }
      }
    }

    if (authenticatedUser == null) {
      final primary = candidates.first;
      throw AuthValidationException(
        'Incorrect password for @${primary.username} (${primary.email}). Tap the eye icon to check capital letters.',
      );
    }

    if (rememberSession) {
      await _persistSession(authenticatedUser);
    } else {
      await clearPersistedSession();
    }
    return authenticatedUser;
  }

  Future<UserRow?> restoreRememberedSession() async {
    await db.initialize();
    final rawId = await _sessionStorage.read(_rememberedUserIdKey);
    final rawToken = await _sessionStorage.read(_rememberedTokenKey);
    if (rawId == null || rawToken == null || rawToken.isEmpty) return null;
    final userId = int.tryParse(rawId);
    if (userId == null) return null;
    final user = await db.findUserById(userId);
    if (user == null) {
      await clearPersistedSession();
      return null;
    }
    final expectedToken = await _computeSessionFingerprint(user);
    if (!_constantTimeEquals(
      utf8.encode(rawToken),
      utf8.encode(expectedToken),
    )) {
      await clearPersistedSession();
      return null;
    }
    return user;
  }

  Future<void> logout() async {
    if (apiClient != null) {
      await apiClient!.loadBaseUrl();
      if (apiClient!.hasConfiguredServer) {
        try {
          await apiClient!.logout();
        } catch (_) {
          await apiClient!.clearToken();
        }
      }
    }
    await clearPersistedSession();
  }

  Future<void> requestPasswordReset(String email) async {
    final err = validateEmail(email);
    if (err != null) throw AuthValidationException(err);
    final client = apiClient;
    if (client == null) {
      throw const AuthValidationException(
        'Backend API client is not configured.',
      );
    }
    await client.loadBaseUrl();
    if (!client.hasConfiguredServer) {
      throw const AuthValidationException(
        'No backend server URL configured. Set your FastAPI HTTPS URL in Server Settings to send password reset emails.',
      );
    }
    try {
      await client.forgotPassword(email: normalizeEmail(email));
    } on ApiException catch (e) {
      throw AuthValidationException(e.message);
    }
  }

  Future<void> resetPasswordWithToken({
    required String email,
    required String token,
    required String newPassword,
    required String confirmPassword,
  }) async {
    final emailErr = validateEmail(email);
    if (emailErr != null) throw AuthValidationException(emailErr);
    if (token.trim().isEmpty) {
      throw const AuthValidationException('Verification/reset code is required');
    }
    final passErr = validatePassword(newPassword);
    if (passErr != null) throw AuthValidationException(passErr);
    if (newPassword.trim() != confirmPassword.trim()) {
      throw const AuthValidationException('Passwords do not match');
    }
    final client = apiClient;
    if (client == null) {
      throw const AuthValidationException(
        'Backend API client is not configured.',
      );
    }
    await client.loadBaseUrl();
    if (!client.hasConfiguredServer) {
      throw const AuthValidationException(
        'No backend server URL configured. Set your FastAPI HTTPS URL in Server Settings.',
      );
    }
    try {
      await client.resetPassword(
        email: normalizeEmail(email),
        token: token.trim(),
        newPassword: newPassword.trim(),
      );
    } on ApiException catch (e) {
      throw AuthValidationException(e.message);
    }
  }

  Future<void> verifyEmailWithToken({
    required String email,
    required String token,
  }) async {
    final emailErr = validateEmail(email);
    if (emailErr != null) throw AuthValidationException(emailErr);
    if (token.trim().isEmpty) {
      throw const AuthValidationException('Verification code is required');
    }
    final client = apiClient;
    if (client == null) {
      throw const AuthValidationException(
        'Backend API client is not configured.',
      );
    }
    await client.loadBaseUrl();
    if (!client.hasConfiguredServer) {
      throw const AuthValidationException(
        'No backend server URL configured. Set your FastAPI HTTPS URL in Server Settings.',
      );
    }
    try {
      await client.verifyEmail(
        email: normalizeEmail(email),
        token: token.trim(),
      );
    } on ApiException catch (e) {
      throw AuthValidationException(e.message);
    }
  }

  Future<List<Map<String, dynamic>>> listRegisteredDevices() async {
    final client = apiClient;
    if (client == null) return const [];
    await client.loadBaseUrl();
    if (!client.hasConfiguredServer) {
      throw const AuthValidationException(
        'Backend server URL is not configured. Connect your FastAPI server to view and manage multi-device sessions.',
      );
    }
    try {
      return await client.listDevices();
    } on ApiException catch (e) {
      throw AuthValidationException(e.message);
    }
  }

  Future<void> revokeDeviceSession(String deviceId) async {
    final client = apiClient;
    if (client == null) return;
    await client.loadBaseUrl();
    if (!client.hasConfiguredServer) {
      throw const AuthValidationException(
        'Backend server URL is not configured.',
      );
    }
    try {
      await client.revokeDevice(deviceId);
    } on ApiException catch (e) {
      throw AuthValidationException(e.message);
    }
  }

  Future<void> clearPersistedSession() async {
    await _sessionStorage.delete(_rememberedUserIdKey);
    await _sessionStorage.delete(_rememberedTokenKey);
  }

  Future<UserRow> updateProfile({
    required int userId,
    required String fullName,
    required String username,
    required String email,
    int? avatarColor,
  }) async {
    final nameErr = validateFullName(fullName);
    if (nameErr != null) throw AuthValidationException(nameErr);
    final userErr = validateUsername(username);
    if (userErr != null) throw AuthValidationException(userErr);
    final emailErr = validateEmail(email);
    if (emailErr != null) throw AuthValidationException(emailErr);

    if (await db.isUsernameTaken(username, excludeUserId: userId)) {
      throw const AuthValidationException('That username is already taken');
    }
    if (await db.isEmailTaken(email, excludeUserId: userId)) {
      throw const AuthValidationException('That email is already in use');
    }

    final updated = await db.updateUserProfile(
      userId: userId,
      fullName: fullName,
      username: username,
      email: email,
      avatarColor: avatarColor,
    );
    final remembered = await _sessionStorage.read(_rememberedUserIdKey);
    if (remembered == '$userId') {
      await _persistSession(updated);
    }
    return updated;
  }

  Future<void> changePassword({
    required int userId,
    required String currentPassword,
    required String newPassword,
    required String confirmPassword,
  }) async {
    final user = await db.findUserById(userId);
    if (user == null) {
      throw const AuthValidationException('Account no longer exists');
    }
    final salt = base64Url.decode(user.passwordSalt);
    final expected = base64Url.decode(user.passwordHash);
    final actual = await _derivePasswordHash(currentPassword, salt);
    if (!_constantTimeEquals(actual, expected)) {
      throw const AuthValidationException('Current password is incorrect');
    }
    final passErr = validatePassword(newPassword);
    if (passErr != null) throw AuthValidationException(passErr);
    if (newPassword != confirmPassword) {
      throw const AuthValidationException('New passwords do not match');
    }
    final newSalt = List<int>.generate(32, (_) => _random.nextInt(256));
    final newHash = await _derivePasswordHash(newPassword, newSalt);
    await db.updateUserPassword(
      userId: userId,
      passwordHash: base64Url.encode(newHash),
      passwordSalt: base64Url.encode(newSalt),
    );
    final updated = await db.findUserById(userId);
    final remembered = await _sessionStorage.read(_rememberedUserIdKey);
    if (updated != null && remembered == '$userId') {
      await _persistSession(updated);
    }
  }

  Future<void> _persistSession(UserRow user) async {
    final token = await _computeSessionFingerprint(user);
    await _sessionStorage.write(_rememberedUserIdKey, '${user.id}');
    await _sessionStorage.write(_rememberedTokenKey, token);
  }

  Future<String> _computeSessionFingerprint(UserRow user) async {
    final digest = await Sha256().hash(
      utf8.encode('${user.id}:${user.passwordHash}:${user.passwordSalt}'),
    );
    return base64Url.encode(digest.bytes);
  }

  Future<List<int>> _derivePasswordHash(String password, List<int> salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: 256,
    );
    final secretKey = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
    return secretKey.extractBytes();
  }

  bool _constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }
}
