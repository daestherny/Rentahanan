import 'package:supabase_flutter/supabase_flutter.dart';

class SupabaseConfig {
  SupabaseConfig._();

  static const url = String.fromEnvironment('SUPABASE_URL');
  static const publishableKey =
      String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
  static const authRedirectUrl =
      'com.example.rentahanan://login-callback/';

  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;

  static Future<void> initializeIfConfigured() async {
    if (url.isEmpty && publishableKey.isEmpty) return;
    await initialize();
  }

  static Future<void> initialize() async {
    if (!isConfigured) {
      throw StateError(
        'Set SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY with --dart-define.',
      );
    }

    await Supabase.initialize(
      url: url,
      publishableKey: publishableKey,
    );
  }

  static SupabaseClient get client => Supabase.instance.client;
}
