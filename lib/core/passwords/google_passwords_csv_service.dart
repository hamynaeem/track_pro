import '../database/app_database.dart';
import '../security/vault_security.dart';
import '../services/native_bridge_service.dart';

class GooglePasswordCsvRecord {
  const GooglePasswordCsvRecord({
    required this.name,
    required this.url,
    required this.username,
    required this.password,
    this.note = '',
  });

  final String name;
  final String url;
  final String username;
  final String password;
  final String note;
}

class GoogleCsvImportSummary {
  const GoogleCsvImportSummary({
    required this.importedCount,
    required this.skippedDuplicates,
    required this.skippedInvalidRows,
  });

  final int importedCount;
  final int skippedDuplicates;
  final int skippedInvalidRows;
}

class GooglePasswordsCsvService {
  const GooglePasswordsCsvService();

  /// Extracts an Android package name from Google Password Manager app URIs
  /// such as `android://hash@com.instagram.android/` or `android://com.whatsapp`.
  static String? extractAndroidPackage(String urlOrName) {
    final trimmed = urlOrName.trim();
    if (!trimmed.toLowerCase().startsWith('android://')) {
      return null;
    }
    var rest = trimmed.substring('android://'.length);
    if (rest.contains('@')) {
      rest = rest.split('@').last;
    }
    rest = rest.split('/').first.split('?').first.trim();
    if (rest.isEmpty || !rest.contains('.')) return null;
    return rest;
  }

  /// Derives a clean display name when Google CSV `name` is empty or is a raw
  /// package name / URL.
  static String deriveDisplayTitle({
    required String rawName,
    required String rawUrl,
    Map<String, InstalledAppInfo> appsByPackage = const {},
  }) {
    final pkgFromUrl = extractAndroidPackage(rawUrl);
    if (pkgFromUrl != null) {
      final matchedApp = appsByPackage[pkgFromUrl.toLowerCase()];
      if (matchedApp != null && matchedApp.appName.trim().isNotEmpty) {
        return matchedApp.appName.trim();
      }
    }
    final cleanName = rawName.trim();
    if (cleanName.isNotEmpty) {
      final matchedByPkgName = appsByPackage[cleanName.toLowerCase()];
      if (matchedByPkgName != null &&
          matchedByPkgName.appName.trim().isNotEmpty) {
        return matchedByPkgName.appName.trim();
      }
      if (!cleanName.toLowerCase().startsWith('android://')) {
        return cleanName;
      }
    }
    if (pkgFromUrl != null) {
      return pkgFromUrl;
    }
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri != null && uri.host.isNotEmpty) {
      return uri.host.replaceFirst(RegExp(r'^www\.', caseSensitive: false), '');
    }
    return rawUrl.trim().isNotEmpty ? rawUrl.trim() : 'Saved Credential';
  }

  /// Full RFC 4180 CSV parser supporting UTF-8 BOM, quoted fields, escaped `""`,
  /// commas inside quotes, and multi-line notes (`\r\n` / `\n`).
  static List<List<String>> parseCsvRows(String content) {
    final text = content.startsWith('\uFEFF') ? content.substring(1) : content;
    final rows = <List<String>>[];
    var currentRow = <String>[];
    final field = StringBuffer();
    var inQuotes = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inQuotes) {
        if (ch == '"') {
          if (i + 1 < text.length && text[i + 1] == '"') {
            field.write('"');
            i++;
          } else {
            inQuotes = false;
          }
        } else {
          field.write(ch);
        }
      } else {
        if (ch == '"') {
          inQuotes = true;
        } else if (ch == ',') {
          currentRow.add(field.toString());
          field.clear();
        } else if (ch == '\r') {
          if (i + 1 < text.length && text[i + 1] == '\n') {
            i++;
          }
          currentRow.add(field.toString());
          field.clear();
          if (currentRow.length > 1 || currentRow.first.trim().isNotEmpty) {
            rows.add(currentRow);
          }
          currentRow = <String>[];
        } else if (ch == '\n') {
          currentRow.add(field.toString());
          field.clear();
          if (currentRow.length > 1 || currentRow.first.trim().isNotEmpty) {
            rows.add(currentRow);
          }
          currentRow = <String>[];
        } else {
          field.write(ch);
        }
      }
    }

    if (field.isNotEmpty || currentRow.isNotEmpty) {
      currentRow.add(field.toString());
      if (currentRow.length > 1 || currentRow.first.trim().isNotEmpty) {
        rows.add(currentRow);
      }
    }
    return rows;
  }

  /// Parses Google Password Manager / Chrome CSV (`name,url,username,password,note`).
  static List<GooglePasswordCsvRecord> parseGoogleCsv(
    String csvContent, {
    List<InstalledAppInfo> installedApps = const [],
  }) {
    final rows = parseCsvRows(csvContent);
    if (rows.isEmpty) return const [];

    final appsByPkg = <String, InstalledAppInfo>{
      for (final app in installedApps) app.packageName.toLowerCase(): app,
    };

    final headerCandidate = rows.first
        .map((c) => c.trim().toLowerCase())
        .toList();

    int nameIdx = -1;
    int urlIdx = -1;
    int userIdx = -1;
    int passIdx = -1;
    int noteIdx = -1;
    var startRow = 0;

    final looksLikeHeader =
        headerCandidate.contains('password') ||
        headerCandidate.contains('pass') ||
        (headerCandidate.contains('name') && headerCandidate.contains('url')) ||
        (headerCandidate.contains('username') &&
            headerCandidate.contains('url'));

    if (looksLikeHeader) {
      startRow = 1;
      for (var i = 0; i < headerCandidate.length; i++) {
        final col = headerCandidate[i];
        if (nameIdx < 0 &&
            (col == 'name' || col == 'title' || col == 'service')) {
          nameIdx = i;
        } else if (urlIdx < 0 &&
            (col == 'url' ||
                col == 'origin' ||
                col == 'website' ||
                col == 'hostname' ||
                col == 'login_uri')) {
          urlIdx = i;
        } else if (userIdx < 0 &&
            (col == 'username' ||
                col == 'user' ||
                col == 'login' ||
                col == 'login_username' ||
                col == 'email')) {
          userIdx = i;
        } else if (passIdx < 0 &&
            (col == 'password' || col == 'pass' || col == 'login_password')) {
          passIdx = i;
        } else if (noteIdx < 0 &&
            (col == 'note' ||
                col == 'notes' ||
                col == 'extra' ||
                col == 'comment')) {
          noteIdx = i;
        }
      }
    } else {
      // Standard positional Google CSV fallback: name,url,username,password[,note]
      nameIdx = 0;
      urlIdx = 1;
      userIdx = 2;
      passIdx = 3;
      noteIdx = 4;
    }

    if (passIdx < 0) {
      throw const FormatException(
        'Invalid Google Passwords CSV: missing "password" column.',
      );
    }

    String cellAt(List<String> row, int index) =>
        (index >= 0 && index < row.length) ? row[index] : '';

    final parsed = <GooglePasswordCsvRecord>[];
    for (var r = startRow; r < rows.length; r++) {
      final row = rows[r];
      final rawPass = cellAt(row, passIdx);
      if (rawPass.isEmpty) continue;
      final rawName = cellAt(row, nameIdx);
      final rawUrl = cellAt(row, urlIdx).trim();
      final rawUser = cellAt(row, userIdx).trim();
      final rawNote = cellAt(row, noteIdx).trim();

      final title = deriveDisplayTitle(
        rawName: rawName,
        rawUrl: rawUrl,
        appsByPackage: appsByPkg,
      );
      parsed.add(
        GooglePasswordCsvRecord(
          name: title,
          url: rawUrl,
          username: rawUser,
          password: rawPass,
          note: rawNote,
        ),
      );
    }
    return parsed;
  }

  static String _escapeCsvCell(String value) {
    if (value.contains(',') ||
        value.contains('"') ||
        value.contains('\n') ||
        value.contains('\r')) {
      final doubled = value.replaceAll('"', '""');
      return '"$doubled"';
    }
    return value;
  }

  /// Encodes records using Google Password Manager's exact CSV schema:
  /// `name,url,username,password,note`
  static String encodeGoogleCsv(List<GooglePasswordCsvRecord> records) {
    final buffer = StringBuffer('name,url,username,password,note\n');
    for (final rec in records) {
      buffer
        ..write(_escapeCsvCell(rec.name))
        ..write(',')
        ..write(_escapeCsvCell(rec.url))
        ..write(',')
        ..write(_escapeCsvCell(rec.username))
        ..write(',')
        ..write(_escapeCsvCell(rec.password))
        ..write(',')
        ..writeln(_escapeCsvCell(rec.note));
    }
    return buffer.toString();
  }

  Future<GoogleCsvImportSummary> importCsvIntoVault({
    required String csvContent,
    required AppDatabase db,
    required VaultSecurity security,
    List<InstalledAppInfo> installedApps = const [],
  }) async {
    final allRows = parseCsvRows(csvContent);
    if (allRows.isEmpty) {
      throw const FormatException('The selected CSV file is empty.');
    }
    final records = parseGoogleCsv(csvContent, installedApps: installedApps);
    final existingRows = await db.watchPasswords().first;
    final existingFingerprints = <String>{};
    for (final item in existingRows) {
      final u = await security.decryptSensitive(item.username);
      final p = await security.decryptText(item.encryptedPassword);
      final url = await security.decryptSensitive(item.url);
      existingFingerprints.add(
        '${item.title.trim().toLowerCase()}|${url.trim().toLowerCase()}|${u.trim().toLowerCase()}|$p',
      );
    }

    var imported = 0;
    var duplicates = 0;
    for (final rec in records) {
      final fp =
          '${rec.name.trim().toLowerCase()}|${rec.url.trim().toLowerCase()}|${rec.username.trim().toLowerCase()}|${rec.password}';
      if (!existingFingerprints.add(fp)) {
        duplicates++;
        continue;
      }
      final isAndroidApp = extractAndroidPackage(rec.url) != null;
      await db.addPassword(
        title: rec.name,
        username: await security.encryptSensitive(rec.username),
        email: '',
        encryptedPassword: await security.encryptText(rec.password),
        url: await security.encryptSensitive(rec.url),
        category: isAndroidApp ? 'Phone App' : 'Google CSV',
        encryptedNotes: await security.encryptText(rec.note),
      );
      imported++;
    }

    final dataRowCount = allRows.length > 1 ? allRows.length - 1 : allRows.length;
    final skippedInvalid =
        (dataRowCount - records.length).clamp(0, dataRowCount);
    return GoogleCsvImportSummary(
      importedCount: imported,
      skippedDuplicates: duplicates,
      skippedInvalidRows: skippedInvalid,
    );
  }

  Future<String> exportVaultToGoogleCsv({
    required AppDatabase db,
    required VaultSecurity security,
  }) async {
    final rows = await db.watchPasswords().first;
    final records = <GooglePasswordCsvRecord>[];
    for (final row in rows) {
      final username = await security.decryptSensitive(row.username);
      final password = await security.decryptText(row.encryptedPassword);
      final url = await security.decryptSensitive(row.url);
      final note = row.encryptedNotes.isEmpty
          ? ''
          : await security.decryptText(row.encryptedNotes);
      records.add(
        GooglePasswordCsvRecord(
          name: row.title,
          url: url,
          username: username,
          password: password,
          note: note,
        ),
      );
    }
    return encodeGoogleCsv(records);
  }
}
