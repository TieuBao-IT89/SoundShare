import 'dart:async';

import 'package:clerk_auth/clerk_auth.dart' as clerk;
import 'package:clerk_flutter/clerk_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../l10n/l10n.dart';
import '../application/ios_auth_diagnostics.dart';

enum _SignInStep { email, firstFactor, deviceTrust, mfa, incomplete }

/// Clerk owns the sign-in attempt and performs all credential verification.
/// This form owns the entered identifier and the selected verification step.
class IosSignInForm extends StatefulWidget {
  const IosSignInForm({
    super.key,
    required this.auth,
    required this.diagnostics,
  });

  final ClerkAuthState auth;
  final IosAuthDiagnostics diagnostics;

  @override
  State<IosSignInForm> createState() => _IosSignInFormState();
}

class _IosSignInFormState extends State<IosSignInForm> {
  static final _emailFormat = RegExp(r'^[^\s@]+@[^\s@.]+(?:\.[^\s@.]+)+$');
  final _email = TextEditingController();
  final _secret = TextEditingController();
  _SignInStep _step = _SignInStep.email;
  clerk.Strategy? _codeStrategy;
  IosAuthFailure? _error;
  IosAuthFailure? _actionError;
  bool _busy = false;
  bool _otherMethods = false;

  ClerkAuthState get _auth => widget.auth;

  @override
  void dispose() {
    _email.dispose();
    _secret.dispose();
    super.dispose();
  }

  void _onClerkError(BuildContext context, clerk.ClerkError error) {
    if (!mounted) return;
    final failure = IosAuthFailure.fromClerk(error);
    if (_busy) {
      _actionError ??= failure;
    } else if (_otherMethods) {
      setState(() => _error = failure);
    }
  }

  Future<bool> _run(Future<void> Function() action) async {
    if (_busy) return false;
    setState(() {
      _busy = true;
      _error = _actionError = null;
    });
    IosAuthFailure? transportFailure;
    try {
      await runZoned(
        () => _auth.safelyCall(
          context,
          () async {
            try {
              await action();
            } catch (error) {
              _actionError ??= IosAuthFailure.fromException(error);
            }
          },
          onError: (error) {
            widget.diagnostics.clerkError(error);
            _onClerkError(context, error);
          },
        ),
        zoneValues: {
          iosClerkTransportFailure: (IosAuthFailure failure) {
            transportFailure = failure;
          },
        },
      );
      // Clerk emits API errors on a broadcast stream. Drain those events before
      // deciding whether the SDK call advanced the attempt.
      await Future<void>.delayed(Duration.zero);
    } catch (error) {
      _actionError ??= IosAuthFailure.fromException(error);
    } finally {
      widget.diagnostics.attempt(_auth.signIn, _auth.session);
      if (mounted) {
        setState(() {
          _busy = false;
          _error = transportFailure ?? _actionError;
        });
      }
    }
    return mounted && _error == null;
  }

  List<clerk.Factor> get _factors => switch (_step) {
    _SignInStep.firstFactor => _auth.signIn?.supportedFirstFactors ?? const [],
    _SignInStep.deviceTrust ||
    _SignInStep.mfa => _auth.signIn?.supportedSecondFactors ?? const [],
    _ => const [],
  };

  Iterable<clerk.Strategy> get _strategies =>
      _factors.map((factor) => factor.strategy).toSet();

  void _advance({bool identifierSubmitted = false}) {
    final signIn = _auth.signIn;
    if (identifierSubmitted && signIn?.status == clerk.Status.needsIdentifier) {
      setState(() => _error = IosAuthFailure.identifierRejected);
      return;
    }
    final next = switch (signIn?.status) {
      clerk.Status.needsFirstFactor => _SignInStep.firstFactor,
      clerk.Status.needsClientTrust => _SignInStep.deviceTrust,
      clerk.Status.needsSecondFactor => _SignInStep.mfa,
      _ => _SignInStep.incomplete,
    };
    if (next != _step) {
      _codeStrategy = null;
      _secret.clear();
    }
    setState(() {
      _step = next;
      if (next == _SignInStep.incomplete) {
        _error = switch (signIn?.status) {
          clerk.Status.complete => IosAuthFailure.inactiveSession,
          clerk.Status.abandoned ||
          clerk.Status.expired => IosAuthFailure.expired,
          _ when _auth.session != null => IosAuthFailure.inactiveSession,
          _ => IosAuthFailure.unsupported,
        };
      }
    });
  }

  Future<void> _submitEmail() async {
    if (_busy) return;
    final email = _email.text.trim();
    final valid = email.length <= 254 && _emailFormat.hasMatch(email);
    widget.diagnostics.identifierSubmitted(valid);
    if (!valid) {
      setState(() => _error = IosAuthFailure.invalidEmail);
      return;
    }

    final ok = await _run(() async {
      if (_auth.client.isEmpty) {
        await _auth.resetClient();
        if (_auth.client.isEmpty) {
          _actionError ??= IosAuthFailure.unavailable;
          return;
        }
      }
      await _auth.attemptSignIn(
        strategy: clerk.Strategy.unknown,
        identifier: email,
      );
    });
    if (!ok || !mounted || isUsableClerkSession(_auth.session)) return;
    _advance(identifierSubmitted: true);
  }

  Future<void> _submitPassword() async {
    if (_busy) return;
    final password = _secret.text;
    if (password.isEmpty) {
      setState(() => _error = IosAuthFailure.invalidPassword);
      return;
    }
    _secret.clear();
    final ok = await _run(
      () => _auth.attemptSignIn(
        strategy: clerk.Strategy.password,
        password: password,
      ),
    );
    if (ok && mounted && !isUsableClerkSession(_auth.session)) _advance();
  }

  Future<void> _selectCode(clerk.Strategy strategy) async {
    if (_busy) return;
    if (strategy.requiresPreparation) {
      final ok = await _run(() => _auth.attemptSignIn(strategy: strategy));
      if (!ok || !mounted) return;
      if (_auth.signIn?.verification?.strategy != strategy) {
        setState(() => _error = IosAuthFailure.unsupported);
        return;
      }
    }
    _secret.clear();
    setState(() {
      _codeStrategy = strategy;
      _error = null;
    });
  }

  Future<void> _submitCode(clerk.Strategy strategy) async {
    if (_busy) return;
    final code = _secret.text.trim();
    if (!strategy.mightAccept(code)) {
      setState(() => _error = IosAuthFailure.invalidCode);
      return;
    }
    final ok = await _run(
      () => _auth.attemptSignIn(strategy: strategy, code: code),
    );
    if (ok && mounted && !isUsableClerkSession(_auth.session)) _advance();
  }

  Future<void> _changeMode({required bool otherMethods}) async {
    if (_busy) return;
    if (_auth.signIn != null || _auth.signUp != null) {
      final ok = await _run(_auth.resetClient);
      if (!ok || !mounted) return;
    }
    _secret.clear();
    setState(() {
      _step = _SignInStep.email;
      _error = null;
      _codeStrategy = null;
      _otherMethods = otherMethods;
    });
  }

  void _backToFactors() {
    _secret.clear();
    setState(() {
      _codeStrategy = null;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final error = _error;
    return ClerkErrorListener(
      handler: _onClerkError,
      child: AutofillGroup(
        onDisposeAction: AutofillContextAction.cancel,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!_otherMethods) ...[
              Text(switch (_step) {
                _SignInStep.deviceTrust => l10n.clerkVerifyThisDevice,
                _SignInStep.mfa => l10n.clerkTwoStepVerification,
                _ => l10n.clerkSignIn,
              }, style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 16),
              if (_step == _SignInStep.email)
                ..._emailStep(l10n)
              else if (_codeStrategy case final strategy?)
                ..._codeStep(l10n, strategy)
              else
                ..._factorStep(l10n),
            ] else
              const ClerkAuthentication(),
            if (_busy) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(semanticsLabel: l10n.clerkLoading),
            ],
            if (error != null && error != IosAuthFailure.invalidEmail) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  error.message(l10n),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ],
            const SizedBox(height: 8),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _changeMode(otherMethods: !_otherMethods),
              child: Text(
                _otherMethods
                    ? l10n.iosAuthBackToEmail
                    : l10n.iosAuthOtherMethods,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _emailStep(AppLocalizations l10n) => [
    TextField(
      key: const ValueKey('ios-sign-in-email'),
      controller: _email,
      enabled: !_busy,
      keyboardType: TextInputType.emailAddress,
      textCapitalization: TextCapitalization.none,
      textInputAction: TextInputAction.go,
      autocorrect: false,
      enableSuggestions: false,
      autofillHints: const [AutofillHints.username, AutofillHints.email],
      onChanged: (_) {
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _submitEmail(),
      decoration: InputDecoration(
        labelText: l10n.iosAuthEmail,
        errorText: _error == IosAuthFailure.invalidEmail
            ? l10n.iosAuthInvalidEmail
            : null,
      ),
    ),
    const SizedBox(height: 16),
    FilledButton(
      onPressed: _busy ? null : _submitEmail,
      child: Text(l10n.clerkCont),
    ),
  ];

  List<Widget> _factorStep(AppLocalizations l10n) {
    final strategies = _strategies;
    final prepared = _auth.signIn?.verification?.strategy;
    final codes = strategies.where(
      (strategy) =>
          strategy.requiresCode &&
          !strategy.isPasswordResetter &&
          (!strategy.requiresPreparation ||
              prepared == null ||
              strategy == prepared),
    );
    final showPassword =
        _step == _SignInStep.firstFactor &&
        strategies.contains(clerk.Strategy.password);
    return [
      Text(_email.text.trim()),
      const SizedBox(height: 12),
      if (showPassword) ...[
        TextField(
          key: const ValueKey('ios-sign-in-password'),
          controller: _secret,
          enabled: !_busy,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          autofillHints: const [AutofillHints.password],
          textInputAction: TextInputAction.go,
          decoration: InputDecoration(labelText: l10n.clerkPassword),
          onSubmitted: (_) => _submitPassword(),
        ),
        const SizedBox(height: 12),
        FilledButton(
          onPressed: _busy ? null : _submitPassword,
          child: Text(l10n.clerkCont),
        ),
      ],
      if (!showPassword && codes.isEmpty && _step != _SignInStep.incomplete)
        Text(l10n.iosAuthUnsupported),
      for (final strategy in codes)
        OutlinedButton(
          onPressed: _busy ? null : () => _selectCode(strategy),
          child: Text(switch (strategy) {
            clerk.Strategy.emailCode => l10n.clerkSignInByCodeSentToYourEmail,
            clerk.Strategy.phoneCode => l10n.clerkSignInBySMSCodeToYourPhone,
            clerk.Strategy.totp => l10n.clerkSignInUsingYourAuthenticatorApp,
            _ => l10n.clerkSignInByEnteringOneOfYourBackupCodes,
          }),
        ),
      TextButton(
        onPressed: _busy ? null : () => _changeMode(otherMethods: false),
        child: Text(l10n.iosAuthBackToEmail),
      ),
    ];
  }

  List<Widget> _codeStep(AppLocalizations l10n, clerk.Strategy strategy) => [
    Text(switch (strategy) {
      clerk.Strategy.emailCode => l10n.clerkEnterTheCodeSentToYouByEmail,
      clerk.Strategy.phoneCode => l10n.clerkEnterTheCodeSentToYouByTextMessage,
      clerk.Strategy.totp => l10n.clerkEnterTheCodeFromYourAuthenticatorApp,
      _ => l10n.clerkEnterOneOfYourBackupCodes,
    }),
    const SizedBox(height: 12),
    TextField(
      key: const ValueKey('ios-sign-in-code'),
      controller: _secret,
      enabled: !_busy,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      keyboardType: strategy.requiresNumericalCode
          ? TextInputType.number
          : TextInputType.visiblePassword,
      textInputAction: TextInputAction.go,
      inputFormatters: [
        if (strategy.requiresNumericalCode)
          FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(
          strategy.requiresNumericalCode
              ? clerk.Strategy.numericalCodeLength
              : clerk.Strategy.textualCodeLength,
        ),
      ],
      autofillHints: [
        if (strategy.requiresPreparation) AutofillHints.oneTimeCode,
      ],
      decoration: InputDecoration(labelText: l10n.iosAuthCode),
      onSubmitted: (_) => _submitCode(strategy),
    ),
    const SizedBox(height: 12),
    FilledButton(
      onPressed: _busy ? null : () => _submitCode(strategy),
      child: Text(l10n.clerkCont),
    ),
    if (strategy.requiresPreparation)
      TextButton(
        onPressed: _busy
            ? null
            : () => _run(() async {
                await _auth.resendCode(strategy);
              }),
        child: Text(l10n.clerkResend),
      ),
    TextButton(
      onPressed: _busy ? null : _backToFactors,
      child: Text(l10n.back),
    ),
  ];
}
