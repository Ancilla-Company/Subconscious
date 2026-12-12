import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_ui_kit/shared_ui_kit.dart';

Widget _host(Widget child) => MaterialApp(home: Scaffold(body: SingleChildScrollView(child: child)));

TextField _field(WidgetTester tester, String key) => tester.widget<TextField>(
  find.descendant(
    of: find.byKey(ValueKey<String>(key)),
    matching: find.byType(TextField),
  ),
);

void main() {
  group('AppCredentialForm', () {
    testWidgets('masks the secret, opts out of suggestions and cannot submit empty', (
      tester,
    ) async {
      String? sent;
      await tester.pumpWidget(
        _host(
          AppCredentialForm(
            secretLabel: 'API key',
            onSubmit: (String secret, String? username) => sent = secret,
          ),
        ),
      );
      final TextField secret = _field(tester, 'credential-secret');
      expect(secret.obscureText, isTrue);
      expect(secret.autocorrect, isFalse);
      expect(secret.enableSuggestions, isFalse);
      expect(find.byKey(const ValueKey<String>('credential-username')), findsNothing);
      FilledButton submit() => tester.widget<FilledButton>(
        find.byKey(const ValueKey<String>('credential-submit')),
      );
      expect(submit().onPressed, isNull);

      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-secret')),
        '  sk-12345  ',
      );
      await tester.pump();
      expect(submit().onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey<String>('credential-submit')));
      expect(sent, 'sk-12345');
    });

    testWidgets('basic authentication needs a username too', (tester) async {
      (String, String?)? sent;
      await tester.pumpWidget(
        _host(
          AppCredentialForm(
            secretLabel: 'Password',
            needsUsername: true,
            onSubmit: (String secret, String? username) => sent = (secret, username),
          ),
        ),
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-secret')),
        'pw',
      );
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(find.byKey(const ValueKey<String>('credential-submit')))
            .onPressed,
        isNull,
        reason: 'the username is still missing',
      );
      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-username')),
        'amy',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey<String>('credential-submit')));
      expect(sent, ('pw', 'amy'));
    });

    testWidgets('shows the error, keeps the text and disables everything while busy', (
      tester,
    ) async {
      Widget form({bool busy = false, Object? error}) => _host(
        AppCredentialForm(
          secretLabel: 'Token',
          isBusy: busy,
          error: error,
          onSubmit: (String secret, String? username) {},
          onCancel: () {},
          resetKey: 'a',
        ),
      );
      await tester.pumpWidget(form());
      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-secret')),
        'abc',
      );
      await tester.pumpWidget(form(error: 'That key was refused.'));
      expect(find.textContaining('refused'), findsOneWidget);
      expect(_field(tester, 'credential-secret').controller!.text, 'abc');

      await tester.pumpWidget(form(busy: true));
      expect(_field(tester, 'credential-secret').enabled, isFalse);
      expect(find.text('Saving…'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.byKey(const ValueKey<String>('credential-cancel')))
            .onPressed,
        isNull,
      );
    });

    testWidgets('a different request clears what was typed', (tester) async {
      Widget form(String id) => _host(
        AppCredentialForm(
          secretLabel: 'Token',
          resetKey: id,
          onSubmit: (String secret, String? username) {},
        ),
      );
      await tester.pumpWidget(form('one'));
      await tester.enterText(
        find.byKey(const ValueKey<String>('credential-secret')),
        'secret-for-one',
      );
      await tester.pumpWidget(form('two'));
      expect(_field(tester, 'credential-secret').controller!.text, isEmpty);
    });
  });
}
