import 'package:cinevault/ui/auth_return.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('email returns are consumed before browser session restoration', () {
    for (final fragment in [
      'access_token=example&refresh_token=example&type=signup',
      'type=recovery&access_token=example',
      'error=access_denied&error_code=otp_expired',
      'error_code=otp_expired',
    ]) {
      expect(isAuthReturn(Uri.parse('https://example.org/#$fragment')), isTrue);
    }
  });

  test('ordinary deep links still use the app router', () {
    for (final route in [
      '/',
      '/privacy',
      '/terms',
      '/delete-account',
      '/#/community/film_fan',
      '/#/movie/155',
      '/#/search?q=release&error=example',
      '/?access_token=example',
      '/#type=recovery',
    ]) {
      expect(isAuthReturn(Uri.parse('https://example.org$route')), isFalse);
    }
  });

  testWidgets('expired links show a safe exit without rendering URL data', (
    tester,
  ) async {
    expect(
      handleAuthReturn(Uri.parse('https://example.org/#error=secret-detail')),
      isTrue,
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('invalid or expired'), findsOneWidget);
    expect(find.textContaining('secret-detail'), findsNothing);
    expect(find.text('Return to CineVault'), findsOneWidget);
  });
}
