import 'package:flutter_test/flutter_test.dart';
import 'package:rentahanan/main.dart';

void main() {
  testWidgets('welcome screen offers login and guest browsing', (tester) async {
    await tester.pumpWidget(const RENTahananApp());

    expect(find.text('Welcome!'), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);
    expect(find.text('Browse Rooms as Guest'), findsOneWidget);
  });
}
