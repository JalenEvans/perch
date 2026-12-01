import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perch_shell/src/perch_app.dart';
import 'package:perch_shell/src/waiting_screen.dart';

Widget wrap(Widget child) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: MediaQuery(data: const MediaQueryData(), child: child),
  );
}

void main() {
  group('S1 WaitingScreen', () {
    for (final label in <String>['Android', 'iOS']) {
      testWidgets('shows the status and the injected label "$label"', (
        tester,
      ) async {
        await tester.pumpWidget(wrap(WaitingScreen(platformLabel: label)));

        expect(find.text('Waiting for connection'), findsOneWidget);
        expect(find.text(label), findsOneWidget);
      });

      testWidgets('exposes the status via the semantics label for "$label"', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(wrap(WaitingScreen(platformLabel: label)));

          expect(
            find.bySemanticsLabel(RegExp('waiting for connection')),
            findsOneWidget,
          );
          expect(find.bySemanticsLabel(RegExp(label)), findsOneWidget);
          expect(
            find.bySemanticsLabel('Perch on $label: waiting for connection'),
            findsOneWidget,
          );
        } finally {
          handle.dispose();
        }
      });
    }
  });

  group('app root smoke', () {
    testWidgets('PerchApp with a label renders it without errors', (
      tester,
    ) async {
      await tester.pumpWidget(const PerchApp(platformLabel: 'Android'));

      expect(find.text('Waiting for connection'), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('PerchApp without a label builds and shows the status', (
      tester,
    ) async {
      await tester.pumpWidget(const PerchApp());

      expect(find.text('Waiting for connection'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
