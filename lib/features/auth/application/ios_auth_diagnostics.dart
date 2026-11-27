import 'dart:async';
import 'dart:io';

import 'package:clerk_auth/clerk_auth.dart' as clerk;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../../../l10n/l10n.dart';

enum IosAuthFailure {
  invalidEmail,
  invalidCode,
  invalidPassword,
  identifierRejected,
  expired,
  rateLimited,
  network,
  timeout,
  unavailable,
  unsupported,
  inactiveSession,
  storage,
  keychain,
  unknown;

  static IosAuthFailure fromClerk(clerk.ClerkError error) =>
      switch (error.errors?.errors?.firstOrNull?.code) {
        'form_identifier_not_found' ||
        'form_param_format_invalid' ||
        'form_param_value_invalid' => identifierRejected,
        'form_password_incorrect' => invalidPassword,
        'form_code_incorrect' || 'verification_failed' => invalidCode,
        'verification_expired' || 'sign_in_expired' => expired,
        'too_many_retries' || 'rate_limit_exceeded' => rateLimited,
        'socket_exception' => network,
        _ when error.code == clerk.ClerkErrorCode.tooManyRetries => rateLimited,
        _ => unknown,
      };

  static IosAuthFailure fromException(Object error) => switch (error) {
    TimeoutException() => timeout,
    SocketException() ||
    HandshakeException() ||
    http.ClientException() => network,
    FileSystemException() || MissingPluginException() => storage,
    PlatformException(:final code)
        when code.toLowerCase().contains('keychain') =>
      keychain,
    PlatformException() => storage,
    clerk.ClerkError() => fromClerk(error),
    _ => unknown,
  };

  String message(AppLocalizations l10n) => switch (this) {
    invalidEmail => l10n.iosAuthInvalidEmail,
    invalidCode => l10n.iosAuthInvalidCode,
    invalidPassword => l10n.iosAuthInvalidPassword,
    identifierRejected => l10n.iosAuthIdentifierRejected,
    expired => l10n.iosAuthExpired,
    rateLimited => l10n.errorRateLimit,
    network => l10n.errorConnection,
    timeout => l10n.iosAuthTimeout,
    unavailable => l10n.iosAuthUnavailable,
    unsupported => l10n.iosAuthUnsupported,
    inactiveSession => l10n.sessionInvalid,
    storage || keychain => l10n.iosAuthStorage,
    unknown => l10n.clerkExternalError,
  };
}

/// Logs only fixed labels, known SDK codes/statuses, and HTTP status numbers.
/// Raw Clerk errors, query strings, user input, and response bodies stay out.
class IosAuthDiagnostics {
  const IosAuthDiagnostics({required this.enabled, this.write = _print});
  final bool enabled;
  final void Function(String) write;

  static void _print(String event) => debugPrint(event);

  void _record(String event) {
    if (enabled) write('[SoundShare iOS auth] $event');
  }

  void configuration(bool configured) =>
      _record('Publishable Key configured: $configured');

  void initialized(bool ready) => _record('Authentication initialized: $ready');

  void identifierSubmitted(bool valid) {
    _record('Identifier submitted');
    _record('Identifier validation result: $valid');
  }

  void requestStarted(IosClerkEndpoint endpoint) =>
      _record('Clerk API request ${endpoint.name}: pending');

  void requestFinished(IosClerkEndpoint endpoint, int status) =>
      _record('Clerk API request ${endpoint.name}: HTTP $status');

  void requestFailed(IosClerkEndpoint endpoint, IosAuthFailure failure) =>
      _record('Clerk API request ${endpoint.name}: ${failure.name}');

  void clerkError(clerk.ClerkError error) {
    final code = error.errors?.errors?.firstOrNull?.code;
    _record(
      'Clerk error code: ${_frontendCodes.contains(code) ? code : error.code.name}',
    );
  }

  void attempt(clerk.SignIn? attempt, clerk.Session? session) {
    final status = switch (attempt?.status) {
      clerk.Status.needsIdentifier => 'needs_identifier',
      clerk.Status.needsFirstFactor => 'needs_first_factor',
      clerk.Status.needsSecondFactor => 'needs_second_factor',
      clerk.Status.needsClientTrust => 'needs_client_trust',
      clerk.Status.complete => 'complete',
      clerk.Status.abandoned => 'abandoned',
      clerk.Status.expired => 'expired',
      null => 'none',
      _ => 'other',
    };
    _record('Sign-in attempt status: $status');
    if (attempt != null) {
      _record(
        'Available authentication factors: '
        'first=${_factors(attempt.supportedFirstFactors)} '
        'second=${_factors(attempt.supportedSecondFactors)}',
      );
    }
    final sessionStatus = switch (session) {
      final value? when isUsableClerkSession(value) => 'active',
      final value? when value.status == clerk.Status.pending => 'pending',
      _ when attempt?.createdSessionId != null => 'created_inactive',
      _ => 'none',
    };
    _record('Session creation status: $sessionStatus');
  }

  String _factors(List<clerk.Factor> factors) => factors
      .map(
        (factor) => switch (factor.strategy) {
          clerk.Strategy.password => 'password',
          clerk.Strategy.emailCode => 'email_code',
          clerk.Strategy.phoneCode => 'phone_code',
          clerk.Strategy.totp => 'totp',
          clerk.Strategy.backupCode => 'backup_code',
          clerk.Strategy.emailLink => 'email_link',
          clerk.Strategy.passkey => 'passkey',
          _ => 'other',
        },
      )
      .toSet()
      .join(',');

  void backendPending() => _record('Backend authentication status: pending');
  void backendVerified() => _record('Backend authentication status: verified');
  void backendFailed(int? status, {required bool timedOut}) => _record(
    'Backend authentication status: '
    '${timedOut ? 'timeout' : (status != null && status > 0 ? 'HTTP $status' : 'failed')}',
  );

  void storageFailure(IosAuthFailure failure) =>
      _record('Storage exception: ${failure.name}');

  static const _frontendCodes = {
    'application_not_found',
    'client_not_found',
    'form_code_incorrect',
    'form_identifier_not_found',
    'form_param_format_invalid',
    'form_param_value_invalid',
    'form_password_incorrect',
    'rate_limit_exceeded',
    'session_exists',
    'signed_out',
    'sign_in_expired',
    'socket_exception',
    'too_many_retries',
    'unknown_exception',
    'verification_expired',
    'verification_failed',
  };
}

bool isUsableClerkSession(clerk.Session? session) =>
    session != null &&
    session.isActive &&
    DateTime.now().isBefore(session.expireAt);

enum IosClerkEndpoint {
  environment,
  client,
  identifier,
  prepareFirstFactor,
  prepareSecondFactor,
  attemptFirstFactor,
  attemptSecondFactor,
  token,
  other;

  static IosClerkEndpoint fromPath(String path) {
    if (path.endsWith('/tokens')) return token;
    return switch (path.split('/').last) {
      'environment' => environment,
      'client' => client,
      'sign_ins' => identifier,
      'prepare_first_factor' => prepareFirstFactor,
      'prepare_second_factor' => prepareSecondFactor,
      'attempt_first_factor' => attemptFirstFactor,
      'attempt_second_factor' => attemptSecondFactor,
      _ => other,
    };
  }
}

/// Clerk wraps transport errors in an external error. This context preserves the
/// classification for the initiating operation without inspecting error text.
const iosClerkTransportFailure = #soundShareClerkTransportFailure;

class IosClerkHttpService implements clerk.HttpService {
  IosClerkHttpService(
    this.diagnostics, {
    http.Client? client,
    this.timeout = const Duration(seconds: 12),
  }) : _client = client ?? http.Client();

  final IosAuthDiagnostics diagnostics;
  final Duration timeout;
  final http.Client _client;

  @override
  Future<void> initialize() async {}

  @override
  void terminate() => _client.close();

  @override
  Future<bool> ping(Uri uri, {required Duration timeout}) async {
    try {
      final response = await _send(
        uri,
        timeout,
        (abort) => http.AbortableRequest('HEAD', uri, abortTrigger: abort),
      );
      return response.statusCode == HttpStatus.ok;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<http.Response> send(
    clerk.HttpMethod method,
    Uri uri, {
    Map<String, String>? headers,
    Map<String, dynamic>? params,
    String? body,
  }) => _send(uri, timeout, (abort) {
    final request = http.AbortableRequest(
      method.toString(),
      uri,
      abortTrigger: abort,
    );
    request.headers.addAll(headers ?? const {});
    if (params != null) {
      request.bodyFields = params.map((key, value) => MapEntry(key, '$value'));
    }
    if (body != null) request.body = body;
    return request;
  });

  @override
  Future<http.Response> sendByteStream(
    clerk.HttpMethod method,
    Uri uri,
    http.ByteStream byteStream,
    int length,
    Map<String, String> headers,
  ) => _send(uri, timeout, (abort) {
    final request = http.AbortableMultipartRequest(
      method.toString(),
      uri,
      abortTrigger: abort,
    )..headers.addAll(headers);
    request.files.add(
      http.MultipartFile('file', byteStream, length, filename: 'avatar'),
    );
    return request;
  });

  Future<http.Response> _send(
    Uri uri,
    Duration limit,
    http.BaseRequest Function(Future<void>) request,
  ) async {
    final endpoint = IosClerkEndpoint.fromPath(uri.path);
    final abort = Completer<void>();
    try {
      diagnostics.requestStarted(endpoint);
      final response = await _client
          .send(request(abort.future)..followRedirects = false)
          .then(http.Response.fromStream)
          .timeout(
            limit,
            onTimeout: () {
              abort.complete();
              throw TimeoutException('Clerk request timed out');
            },
          );
      diagnostics.requestFinished(endpoint, response.statusCode);
      if (response.statusCode == HttpStatus.tooManyRequests) {
        _reportFailure(IosAuthFailure.rateLimited);
      } else if (response.statusCode >= 500) {
        _reportFailure(IosAuthFailure.unavailable);
      }
      return response;
    } catch (error) {
      final failure = IosAuthFailure.fromException(error);
      diagnostics.requestFailed(endpoint, failure);
      _reportFailure(failure);
      // The SDK may stringify this exception in its own error handling.
      throw _SafeClerkTransportException(failure);
    }
  }

  void _reportFailure(IosAuthFailure failure) {
    final callback = Zone.current[iosClerkTransportFailure];
    if (callback is void Function(IosAuthFailure)) callback(failure);
  }
}

class _SafeClerkTransportException implements Exception {
  const _SafeClerkTransportException(this.failure);
  final IosAuthFailure failure;
}
