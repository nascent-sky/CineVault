@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  final config = File('supabase/config.toml').readAsStringSync();

  for (final kind in ['confirmation', 'recovery']) {
    test('$kind email supports both the browser and native clients', () {
      final section = config
          .split('[auth.email.template.$kind]')
          .last
          .split('[')
          .first;
      final path = RegExp(r'content_path\s*=\s*"([^"]+)"')
          .firstMatch(section)
          ?.group(1);
      expect(path, './supabase/templates/$kind.html');
      final html = File(path!).readAsStringSync();

      // The signed URL already carries the redirect. Appending a token or
      // routing it through another host can consume a single-use action.
      final links = RegExp(r'href="([^"]+)"')
          .allMatches(html)
          .map((match) => match.group(1));
      expect(links, ['{{ .ConfirmationURL }}']);
      expect('{{ .Token }}'.allMatches(html), hasLength(1));
      expect(html, contains('within one hour'));
      expect(config, matches(RegExp(r'\botp_expiry\s*=\s*3600\b')));
    });
  }
}
