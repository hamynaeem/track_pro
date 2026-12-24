import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ApiException implements Exception {
  ApiException(this.statusCode, this.message);
  final int statusCode;
  final String message;

  @override
  String toString() => 'ApiException($statusCode): $message';
}

class TrackProApiClient {
  TrackProApiClient({
    String? baseUrl,
    FlutterSecureStorage? storage,
  })  : _baseUrl = baseUrl ?? defaultBaseUrl,
        _storage = storage ?? const FlutterSecureStorage();

  /// Production deployments should use HTTPS (`https://your-domain.com`).
  static const String defaultBaseUrl = '';
  static const String _tokenKey = 'trackpro_jwt_access_token';
  static const String _refreshTokenKey = 'trackpro_jwt_refresh_token';
  static const String _deviceIdKey = 'trackpro_device_id';
  static const String _baseUrlKey = 'trackpro_api_base_url';

  String _baseUrl;
  final FlutterSecureStorage _storage;
  final HttpClient _http = HttpClient();

  String get baseUrl => _baseUrl;
  bool get hasConfiguredServer => _baseUrl.trim().isNotEmpty;

  Future<void> loadBaseUrl() async {
    try {
      final saved = await _storage.read(key: _baseUrlKey);
      if (saved != null && saved.isNotEmpty) {
        _baseUrl = saved;
      }
    } catch (_) {}
  }

  Future<void> setBaseUrl(String url) async {
    _baseUrl = url.trim().replaceAll(RegExp(r'/+$'), '');
    if (_baseUrl.isEmpty) {
      await _storage.delete(key: _baseUrlKey);
    } else {
      await _storage.write(key: _baseUrlKey, value: _baseUrl);
    }
  }

  Future<String?> getToken() => _storage.read(key: _tokenKey);

  Future<void> saveToken(String token) =>
      _storage.write(key: _tokenKey, value: token);

  Future<String?> getRefreshToken() => _storage.read(key: _refreshTokenKey);

  Future<void> saveRefreshToken(String token) =>
      _storage.write(key: _refreshTokenKey, value: token);

  Future<void> saveTokens({
    required String accessToken,
    String? refreshToken,
  }) async {
    await saveToken(accessToken);
    if (refreshToken != null && refreshToken.isNotEmpty) {
      await saveRefreshToken(refreshToken);
    }
  }

  Future<void> clearToken() async {
    await _storage.delete(key: _tokenKey);
    await _storage.delete(key: _refreshTokenKey);
  }

  /// Returns a persistent per-install device ID stored in FlutterSecureStorage.
  Future<String> getOrCreateDeviceId() async {
    final existing = await _storage.read(key: _deviceIdKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    final id = base64Url.encode(bytes).replaceAll('=', '');
    await _storage.write(key: _deviceIdKey, value: id);
    return id;
  }

  Future<dynamic> _request(
    String method,
    String path, {
    Map<String, dynamic>? body,
    bool auth = true,
    bool retryOnUnauthorized = true,
  }) async {
    if (!hasConfiguredServer) {
      throw ApiException(
        0,
        'Backend server URL is not configured. Set your FastAPI HTTPS URL in Server Settings.',
      );
    }
    final uri = Uri.parse('$_baseUrl$path');
    final req = await _http.openUrl(method, uri);
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');

    if (auth) {
      final token = await getToken();
      if (token != null && token.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      }
    }

    if (body != null) {
      req.add(utf8.encode(jsonEncode(body)));
    }

    final res = await req.close();
    final raw = await utf8.decoder.bind(res).join();
    if (res.statusCode == 401 && auth && retryOnUnauthorized) {
      final refreshed = await refreshAccessToken();
      if (refreshed) {
        return _request(
          method,
          path,
          body: body,
          auth: auth,
          retryOnUnauthorized: false,
        );
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      String detail = raw;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['detail'] != null) {
          detail = decoded['detail'].toString();
        }
      } catch (_) {}
      throw ApiException(res.statusCode, detail);
    }
    if (raw.isEmpty) return null;
    return jsonDecode(raw);
  }

  Future<Uint8List> _downloadBytes(String path) async {
    final uri = Uri.parse('$_baseUrl$path');
    final req = await _http.getUrl(uri);
    final token = await getToken();
    if (token != null && token.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }
    final res = await req.close();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(res.statusCode, 'Download failed');
    }
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  Future<dynamic> _uploadMultipart(
    String path, {
    required List<({String field, String filename, Uint8List bytes, String contentType})> files,
    Map<String, String>? fields,
  }) async {
    final boundary = '----TrackProBoundary${DateTime.now().microsecondsSinceEpoch}';
    final uri = Uri.parse('$_baseUrl$path');
    final req = await _http.postUrl(uri);
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'multipart/form-data; boundary=$boundary',
    );
    final token = await getToken();
    if (token != null && token.isNotEmpty) {
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
    }

    final body = BytesBuilder(copy: false);
    if (fields != null) {
      for (final entry in fields.entries) {
        body.add(utf8.encode('--$boundary\r\n'));
        body.add(utf8.encode('Content-Disposition: form-data; name="${entry.key}"\r\n\r\n'));
        body.add(utf8.encode('${entry.value}\r\n'));
      }
    }
    for (final f in files) {
      body.add(utf8.encode('--$boundary\r\n'));
      body.add(
        utf8.encode(
          'Content-Disposition: form-data; name="${f.field}"; filename="${f.filename}"\r\n'
          'Content-Type: ${f.contentType}\r\n\r\n',
        ),
      );
      body.add(f.bytes);
      body.add(utf8.encode('\r\n'));
    }
    body.add(utf8.encode('--$boundary--\r\n'));
    req.add(body.takeBytes());

    final res = await req.close();
    final raw = await utf8.decoder.bind(res).join();
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(res.statusCode, raw);
    }
    return raw.isEmpty ? null : jsonDecode(raw);
  }

  // --- Auth & Multi-Device Session Management ---
  Future<Map<String, dynamic>> register({
    required String fullName,
    required String email,
    required String username,
    required String password,
    String? deviceName,
  }) async {
    final deviceId = await getOrCreateDeviceId();
    final res = await _request(
      'POST',
      '/auth/register',
      body: {
        'full_name': fullName,
        'email': email,
        'username': username,
        'password': password,
        'device_id': deviceId,
        'device_name': deviceName ?? Platform.operatingSystem,
        'platform': Platform.operatingSystem,
      },
      auth: false,
    );
    final map = Map<String, dynamic>.from(res as Map);
    final accessToken = map['access_token'] as String?;
    final refreshToken = map['refresh_token'] as String?;
    if (accessToken != null && accessToken.isNotEmpty) {
      await saveTokens(accessToken: accessToken, refreshToken: refreshToken);
    }
    return map;
  }

  Future<Map<String, dynamic>> login({
    required String usernameOrEmail,
    required String password,
    String? deviceName,
  }) async {
    final deviceId = await getOrCreateDeviceId();
    final res = await _request(
      'POST',
      '/auth/login',
      body: {
        'username_or_email': usernameOrEmail,
        'password': password,
        'device_id': deviceId,
        'device_name': deviceName ?? Platform.operatingSystem,
        'platform': Platform.operatingSystem,
      },
      auth: false,
    );
    final map = Map<String, dynamic>.from(res as Map);
    final accessToken = map['access_token'] as String?;
    final refreshToken = map['refresh_token'] as String?;
    if (accessToken != null && accessToken.isNotEmpty) {
      await saveTokens(accessToken: accessToken, refreshToken: refreshToken);
    }
    return map;
  }

  Future<bool> refreshAccessToken() async {
    if (!hasConfiguredServer) return false;
    final refreshToken = await getRefreshToken();
    if (refreshToken == null || refreshToken.isEmpty) return false;
    try {
      final deviceId = await getOrCreateDeviceId();
      final res = await _request(
        'POST',
        '/auth/refresh',
        body: {
          'refresh_token': refreshToken,
          'device_id': deviceId,
        },
        auth: false,
        retryOnUnauthorized: false,
      );
      final map = Map<String, dynamic>.from(res as Map);
      final newAccess = map['access_token'] as String?;
      final newRefresh = map['refresh_token'] as String?;
      if (newAccess == null || newAccess.isEmpty) return false;
      await saveTokens(
        accessToken: newAccess,
        refreshToken: newRefresh ?? refreshToken,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> logout() async {
    try {
      if (hasConfiguredServer) {
        final refreshToken = await getRefreshToken();
        final deviceId = await getOrCreateDeviceId();
        await _request(
          'POST',
          '/auth/logout',
          body: {
            'refresh_token': refreshToken,
            'device_id': deviceId,
          },
          retryOnUnauthorized: false,
        );
      }
    } finally {
      await clearToken();
    }
  }

  Future<Map<String, dynamic>> verifyEmail({
    required String email,
    required String token,
  }) async {
    final res = await _request(
      'POST',
      '/auth/verify-email',
      body: {'email': email, 'token': token},
      auth: false,
    );
    return Map<String, dynamic>.from(res as Map? ?? const {});
  }

  Future<Map<String, dynamic>> forgotPassword({required String email}) async {
    final res = await _request(
      'POST',
      '/auth/forgot-password',
      body: {'email': email},
      auth: false,
    );
    return Map<String, dynamic>.from(res as Map? ?? const {});
  }

  Future<Map<String, dynamic>> resetPassword({
    required String email,
    required String token,
    required String newPassword,
  }) async {
    final res = await _request(
      'POST',
      '/auth/reset-password',
      body: {
        'email': email,
        'token': token,
        'new_password': newPassword,
      },
      auth: false,
    );
    return Map<String, dynamic>.from(res as Map? ?? const {});
  }

  Future<Map<String, dynamic>> me() async =>
      Map<String, dynamic>.from(await _request('GET', '/users/me') as Map);

  Future<List<Map<String, dynamic>>> listDevices() async {
    final raw = await _request('GET', '/devices');
    if (raw is List) {
      return raw
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }
    if (raw is Map && raw['devices'] is List) {
      return (raw['devices'] as List)
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList();
    }
    return const [];
  }

  Future<void> revokeDevice(String deviceId) async {
    await _request('DELETE', '/devices/${Uri.encodeComponent(deviceId)}');
  }

  // --- Folders & Categories ---
  Future<List<dynamic>> listFolders() async => await _request('GET', '/api/folders');
  Future<Map<String, dynamic>> createFolder(String name, {int? parentId}) async =>
      Map<String, dynamic>.from(await _request('POST', '/api/folders', body: {
        'name': name,
        'parent_id': parentId,
      }));
  Future<void> deleteFolder(int id) async => await _request('DELETE', '/api/folders/$id');

  Future<List<dynamic>> listCategories({String? type}) async {
    final q = type != null ? '?type=$type' : '';
    return await _request('GET', '/api/categories$q');
  }

  // --- Files & Scanned Documents ---
  Future<List<dynamic>> uploadFiles(
    List<({String filename, Uint8List bytes, String contentType})> files, {
    int? folderId,
    String category = 'Other',
    bool isImport = false,
  }) async {
    final path = isImport ? '/api/files/import' : '/api/files/upload';
    return await _uploadMultipart(
      path,
      files: files
          .map((f) => (field: 'files', filename: f.filename, bytes: f.bytes, contentType: f.contentType))
          .toList(),
      fields: {
        'category': category,
        if (folderId != null) 'folder_id': folderId.toString(),
      },
    );
  }

  Future<List<dynamic>> uploadScannedDocuments(
    List<({String filename, Uint8List bytes, String contentType})> files, {
    int? folderId,
    String category = 'Scanned',
  }) async {
    return await _uploadMultipart(
      '/api/documents/upload',
      files: files
          .map((f) => (field: 'files', filename: f.filename, bytes: f.bytes, contentType: f.contentType))
          .toList(),
      fields: {
        'category': category,
        if (folderId != null) 'folder_id': folderId.toString(),
      },
    );
  }

  Future<Map<String, dynamic>> listFiles({String? search, String? category, int? folderId}) async {
    final params = <String>[];
    if (search != null && search.isNotEmpty) params.add('search=${Uri.encodeQueryComponent(search)}');
    if (category != null && category.isNotEmpty) params.add('category=${Uri.encodeQueryComponent(category)}');
    if (folderId != null) params.add('folder_id=$folderId');
    final q = params.isEmpty ? '' : '?${params.join('&')}';
    return Map<String, dynamic>.from(await _request('GET', '/api/files$q'));
  }

  Future<Uint8List> downloadFile(int id) => _downloadBytes('/api/files/$id/download');
  Future<void> deleteFile(int id) async => await _request('DELETE', '/api/files/$id');

  // --- Password Vault ---
  Future<List<dynamic>> listVaultEntries({String? search, String? category}) async {
    final params = <String>[];
    if (search != null && search.isNotEmpty) params.add('search=${Uri.encodeQueryComponent(search)}');
    if (category != null && category.isNotEmpty) params.add('category=${Uri.encodeQueryComponent(category)}');
    final q = params.isEmpty ? '' : '?${params.join('&')}';
    return await _request('GET', '/api/vault$q');
  }

  Future<Map<String, dynamic>> getVaultEntry(int id) async =>
      Map<String, dynamic>.from(await _request('GET', '/api/vault/$id'));

  Future<Map<String, dynamic>> createVaultEntry(Map<String, dynamic> payload) async =>
      Map<String, dynamic>.from(await _request('POST', '/api/vault', body: payload));

  Future<Map<String, dynamic>> updateVaultEntry(int id, Map<String, dynamic> payload) async =>
      Map<String, dynamic>.from(await _request('PUT', '/api/vault/$id', body: payload));

  Future<void> deleteVaultEntry(int id) async => await _request('DELETE', '/api/vault/$id');

  Future<String> generatePassword({int length = 16}) async {
    final res = await _request('POST', '/api/vault/generate-password', body: {'length': length});
    return res['password'] as String;
  }

  // --- Backup & Restore ---
  Future<Map<String, dynamic>> createBackup() async =>
      Map<String, dynamic>.from(await _request('POST', '/api/backup/create'));

  Future<List<dynamic>> listBackups() async => await _request('GET', '/api/backup');

  Future<Uint8List> downloadBackup(int id) => _downloadBytes('/api/backup/$id/download');

  Future<Map<String, dynamic>> restoreBackup(Uint8List zipBytes, {bool replaceExisting = false}) async {
    return Map<String, dynamic>.from(
      await _uploadMultipart(
        '/api/backup/restore',
        files: [(field: 'file', filename: 'backup.zip', bytes: zipBytes, contentType: 'application/zip')],
        fields: {'replace_existing': replaceExisting.toString()},
      ),
    );
  }
}
