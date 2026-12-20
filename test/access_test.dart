import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_chat/main.dart';

void main() {
  testWidgets('switch between login and registration', (tester) async {
    await tester.pumpWidget(const Ripple());
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('New to Ripple? Sign up'));
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(3));
    await tester.tap(find.text('Already registered? Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsNothing);
  });
}
