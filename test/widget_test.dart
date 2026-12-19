import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:track_pro/main.dart';

void main() {
  testWidgets('PrivateVault starts behind the app lock', (WidgetTester tester) async {
    await tester.pumpWidget(const ProviderScope(child: PrivateVaultApp()));
    await tester.pump();
    expect(find.text('Create your PIN'), findsWidgets);
  });
}
