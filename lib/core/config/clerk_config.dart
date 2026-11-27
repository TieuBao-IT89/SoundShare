import 'package:flutter/foundation.dart';

abstract final class ClerkConfig {
  static const publishableKey = String.fromEnvironment('CLERK_PUBLISHABLE_KEY');

  static const isConfigured = publishableKey != '';

  static bool get usesIosAuthentication =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static const iosDiagnostics = bool.fromEnvironment('IOS_AUTH_DIAGNOSTICS');
}
