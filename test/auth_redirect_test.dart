import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:rentahanan/supabase_config.dart';

void main() {
  test('guest confirmation callback is registered on both mobile platforms', () {
    final callback = Uri.parse(SupabaseConfig.authRedirectUrl);
    final android =
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    final ios = File('ios/Runner/Info.plist').readAsStringSync();
    final localAuth = File('supabase/config.toml').readAsStringSync();

    expect(android, contains('android:scheme="${callback.scheme}"'));
    expect(android, contains('android:host="${callback.host}"'));
    expect(ios, contains('<string>${callback.scheme}</string>'));
    expect(localAuth, contains('"$callback"'));
  });
}
