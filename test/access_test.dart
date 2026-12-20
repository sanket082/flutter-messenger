import "dart:convert";
import "package:http/http.dart" as http;
import "package:http/testing.dart";
import "package:ripple_chat/api.dart";
// Keep the Material import compatible with Flutter releases before 3.47.
// ignore: deprecated_member_use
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

  testWidgets('register, search, send a message and return to inbox', (tester) async {
    final sent = <RowData>[];
    final client = MockClient((request) async {
      http.Response ok(Object value) => http.Response(jsonEncode(value), 200);
      if (request.url.path == '/signup') {
        expect(jsonDecode(request.body)['name'], 'alice');
        return ok({'challenge': 'signup-id'});
      }
      if (request.url.path == '/verify') {
        final input = jsonDecode(request.body);
        expect(input['challenge'], 'signup-id');
        expect(input['email'], 'alice@example.org');
        if (input['code'] != '012345') {
          return http.Response(jsonEncode({'error': 'Incorrect code'}), 400);
        }
        return ok({'name': 'alice', 'token': 'test'});
      }
      expect(request.headers['Authorization'], 'Bearer test');
      switch (request.url.path) {
        case '/inbox':
          return ok([for (final m in sent) {...m, 'name': 'bob'}]);
        case '/people':
          expect(request.url.queryParameters['q'], 'bo');
          return ok([{'name': 'bob'}]);
        case '/messages':
          expect(request.url.queryParameters['peer'], 'bob');
          if (request.method == 'GET') return ok(sent);
          sent.add({'id': 1, 'body': jsonDecode(request.body)['body'],
            'sender': 'alice', 'sent': DateTime.now().millisecondsSinceEpoch});
          return ok(sent.single);
        default:
          throw StateError(request.url.path);
      }
    });
    await tester.pumpWidget(Ripple(api: Api(client: client)));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tap('New to Ripple? Sign up');
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'alice');
    await tester.enterText(fields.at(1), 'alice@example.org');
    await tester.enterText(fields.at(2), 'password');
    await tap('Send code');
    expect(find.text('Confirm your email'), findsOneWidget);
    expect(find.text('Messages'), findsNothing);
    await tester.enterText(fields, '999999');
    await tap('Confirm and sign in');
    expect(find.text('Incorrect code'), findsOneWidget);
    await tester.pump(const Duration(seconds: 61));
    await tap('Resend code');
    await tester.enterText(fields, '012345');
    await tap('Confirm and sign in');
    await tester.enterText(fields, 'bo');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tap('@bob');
    await tester.enterText(fields, 'Hello Bob');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(sent.single['body'], 'Hello Bob');
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Hello Bob'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
