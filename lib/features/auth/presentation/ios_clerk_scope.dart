import 'dart:async';

import 'package:clerk_auth/clerk_auth.dart' as clerk;
import 'package:clerk_flutter/clerk_flutter.dart';
import 'package:flutter/material.dart';

import '../../../core/config/clerk_config.dart';
import '../../../core/widgets/authentication_header.dart';
import '../../../l10n/clerk_vi.dart';
import '../../../l10n/l10n.dart';
import '../application/ios_auth_diagnostics.dart';

/// Owns a single Clerk SDK instance across theme, router and form rebuilds.
class IosClerkScope extends StatefulWidget {
  const IosClerkScope({super.key, required this.builder});

  final Widget Function(BuildContext, ClerkAuthState, IosAuthDiagnostics)
  builder;

  @override
  State<IosClerkScope> createState() => _IosClerkScopeState();
}

class _IosClerkScopeState extends State<IosClerkScope> {
  static const _diagnostics = IosAuthDiagnostics(
    enabled: ClerkConfig.iosDiagnostics,
  );
  ClerkAuthState? _auth;
  StreamSubscription<clerk.ClerkError>? _errors;
  IosAuthFailure? _startupError;
  bool _storageIssue = false;
  bool? _lastReady;
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(
    onResume: _refreshOnResume,
  );

  @override
  void initState() {
    super.initState();
    _diagnostics.configuration(ClerkConfig.isConfigured);
    if (ClerkConfig.isConfigured) {
      _lifecycle;
      unawaited(_initialize());
    } else {
      _diagnostics.initialized(false);
    }
  }

  Future<void> _initialize() async {
    final key = ClerkConfig.publishableKey;
    final defaults = ClerkAuthConfig(publishableKey: key);
    final persistor = _ObservedClerkPersistor(
      defaults.persistor,
      onError: (failure) {
        _diagnostics.storageFailure(failure);
        if (mounted && !_storageIssue) setState(() => _storageIssue = true);
      },
    );
    final httpService = IosClerkHttpService(_diagnostics);
    final vietnamese = SoundShareClerkLocalizationsVi();
    final config = ClerkAuthConfig(
      publishableKey: key,
      localizations: {'vi': vietnamese},
      fallbackLocalization: vietnamese,
      persistor: persistor,
      fileCache: defaults.fileCache,
      httpService: httpService,
      retryOptions: const clerk.RetryOptions(maxAttempts: 1),
      // A refresh started before a sign-in can overlap Clerk's update lock.
      // Refresh on app resume and through the existing Express 401 retry.
      clientRefreshPeriod: Duration.zero,
      // The SDK requests and renews the token on demand. Eager polling during
      // create() can throw before the error stream can be subscribed to.
      sessionTokenPolling: false,
      telemetryPeriod: Duration.zero,
    );
    try {
      final auth = await ClerkAuthState.create(config: config);
      if (!mounted) {
        auth.terminate();
        return;
      }
      _errors = auth.errorStream.listen(_diagnostics.clerkError);
      setState(() {
        _auth = auth;
        auth.addListener(_observeReadiness);
      });
      _observeReadiness();
      _diagnostics.attempt(auth.signIn, auth.session);
    } catch (error) {
      config.terminate();
      _diagnostics.initialized(false);
      if (mounted) {
        setState(() => _startupError = IosAuthFailure.fromException(error));
      }
    }
  }

  void _observeReadiness() {
    final auth = _auth;
    final ready =
        auth != null && !auth.isNotAvailable && auth.client.isNotEmpty;
    if (ready == _lastReady) return;
    _lastReady = ready;
    _diagnostics.initialized(ready);
  }

  Future<void> _refreshOnResume() async {
    final auth = _auth;
    if (auth == null || auth.user == null) return;
    try {
      await auth.refreshClient();
    } catch (_) {
      // The next authenticated API request still checks the session.
      // The HTTP service already records the sanitized request outcome.
    }
  }

  void _releaseAuth() {
    final auth = _auth;
    _auth = null;
    auth?.removeListener(_observeReadiness);
    unawaited(_errors?.cancel());
    _errors = null;
    auth?.terminate();
  }

  void _retry() {
    setState(() {
      _releaseAuth();
      _startupError = null;
      _storageIssue = false;
      _lastReady = null;
    });
    unawaited(_initialize());
  }

  @override
  void dispose() {
    if (ClerkConfig.isConfigured) _lifecycle.dispose();
    _releaseAuth();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!ClerkConfig.isConfigured) {
      return _status(context, message: context.l10n.signInNotConfigured);
    }
    final auth = _auth;
    if (auth == null) {
      final error = _startupError;
      return _status(
        context,
        message: error?.message(context.l10n) ?? context.l10n.iosAuthStarting,
        loading: error == null,
        retry: error != null,
      );
    }
    return ClerkAuth(
      authState: auth,
      child: ClerkAuthBuilder(
        builder: (context, state) {
          if (state.isNotAvailable) {
            return _status(
              context,
              message: context.l10n.iosAuthUnavailable,
              retry: true,
            );
          }
          final child = widget.builder(context, state, _diagnostics);
          return Stack(
            fit: StackFit.expand,
            children: [
              child,
              if (_storageIssue)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: SafeArea(
                    child: Material(
                      color: Theme.of(context).colorScheme.errorContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Semantics(
                          liveRegion: true,
                          child: Text(context.l10n.iosAuthStorage),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _status(
    BuildContext context, {
    required String message,
    bool loading = false,
    bool retry = false,
  }) => AuthenticationScaffold(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const AuthenticationHeader(compact: true),
        const SizedBox(height: 24),
        if (loading) ...[
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
        ],
        Semantics(liveRegion: true, child: Text(message)),
        if (retry)
          TextButton(onPressed: _retry, child: Text(context.l10n.tryAgain)),
      ],
    ),
  );
}

/// Observe the SDK's existing file cache, including its deferred writes.
/// The SDK still owns the on-disk data and its format.
class _ObservedClerkPersistor extends clerk.Persistor {
  _ObservedClerkPersistor(this.delegate, {required this.onError});

  final clerk.Persistor delegate;
  final void Function(IosAuthFailure) onError;

  void _report(Object error) {
    final reason = IosAuthFailure.fromException(error);
    final failure = reason == IosAuthFailure.keychain
        ? reason
        : IosAuthFailure.storage;
    onError(failure);
  }

  @override
  Future<void> initialize() async {
    try {
      await delegate.initialize();
    } catch (error) {
      _report(error);
      rethrow;
    }
  }

  @override
  void terminate() => delegate.terminate();

  @override
  Future<T?> read<T>(String key) async {
    try {
      return await delegate.read<T>(key);
    } catch (error) {
      _report(error);
      rethrow;
    }
  }

  @override
  void write<T>(String key, T value) => _observeWrite(() {
    delegate.write(key, value);
  });

  @override
  void delete(String key) => _observeWrite(() {
    delegate.delete(key);
  });

  void _observeWrite(void Function() change) {
    runZonedGuarded(change, (error, _) => _report(error));
  }
}
