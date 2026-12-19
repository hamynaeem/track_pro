import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:track_pro/main.dart';

void main() {
  testWidgets('PrivateVault starts with the frontend dashboard', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: PrivateVaultApp()));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Create your PIN'), findsNothing);
    expect(find.text('Unlock PrivateVault'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
