import "dart:convert";
import "package:http/http.dart" as http;
import "package:http/testing.dart";
import "package:ripple_chat/api.dart";
// Keep the Material import compatible with Flutter releases before 3.47.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ripple_chat/main.dart';

import 'package:ripple_chat/secure_chat.dart';

class _WidgetApi extends Api {
  _WidgetApi({required super.client});
  @override
  Future<void> unlock(String password, {String? backup}) async {
    identity = await Identity.unlock(name,password,iterations:10);
  }
}

void main() {
  testWidgets('switch between login and registration', (tester) async {
    await tester.pumpWidget(const Ripple());
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('New to Ripple? Sign up'));
    await tester.pumpAndSettle();
    expect(find.text('Username'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(2));
    await tester.tap(find.text('Already registered? Sign in'));
    await tester.pumpAndSettle();
    expect(find.text('Username or email'), findsOneWidget);
  });

  testWidgets('register, search, send a message and return to inbox', (tester) async {
    final bob = await Identity.unlock('bob','test-password',iterations:10);
    int deletions = 0;
    bool blocked = false;
    final sent = <RowData>[];
    final client = MockClient((request) async {
      http.Response ok(Object value) => http.Response(jsonEncode(value), 200);
      if (request.url.path == '/signup') {
        expect(jsonDecode(request.body), {'name':'alice','password':'password'});
        return ok({'name': 'alice', 'token': 'test'});
      }
      expect(request.headers['Authorization'], 'Bearer test');
      switch (request.url.path) {
        case '/session':
          return ok({'name':'alice'});
        case '/account/delete':
          deletions++;
          final payload = jsonDecode(request.body);
          expect(payload['confirm'], true);
          if (payload['password'] != 'password') {
            return http.Response(jsonEncode({'error':'Incorrect password.'}),403);
          }
          return ok({'deleted':true});
        case '/calls/missed':
          return ok({'count':0});
        case '/stories':
        case '/calls':
          return ok([]);
        case '/profile':
          return ok({'blocked': <String>[]});
        case '/block':
        case '/unblock':
          blocked = request.url.path == '/block';
          return ok({'blocked':blocked, 'unavailable':blocked});
        case '/inbox':
          return ok([for (final m in sent) {...m, 'name': 'bob'}]);
        case '/people':
          expect(request.url.queryParameters['q'], 'bo');
          return ok([{'name': 'bob'}]);
        case '/messages':
          expect(request.url.queryParameters['peer'], 'bob');
          if (request.method == 'GET') return ok({'messages':sent, 'publicKey':bob.publicKey, 'blocked':blocked, 'unavailable':blocked});
          sent.add({'id': 1, 'encrypted':1, 'body': jsonDecode(request.body)['body'],
            'sender': 'alice', 'sent': DateTime.now().millisecondsSinceEpoch});
          return ok(sent.single);
        default:
          throw StateError(request.url.path);
      }
    });
    await tester.pumpWidget(Ripple(api: _WidgetApi(client: client)));
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tester.pumpAndSettle();
    await tap('New to Ripple? Sign up');
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'alice');
    await tester.enterText(fields.at(1), 'password');
    await tap('Create account');
    await tester.enterText(fields, 'bo');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    await tap('@bob');
    await tester.enterText(fields, 'Hello Bob');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();
    expect(sent.single['body'], startsWith('e1.'));
    expect(sent.single['body'], isNot(contains('Hello Bob')));
    expect(find.byType(SelectableText), findsOneWidget);
    expect(find.byTooltip('Attach image, video or document'), findsOneWidget);
    expect(find.byTooltip('Voice call'), findsOneWidget);
    expect(find.byTooltip('Video call'), findsOneWidget);
    await tester.tap(find.byTooltip('Block user'));
    await tester.pumpAndSettle();
    await tap('Block');
    expect(find.byTooltip('Send'), findsNothing);
    expect(find.byTooltip('Voice call'), findsNothing);
    expect(find.text('You blocked this user.'), findsOneWidget);
    await tap('Unblock');
    await tester.tap(find.widgetWithText(FilledButton, 'Unblock'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Send'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('Encrypted message'), findsOneWidget);
    await tester.tap(find.byTooltip('Calls'));
    await tester.pumpAndSettle();
    expect(find.text('No calls yet'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('My profile'));
    await tester.pumpAndSettle();
    expect(find.text('Upload picture'), findsOneWidget);
    expect(find.text('Add story'), findsOneWidget);
    expect(find.text('Blocked users'), findsOneWidget);
    await tester.ensureVisible(find.text('Delete account'));
    await tap('Delete account');
    await tap('Cancel');
    expect(deletions, 0);
    await tap('Delete account');
    await tester.enterText(find.byType(TextField).last, 'incorrect');
    await tester.pumpAndSettle();
    await tap('Delete permanently');
    expect(find.text('Incorrect password.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'password');
    await tester.pumpAndSettle();
    await tap('Delete permanently');
    expect(deletions, 2);
    expect(find.text('Sign in'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
