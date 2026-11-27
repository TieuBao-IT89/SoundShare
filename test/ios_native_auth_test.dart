import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clerk_auth/clerk_auth.dart' as clerk;
import 'package:clerk_flutter/clerk_flutter.dart';
// The 0.0.18-beta config exposes this type without exporting it.
// ignore: implementation_imports
import 'package:clerk_flutter/src/utils/clerk_file_cache.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:soundshare/app/theme/app_theme.dart';
import 'package:soundshare/features/auth/application/ios_auth_diagnostics.dart';
import 'package:soundshare/features/auth/presentation/ios_sign_in_form.dart';
import 'package:soundshare/features/auth/presentation/native_auth_screen.dart';
import 'package:soundshare/l10n/clerk_vi.dart';
import 'package:soundshare/l10n/l10n.dart';

const _email = 'Fixture@EXAMPLE.invalid';
const _password = 'fixture-password';
const _code = '724120';
const _attemptId = 'fixture-attempt';
const _startPath = '/v1/client/sign_ins';
const _attemptPath = '$_startPath/$_attemptId';
final _emailField = find.byKey(const ValueKey('ios-sign-in-email'));
final _passwordField = find.byKey(const ValueKey('ios-sign-in-password'));
final _codeField = find.byKey(const ValueKey('ios-sign-in-code'));
final _continueButton = find.widgetWithText(FilledButton, appCopy.clerkCont);

void main() {
  testWidgets('Invalid email stays visible and makes no Clerk request', (
    tester,
  ) async {
    final harness = await _mount(tester, (_) {
      throw StateError('An invalid email must not reach Clerk');
    });
    await _submit(tester, _emailField, 'bad email');

    expect(find.text('bad email'), findsOneWidget);
    expect(find.text(appCopy.iosAuthInvalidEmail), findsOneWidget);
    expect(
      harness.events.join('\n'),
      contains('Identifier validation result: false'),
    );
    expect(harness.events.join('\n'), isNot(contains('bad email')));
  });

  testWidgets('Email advances to password and keeps state during a rebuild', (
    tester,
  ) async {
    final response = Completer<http.Response>();
    var calls = 0;
    await _mount(tester, (request) {
      expect(request.url.path, _startPath);
      expect(request.bodyFields['identifier'], _email);
      calls++;
      return response.future;
    });

    await tester.enterText(_emailField, _email);
    await tester.tap(_continueButton);
    await tester.pump();
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.widget<FilledButton>(_continueButton).onPressed, isNull);
    await tester.tap(_continueButton);
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pump();
    expect(find.text(_email), findsOneWidget);
    expect(calls, 1);
    response.complete(_signIn('needs_first_factor', first: ['password']));
    await tester.pumpAndSettle();

    expect(_passwordField, findsOneWidget);
    expect(find.text(_email), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Clerk API error is translated and retains the typed email', (
    tester,
  ) async {
    final harness = await _mount(
      tester,
      (_) => _error('form_identifier_not_found'),
    );
    await _submit(tester, _emailField, _email);

    expect(find.text(appCopy.iosAuthIdentifierRejected), findsOneWidget);
    expect(find.text(_email), findsOneWidget);
    expect(harness.events.join('\n'), contains('HTTP 422'));
    expect(harness.events.join('\n'), contains('form_identifier_not_found'));
    expect(harness.events.join('\n'), isNot(contains(_email)));
  });

  testWidgets('Network failure leaves the form available for retry', (
    tester,
  ) async {
    var calls = 0;
    final harness = await _mount(tester, (_) {
      if (++calls == 1) throw const SocketException('private fixture text');
      return _signIn('needs_first_factor', first: ['password']);
    });
    await _submit(tester, _emailField, _email);
    expect(
      find.text(appCopy.errorConnection),
      findsOneWidget,
      reason: harness.events.join('\n'),
    );
    expect(find.text(_email), findsOneWidget);

    await tester.tap(_continueButton);
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(_passwordField, findsOneWidget);
  });

  testWidgets('Timeout unlocks the form and a late reply cannot advance it', (
    tester,
  ) async {
    final pending = Completer<http.Response>();
    final harness = await _mount(tester, (_) => pending.future);
    await tester.enterText(_emailField, _email);
    await tester.tap(_continueButton);
    await tester.pump();
    await tester.pump(const Duration(seconds: 13));
    await tester.pumpAndSettle();
    expect(
      find.text(appCopy.iosAuthTimeout),
      findsOneWidget,
      reason: harness.events.join('\n'),
    );
    expect(find.text(_email), findsOneWidget);
    expect(tester.widget<FilledButton>(_continueButton).onPressed, isNotNull);

    pending.complete(_signIn('needs_first_factor', first: ['password']));
    await tester.pumpAndSettle();
    expect(_passwordField, findsNothing);
    expect(_emailField, findsOneWidget);
  });

  testWidgets('Password then Device Trust and MFA use the existing attempt', (
    tester,
  ) async {
    var secondAttempts = 0;
    final seenPaths = <String>[];
    final harness = await _mount(tester, (request) {
      final path = request.url.path;
      seenPaths.add(path);
      if (path != _startPath) {
        expect(request.bodyFields, isNot(contains('identifier')));
      }
      return switch (path) {
        _startPath => _signIn('needs_first_factor', first: ['password']),
        '$_attemptPath/attempt_first_factor' => () {
          expect(request.bodyFields['password'], _password);
          return _signIn('needs_client_trust', second: ['email_code']);
        }(),
        '$_attemptPath/prepare_second_factor' => _signIn(
          'needs_client_trust',
          second: ['email_code'],
          verification: 'email_code',
        ),
        '$_attemptPath/attempt_second_factor' => switch (++secondAttempts) {
          1 => _error('form_code_incorrect'),
          2 => _signIn('needs_second_factor', second: ['totp', 'backup_code']),
          _ => _signIn('complete', sessionStatus: 'active'),
        },
        _ => throw StateError('Unexpected Clerk path in test'),
      };
    });

    await _submit(tester, _emailField, _email);
    await _submit(tester, _passwordField, _password);
    expect(find.text(appCopy.clerkVerifyThisDevice), findsOneWidget);
    expect(isUsableClerkSession(harness.auth.session), isFalse);

    await tester.tap(find.text(appCopy.clerkSignInByCodeSentToYourEmail));
    await tester.pumpAndSettle();
    await _submit(tester, _codeField, '123456');
    expect(find.text(appCopy.iosAuthInvalidCode), findsOneWidget);
    expect(_codeField, findsOneWidget);
    await _submit(tester, _codeField, _code);
    expect(find.text(appCopy.clerkTwoStepVerification), findsOneWidget);
    expect(isUsableClerkSession(harness.auth.session), isFalse);
    await tester.tap(find.text(appCopy.clerkSignInUsingYourAuthenticatorApp));
    await tester.pumpAndSettle();
    await _submit(tester, _codeField, _code);

    expect(isUsableClerkSession(harness.auth.session), isTrue);
    expect(seenPaths.where((path) => path == _startPath), hasLength(1));
    expect(
      seenPaths.where((path) => path.endsWith('prepare_second_factor')),
      hasLength(1),
    );
    final events = harness.events.join('\n');
    expect(events, contains('needs_client_trust'));
    expect(events, contains('needs_second_factor'));
    expect(events, contains('Session creation status: active'));
    for (final secret in [_email, _password, _code, _attemptId]) {
      expect(events, isNot(contains(secret)));
    }
  });

  testWidgets('First-factor email code keeps the Clerk-normalized attempt', (
    tester,
  ) async {
    final seenPaths = <String>[];
    final harness = await _mount(tester, (request) {
      final path = request.url.path;
      seenPaths.add(path);
      return switch (path) {
        _startPath => _signIn('needs_first_factor', first: ['email_code']),
        '$_attemptPath/prepare_first_factor' => _signIn(
          'needs_first_factor',
          first: ['email_code'],
          verification: 'email_code',
        ),
        '$_attemptPath/attempt_first_factor' => () {
          expect(request.bodyFields['code'], _code);
          return _signIn('complete', sessionStatus: 'active');
        }(),
        _ => throw StateError('Unexpected Clerk path in test'),
      };
    });
    await _submit(tester, _emailField, _email);
    await tester.tap(find.text(appCopy.clerkSignInByCodeSentToYourEmail));
    await tester.pumpAndSettle();
    await _submit(tester, _codeField, _code);

    expect(isUsableClerkSession(harness.auth.session), isTrue);
    expect(seenPaths, [
      _startPath,
      '$_attemptPath/prepare_first_factor',
      '$_attemptPath/attempt_first_factor',
    ]);
  });

  testWidgets('A pending Clerk session cannot proceed to the app', (
    tester,
  ) async {
    final harness = await _mount(tester, (request) {
      return request.url.path == _startPath
          ? _signIn('needs_first_factor', first: ['password'])
          : _signIn('complete', sessionStatus: 'pending');
    });
    await _submit(tester, _emailField, _email);
    await _submit(tester, _passwordField, _password);
    expect(harness.auth.session?.status, clerk.Status.pending);
    expect(isUsableClerkSession(harness.auth.session), isFalse);
    expect(find.text(appCopy.sessionInvalid), findsOneWidget);
  });
}

Future<({ClerkAuthState auth, List<String> events})> _mount(
  WidgetTester tester,
  FutureOr<http.Response> Function(http.Request) respond,
) async {
  final events = <String>[];
  final diagnostics = IosAuthDiagnostics(enabled: true, write: events.add);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final mock = MockClient((request) async {
    return switch (request.url.path) {
      '/v1/client' => _json({
        'response': {'id': 'fixture-client'},
      }),
      '/v1/environment' => _json(clerk.Environment.empty.toJson()),
      _ => await respond(request),
    };
  });
  final vietnamese = SoundShareClerkLocalizationsVi();
  final auth = await ClerkAuthState.create(
    config: ClerkAuthConfig(
      publishableKey:
          'pk_test_${base64.encode(utf8.encode('example.invalid\$'))}',
      httpService: IosClerkHttpService(diagnostics, client: mock),
      fileCache: _MemoryFileCache.instance,
      persistor: clerk.Persistor.none,
      fallbackLocalization: vietnamese,
      loading: null,
      sessionTokenPolling: false,
      clientRefreshPeriod: Duration.zero,
      telemetryPeriod: Duration.zero,
    ),
  );
  final errors = auth.errorStream.listen(diagnostics.clerkError);
  addTearDown(() async {
    await errors.cancel();
    auth.terminate();
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light,
      locale: const Locale('vi'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: ClerkAuth(
        authState: auth,
        child: ClerkAuthBuilder(
          builder: (context, state) => NativeAuthScreen(
            signInForm: IosSignInForm(auth: state, diagnostics: diagnostics),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final enter = find.text(appCopy.authContinue);
  await tester.ensureVisible(enter);
  await tester.tap(enter);
  await tester.pumpAndSettle();
  return (auth: auth, events: events);
}

Future<void> _submit(WidgetTester tester, Finder field, String value) async {
  await tester.ensureVisible(field);
  await tester.enterText(field, value);
  await tester.ensureVisible(_continueButton);
  await tester.tap(_continueButton);
  await tester.pumpAndSettle();
}

http.Response _signIn(
  String status, {
  List<String> first = const [],
  List<String> second = const [],
  String? verification,
  String? sessionStatus,
}) => _json({
  'client': {
    'id': 'fixture-client',
    'updated_at': 17,
    if (sessionStatus == null)
      'sign_in': {
        'id': _attemptId,
        'status': status,
        'identifier': _email.toLowerCase(),
        'supported_first_factors': [
          for (final strategy in first)
            {'strategy': strategy, 'email_address_id': 'fixture-address'},
        ],
        'supported_second_factors': [
          for (final strategy in second)
            {'strategy': strategy, 'email_address_id': 'fixture-address'},
        ],
        if (verification != null)
          (status == 'needs_first_factor'
              ? 'first_factor_verification'
              : 'second_factor_verification'): {
            'strategy': verification,
            'status': 'unverified',
          },
      }
    else ...{
      'last_active_session_id': 'fixture-session',
      'sessions': [
        {
          'id': 'fixture-session',
          'status': sessionStatus,
          'expire_at': DateTime.now()
              .add(const Duration(hours: 1))
              .millisecondsSinceEpoch,
          'public_user_data': <String, dynamic>{},
          'user': {'id': 'fixture-user', 'create_organization_enabled': false},
        },
      ],
      if (sessionStatus != 'active')
        'sign_in': {
          'id': _attemptId,
          'status': status,
          'created_session_id': 'fixture-session',
        },
    },
  },
});

http.Response _error(String code) => _json({
  'errors': [
    {'code': code, 'message': 'Untrusted response mentioning $_email'},
  ],
}, status: 422);

http.Response _json(Map<String, dynamic> payload, {int status = 200}) =>
    http.Response(jsonEncode(payload), status);

class _MemoryFileCache extends ClerkFileCache {
  static final instance = _MemoryFileCache();

  @override
  Stream<File> stream(
    Uri uri, {
    Duration ttl = ClerkFileCache.defaultTTL,
    Map<String, String>? headers,
  }) => const Stream.empty();
}
