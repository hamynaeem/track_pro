import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:track_pro/core/auth/auth_service.dart';
import 'package:track_pro/core/database/app_database.dart';
import 'package:track_pro/core/providers.dart';
import 'package:track_pro/core/security/vault_security.dart';
import 'package:track_pro/main.dart';

class _TestVaultSecurity extends VaultSecurity {
  final List<int> _key = List<int>.filled(32, 7);

  @override
  bool get isUnlocked => true;

  @override
  List<int>? get masterKey => _key;

  @override
  Future<bool> hasPin() async => true;

  @override
  Future<bool> unlockWithDeviceKey() async => true;
}

void main() {
  testWidgets(
    'TrackPro Vault boots to AuthScreen when unauthenticated and navigates to 5-tab MainShell after Sign Up',
    (WidgetTester tester) async {
      final db = AppDatabase.forTesting(NativeDatabase.memory());
      addTearDown(db.close);
      final sessionStore = InMemorySessionStorage();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            sessionStorageProvider.overrideWithValue(sessionStore),
            vaultSecurityProvider.overrideWithValue(_TestVaultSecurity()),
          ],
          child: const PrivateVaultApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('TrackPro Vault'), findsOneWidget);
      expect(find.text('Create Account'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('signup_fullname')),
        'Test User',
      );
      await tester.enterText(
        find.byKey(const ValueKey('signup_username')),
        'test_user',
      );
      await tester.enterText(
        find.byKey(const ValueKey('signup_email')),
        'test@example.com',
      );
      await tester.enterText(
        find.byKey(const ValueKey('auth_password')),
        'Secret123',
      );
      await tester.enterText(
        find.byKey(const ValueKey('signup_confirm_password')),
        'Secret123',
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('auth_submit_button')),
      );
      await tester.tap(find.byKey(const ValueKey('auth_submit_button')));
      await tester.runAsync(() async {
        for (var i = 0; i < 80; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump();
          if (find.text('Home').evaluate().isNotEmpty) break;
        }
      });

      expect(find.text('Home'), findsOneWidget);
      expect(find.text('Documents'), findsWidgets);
      expect(find.text('Images'), findsWidgets);
      expect(find.text('AppLock'), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 50));
    },
  );
}
