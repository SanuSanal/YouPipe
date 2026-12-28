import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:youpipe/features/account/account.dart';
import 'package:youpipe/innertube/models.dart';
import 'package:youpipe/ui/theme/yt_theme.dart';

class _Auth extends AuthController {
  _Auth(this._state);

  final AuthState _state;

  @override
  Future<AuthState> build() async => _state;
}

void main() {
  Future<void> show(WidgetTester tester, AuthState state) async {
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [authProvider.overrideWith(() => _Auth(state))],
        child: MaterialApp(
          theme: buildYtTheme(Brightness.light),
          home: Scaffold(
            body: Consumer(builder: (context, ref, _) => SingleChildScrollView(child: accountHeader(context, ref))),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the You header says who is signed in, and never shows a question mark', (tester) async {
    await show(
      tester,
      const AuthState(
        signedIn: true,
        account: AccountInfo(name: 'Test User', handle: '@testuser'),
      ),
    );
    expect(find.text('Test User'), findsOneWidget);
    expect(find.text('@testuser'), findsOneWidget);
    expect(find.text('T'), findsOneWidget);

    await show(tester, const AuthState(signedIn: true, loading: true));
    expect(find.text('Loading your account…'), findsOneWidget);
    expect(find.text('?'), findsNothing);

    await show(tester, const AuthState(signedIn: true));
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('?'), findsNothing);
  });

  testWidgets('an expired sign-in asks to sign in again', (tester) async {
    await show(tester, const AuthState(signedIn: true, expired: true));
    expect(find.text('Your sign-in has expired'), findsOneWidget);
    expect(find.text('Sign in again'), findsOneWidget);
  });
}
