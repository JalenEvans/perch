import 'package:flutter_test/flutter_test.dart';
import 'package:native_sample/main.dart';

void main() {
  testWidgets('shows the sample title', (tester) async {
    await tester.pumpWidget(const SampleApp());
    expect(find.text('Sample v1'), findsOneWidget);
  });
}
