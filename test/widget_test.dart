import 'package:flutter_test/flutter_test.dart';

import 'package:ntfy_app/main.dart';

void main() {
  testWidgets('NtfyApp renders listener controls only',
      (WidgetTester tester) async {
    await tester.pumpWidget(const NtfyApp());

    expect(find.text('ntfy Listener'), findsOneWidget);
    expect(find.text('Server URL'), findsOneWidget);
    expect(find.text('Topic'), findsOneWidget);
    expect(find.text('Subscribe'), findsNWidgets(2));
    expect(find.text('Send'), findsNothing);
  });
}
