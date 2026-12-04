import 'package:flutter/rendering.dart' show SemanticsNode;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perch_shell/src/perch_app.dart';
import 'package:perch_shell/src/perch_bird.dart';
import 'package:perch_shell/src/waiting_screen.dart';

import 'support/lifecycle.dart';

Widget wrap(Widget child, {bool disableAnimations = false}) {
  return Directionality(
    textDirection: TextDirection.ltr,
    child: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: child,
    ),
  );
}

/// The idle animation of the waiting screen, in the Shazam style: the bird on
/// a solid disc, with ripples emitted from behind the disc.
///
/// - `Key('perch-disc')`: a solid circle (a `DecoratedBox`, `BoxShape.circle`,
///   colour #F2F4F8, no border or gradient), 200 x 200, holding the
///   [PerchBird] drawn in ink #1B1F2A, concentric with it. Nothing animated
///   paints above the disc.
/// - `Key('perch-disc-breath')`: wraps the disc (and nothing else: no ripple
///   below it). Its scale breathes 1.0 -> 1.04 -> 1.0 over 2.4 s with
///   `Curves.easeInOut` (1.2 s each way, repeat with reverse), never beyond
///   1.0 .. 1.05.
/// - `Key('perch-ripple-0')` .. `-2`, exactly three: a filled circle
///   (`DecoratedBox`, `BoxShape.circle`, a #F2F4F8-based colour, no border) the
///   size of the disc, concentric and painted behind it. Each wave lives 2.4 s:
///   scale 1.0 -> 2.2 (ease-out), opacity about 0.22 -> 0. Wave i is offset by
///   i x 0.8 s and repeats forever. Opacity is read from an `Opacity`,
///   `FadeTransition` and/or the colour's alpha; scale from a `Transform` or
///   `ScaleTransition`, at or below the key.
/// - The texts (`Perch`, the status, the platform label, the dots) paint above
///   every ripple.
/// - `Key('perch-dots')`: a `Text` next to the status text, which itself stays
///   exactly `Waiting for connection`. The dots text steps `.`, `..`, `...`
///   and around, one step per 500 ms.
/// - The semantics label stays `Perch on <label>: waiting for connection`; the
///   dots are never announced.
/// - Reduced motion (`MediaQuery.disableAnimations`): no ripple widget at all,
///   the disc static at scale 1.0 (the breath key may be absent), the dots
///   text a fixed `…`, and nothing schedules a frame (so `pumpAndSettle`
///   returns at once). It follows the flag when it changes.
/// - Disposing the screen stops every ticker and timer.
const Key discKey = Key('perch-disc');
const Key discBreathKey = Key('perch-disc-breath');
const List<Key> rippleKeys = <Key>[
  Key('perch-ripple-0'),
  Key('perch-ripple-1'),
  Key('perch-ripple-2'),
];
const Key dotsKey = Key('perch-dots');
const String reducedMotionDots = '…';
const Color discColor = Color(0xFFF2F4F8);
const Color birdInk = Color(0xFF1B1F2A);
const double discDiameter = 200;

class Look {
  Look(this.opacity, this.scale);
  final double opacity;
  final double scale;

  bool sameAs(Look other) =>
      (opacity - other.opacity).abs() < 1e-3 &&
      (scale - other.scale).abs() < 1e-3;

  @override
  String toString() => 'Look(opacity: $opacity, scale: $scale)';
}

/// Every widget at or below [key] (the keyed widget included).
List<Widget> subtree(WidgetTester tester, Key key) {
  final widgets = <Widget>[];
  void visit(Element element) {
    widgets.add(element.widget);
    element.visitChildren(visit);
  }

  visit(tester.element(find.byKey(key)));
  return widgets;
}

/// The opacity and scale of everything at or below [key]; a plain 1/1 when
/// the key is absent and [absentIsPlain] is set.
Look lookOf(WidgetTester tester, Key key, {bool absentIsPlain = false}) {
  if (absentIsPlain && find.byKey(key).evaluate().isEmpty) {
    return Look(1, 1);
  }
  var opacity = 1.0;
  var scale = 1.0;
  for (final widget in subtree(tester, key)) {
    if (widget is Opacity) {
      opacity *= widget.opacity;
    } else if (widget is FadeTransition) {
      opacity *= widget.opacity.value;
    } else if (widget is Transform) {
      // ScaleTransition builds a Transform, so this covers both (counting the
      // ScaleTransition as well would count it twice).
      scale *= widget.transform.getMaxScaleOnAxis();
    } else if (widget is DecoratedBox) {
      final decoration = widget.decoration;
      if (decoration is BoxDecoration && decoration.color != null) {
        // ignore: deprecated_member_use
        opacity *= decoration.color!.alpha / 255;
      }
    }
  }
  return Look(opacity, scale);
}

Look rippleNow(WidgetTester tester, int i) => lookOf(tester, rippleKeys[i]);
Look breathNow(WidgetTester tester) =>
    lookOf(tester, discBreathKey, absentIsPlain: true);

bool isRippleKey(Key? key) =>
    key is ValueKey<String> && key.value.startsWith('perch-ripple-');

int rippleCount(WidgetTester tester) =>
    tester.allWidgets.where((w) => isRippleKey(w.key)).length;

int paintIndex(WidgetTester tester, Finder finder) =>
    tester.allWidgets.toList().indexOf(tester.widget(finder));

/// The breath of the disc at 0, 300 ms, 600 ms ... (index 4 is 1.2 s, index 8
/// is 2.4 s, index 16 is 4.8 s), from the first frame.
Future<List<Look>> sampleBreath(WidgetTester tester, {int steps = 16}) async {
  final looks = <Look>[breathNow(tester)];
  for (var i = 0; i < steps; i++) {
    await tester.pump(const Duration(milliseconds: 300));
    looks.add(breathNow(tester));
  }
  return looks;
}

class WaveSample {
  WaveSample(this.ms, this.waves);
  final int ms;
  final List<Look> waves;
}

/// The three waves at 0 ms, then at 50 ms + 100 ms * k (never on the instant
/// a wave restarts).
Future<List<WaveSample>> sampleWaves(WidgetTester tester) async {
  List<Look> now() => <Look>[for (var i = 0; i < 3; i++) rippleNow(tester, i)];
  final samples = <WaveSample>[WaveSample(0, now())];
  await tester.pump(const Duration(milliseconds: 50));
  samples.add(WaveSample(50, now()));
  for (var ms = 150; ms <= 9950; ms += 100) {
    await tester.pump(const Duration(milliseconds: 100));
    samples.add(WaveSample(ms, now()));
  }
  return samples;
}

WaveSample at(List<WaveSample> samples, int ms) =>
    samples.firstWhere((s) => s.ms == ms);

/// Where [look] lies between [low] and [high] (0..1), by scale.
double scaleProgress(Look look, Look low, Look high) =>
    (look.scale - low.scale) / (high.scale - low.scale);

String dotsNow(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(dotsKey)).data!;

/// Builds the screen and runs the first frame, which starts the animations.
Future<void> start(
  WidgetTester tester, {
  bool disableAnimations = false,
}) async {
  await tester.pumpWidget(
    wrap(
      const WaitingScreen(platformLabel: 'Android'),
      disableAnimations: disableAnimations,
    ),
  );
  await tester.pump();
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

  group('S2 idle animation: the disc', () {
    testWidgets('is a solid off-white circle, 200 across', (tester) async {
      await start(tester);

      expect(find.byKey(discKey), findsOneWidget);
      expect(tester.getSize(find.byKey(discKey)),
          const Size(discDiameter, discDiameter));
      final decorations = subtree(tester, discKey)
          .whereType<DecoratedBox>()
          .map((b) => b.decoration)
          .whereType<BoxDecoration>()
          .toList();
      final disc = decorations.where((d) => d.color == discColor).toList();
      expect(disc, isNotEmpty, reason: 'a #F2F4F8 fill');
      expect(disc.first.shape, BoxShape.circle);
      expect(disc.first.border, isNull, reason: 'solid, no outline');
      expect(disc.first.gradient, isNull, reason: 'solid, no gradient');
    });

    testWidgets('holds the bird in dark ink, concentric', (tester) async {
      await start(tester);
      expect(
        find.descendant(
          of: find.byKey(discKey),
          matching: find.byType(PerchBird),
        ),
        findsOneWidget,
      );
      expect(tester.widget<PerchBird>(find.byType(PerchBird)).ink, birdInk);
      expect(
        tester.getCenter(find.byType(PerchBird)),
        tester.getCenter(find.byKey(discKey)),
      );
      final bird = tester.getSize(find.byType(PerchBird));
      expect(bird.width, lessThanOrEqualTo(discDiameter));
      expect(bird.width, greaterThan(0));
    });

    testWidgets('the breath wrapper holds the disc and no ripple', (
      tester,
    ) async {
      await start(tester);
      expect(
        find.descendant(
          of: find.byKey(discBreathKey),
          matching: find.byKey(discKey),
        ),
        findsOneWidget,
      );
      for (final key in rippleKeys) {
        expect(
          find.descendant(
            of: find.byKey(discBreathKey),
            matching: find.byKey(key),
          ),
          findsNothing,
          reason: 'a ripple inside the breath would breathe with the disc',
        );
      }
    });
  });

  group('S2 idle animation: the ripples', () {
    testWidgets('exactly three, each a filled circle the size of the disc', (
      tester,
    ) async {
      await start(tester);
      expect(rippleCount(tester), 3);
      for (final key in rippleKeys) {
        expect(find.byKey(key), findsOneWidget);
        expect(tester.getSize(find.byKey(key)),
            const Size(discDiameter, discDiameter));
        expect(
          tester.getCenter(find.byKey(key)),
          tester.getCenter(find.byKey(discKey)),
        );
        final circles = subtree(tester, key)
            .whereType<DecoratedBox>()
            .map((b) => b.decoration)
            .whereType<BoxDecoration>()
            .toList();
        expect(circles, isNotEmpty);
        for (final d in circles) {
          expect(d.shape, BoxShape.circle);
          expect(d.border, isNull, reason: 'filled, no stroke');
          expect(d.gradient, isNull);
          expect(d.color!.withAlpha(255), discColor,
              reason: 'a #F2F4F8-based fill');
        }
      }
    });

    testWidgets('every ripple paints behind the disc', (tester) async {
      await start(tester);
      final disc = paintIndex(tester, find.byKey(discKey));
      final breath = paintIndex(tester, find.byKey(discBreathKey));
      for (final key in rippleKeys) {
        final ripple = paintIndex(tester, find.byKey(key));
        expect(ripple, lessThan(disc));
        expect(ripple, lessThan(breath));
      }
    });

    testWidgets('a wave starts at 1.0 and about 0.22, and ends at 2.2 and 0', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleWaves(tester);

      final first = s.first.waves[0];
      expect(first.scale, closeTo(1.0, 1e-3));
      expect(first.opacity, inInclusiveRange(0.15, 0.3));

      final last = at(s, 2350).waves[0];
      expect(last.opacity, lessThanOrEqualTo(0.02));
      expect(last.scale, inInclusiveRange(2.1, 2.2 + 1e-3));
    });

    testWidgets('a wave only grows and fades, and never shrinks below 1.0', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleWaves(tester);

      final life = s.where((x) => x.ms <= 2350).toList();
      for (var i = 1; i < life.length; i++) {
        expect(life[i].waves[0].scale,
            greaterThanOrEqualTo(life[i - 1].waves[0].scale - 1e-3),
            reason: 'scale grows (at ${life[i].ms} ms)');
        expect(life[i].waves[0].opacity,
            lessThanOrEqualTo(life[i - 1].waves[0].opacity + 1e-3),
            reason: 'opacity fades (at ${life[i].ms} ms)');
      }
      for (final sample in s) {
        for (final wave in sample.waves) {
          expect(wave.scale, inInclusiveRange(1.0 - 1e-3, 2.2 + 1e-3),
              reason: 'at ${sample.ms} ms');
          expect(wave.opacity, inInclusiveRange(0, 0.3),
              reason: 'at ${sample.ms} ms');
        }
      }
    });

    testWidgets('the growth is ease-out: fast first, slowing down', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleWaves(tester);
      double grown(int ms) => (at(s, ms).waves[0].scale - 1.0) / 1.2;
      // Linear would give 0.10 at 250 ms and 0.52 at 1250 ms; ease-out is
      // well ahead of that.
      expect(grown(250), greaterThanOrEqualTo(0.15));
      expect(grown(1250), inInclusiveRange(0.65, 1.0));
    });

    testWidgets('a wave repeats every 2.4 s, forever', (tester) async {
      await start(tester);
      final s = await sampleWaves(tester);
      for (var i = 0; i < 3; i++) {
        for (final sample in s) {
          if (sample.ms == 0 || sample.ms < 800 * i) continue;
          if (sample.ms + 2400 > 9950) continue;
          final later = at(s, sample.ms + 2400);
          expect(later.waves[i].sameAs(sample.waves[i]), isTrue,
              reason: 'wave $i at ${sample.ms} ms vs +2.4 s: '
                  '${sample.waves[i]} vs ${later.waves[i]}');
        }
      }
    });

    testWidgets('wave i is offset by i x 0.8 s', (tester) async {
      await start(tester);
      final s = await sampleWaves(tester);
      for (final sample in s) {
        if (sample.ms >= 850) {
          expect(
            sample.waves[1].sameAs(at(s, sample.ms - 800).waves[0]),
            isTrue,
            reason: 'wave 1 at ${sample.ms} ms = wave 0 0.8 s earlier',
          );
        }
        if (sample.ms >= 1650) {
          expect(
            sample.waves[2].sameAs(at(s, sample.ms - 1600).waves[0]),
            isTrue,
            reason: 'wave 2 at ${sample.ms} ms = wave 0 1.6 s earlier',
          );
          expect(
            sample.waves[2].sameAs(at(s, sample.ms - 800).waves[1]),
            isTrue,
          );
        }
      }
    });

    testWidgets('after the first 0.8 s there is always a visible wave', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleWaves(tester);
      for (final sample in s.where((x) => x.ms >= 800)) {
        final best =
            sample.waves.map((w) => w.opacity).reduce((a, b) => a > b ? a : b);
        expect(best, greaterThan(0.02), reason: 'at ${sample.ms} ms');
      }
    });
  });

  group('S2 idle animation: the disc breathes', () {
    testWidgets('1.0 at rest, about 1.04 at the peak, never beyond 1.05', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleBreath(tester);

      expect(s[0].scale, closeTo(1.0, 1e-3));
      final peak = s[4].scale;
      expect(peak, inInclusiveRange(1.02, 1.05));
      for (final look in s) {
        expect(look.scale, inInclusiveRange(1.0 - 1e-3, 1.05));
        expect(look.scale, lessThanOrEqualTo(peak + 1e-3));
        expect(look.opacity, 1.0, reason: 'the disc is solid');
      }
    });

    testWidgets('the period is 2.4 s: 0 = 2.4 s = 4.8 s, peak at 1.2 s', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleBreath(tester);
      expect(s[8].sameAs(s[0]), isTrue, reason: '2.4 s: ${s[0]} vs ${s[8]}');
      expect(s[16].sameAs(s[0]), isTrue, reason: '4.8 s: ${s[0]} vs ${s[16]}');
      for (var i = 0; i <= 8; i++) {
        expect(s[8 + i].sameAs(s[i]), isTrue, reason: 'sample $i repeats');
      }
      expect(s[4].sameAs(s[0]), isFalse, reason: 'it breathes');
    });

    testWidgets('in and out are symmetric (0.6 s = 1.8 s, and so on)', (
      tester,
    ) async {
      await start(tester);
      final s = await sampleBreath(tester);
      for (final pair in <List<int>>[
        <int>[1, 7],
        <int>[2, 6],
        <int>[3, 5],
      ]) {
        expect(s[pair[0]].sameAs(s[pair[1]]), isTrue,
            reason: '${s[pair[0]]} vs ${s[pair[1]]}');
      }
    });

    testWidgets('it is eased (easeInOut), not linear', (tester) async {
      await start(tester);
      final low = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final quarter = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final half = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final threeQuarters = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 300));
      final high = breathNow(tester);

      expect(scaleProgress(half, low, high), closeTo(0.5, 0.03));
      expect(scaleProgress(quarter, low, high), inInclusiveRange(0.05, 0.22));
      expect(
        scaleProgress(threeQuarters, low, high),
        inInclusiveRange(0.78, 0.95),
      );
    });

    testWidgets('the disc keeps its layout size', (tester) async {
      await start(tester);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.getSize(find.byKey(discKey)),
            const Size(discDiameter, discDiameter));
      }
    });
  });

  group('S2 idle animation: the text is never covered', () {
    testWidgets('every text paints above every ripple', (tester) async {
      await start(tester);
      final texts = <Finder>[
        find.text('Perch'),
        find.text('Waiting for connection'),
        find.text('Android'),
        find.byKey(dotsKey),
      ];
      for (final key in rippleKeys) {
        final ripple = paintIndex(tester, find.byKey(key));
        for (final text in texts) {
          expect(paintIndex(tester, text), greaterThan(ripple),
              reason: '$text must paint after the ripple $key');
        }
      }
    });

    testWidgets('nothing animated paints above the disc', (tester) async {
      await start(tester);
      final disc = paintIndex(tester, find.byKey(discKey));
      for (final key in rippleKeys) {
        expect(paintIndex(tester, find.byKey(key)), lessThan(disc));
      }
    });
  });

  group('S2 idle animation: the dots', () {
    testWidgets('the status text itself never changes', (tester) async {
      await start(tester);
      for (var i = 0; i < 8; i++) {
        expect(find.text('Waiting for connection'), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 500));
      }
    });

    testWidgets('. then .. then ... then round again, 500 ms apart', (
      tester,
    ) async {
      await start(tester);
      // Sampled in the middle of each 500 ms step.
      await tester.pump(const Duration(milliseconds: 250));
      expect(dotsNow(tester), '.');
      await tester.pump(const Duration(milliseconds: 500));
      expect(dotsNow(tester), '..');
      await tester.pump(const Duration(milliseconds: 500));
      expect(dotsNow(tester), '...');
      await tester.pump(const Duration(milliseconds: 500));
      expect(dotsNow(tester), '.');
      await tester.pump(const Duration(milliseconds: 500));
      expect(dotsNow(tester), '..');
    });

    testWidgets('a step does not change before 500 ms are up', (tester) async {
      await start(tester);
      await tester.pump(const Duration(milliseconds: 200));
      expect(dotsNow(tester), '.');
      await tester.pump(const Duration(milliseconds: 200));
      expect(dotsNow(tester), '.');
      await tester.pump(const Duration(milliseconds: 200));
      expect(dotsNow(tester), '..');
    });

    testWidgets('the layout does not shift as the dots change', (tester) async {
      await start(tester);
      final status = tester.getRect(find.text('Waiting for connection'));
      final slot = tester.getTopLeft(find.byKey(dotsKey));
      final column = tester.getSize(find.byType(Column).first);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.getRect(find.text('Waiting for connection')), status,
            reason: 'the status text must not move (reserve the dots width)');
        expect(tester.getTopLeft(find.byKey(dotsKey)), slot);
        expect(tester.getSize(find.byType(Column).first), column);
      }
    });

    testWidgets('the dots are beside the status text', (tester) async {
      await start(tester);
      final status = tester.getRect(find.text('Waiting for connection'));
      final dots = tester.getRect(find.byKey(dotsKey));
      expect(dots.left, greaterThanOrEqualTo(status.right - 0.5));
      expect(dots.center.dy, closeTo(status.center.dy, status.height));
    });
  });

  group('S2 idle animation: semantics', () {
    testWidgets('the label is the stable text, whatever the animation does', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await start(tester);
        const label = 'Perch on Android: waiting for connection';
        for (var i = 0; i < 6; i++) {
          expect(find.bySemanticsLabel(label), findsOneWidget);
          expect(find.bySemanticsLabel(RegExp(r'\.')), findsNothing,
              reason: 'no dots in the announcement');
          expect(find.bySemanticsLabel(RegExp('\u2026')), findsNothing);
          await tester.pump(const Duration(milliseconds: 500));
        }
      } finally {
        handle.dispose();
      }
    });

    testWidgets('the semantics node is identical after many animation steps', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await start(tester);
        const label = 'Perch on Android: waiting for connection';
        String snapshot() {
          final node = tester.getSemantics(find.bySemanticsLabel(label));
          final data = node.getSemanticsData();
          var count = 0;
          void walk(SemanticsNode n) {
            count++;
            n.visitChildren((SemanticsNode c) {
              walk(c);
              return true;
            });
          }

          // ignore: deprecated_member_use
          walk(tester.binding.pipelineOwner.semanticsOwner!.rootSemanticsNode!);
          return '${node.id}|${data.label}|${data.value}|${data.hint}|'
              '${data.rect}|$count';
        }

        final before = snapshot();
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 500));
          expect(snapshot(), before);
        }
      } finally {
        handle.dispose();
      }
    });
  });

  group('S2 idle animation: reduced motion', () {
    testWidgets('no ripples at all, the disc static at 1.0', (tester) async {
      await start(tester, disableAnimations: true);
      expect(rippleCount(tester), 0);
      for (final key in rippleKeys) {
        expect(find.byKey(key), findsNothing);
      }
      expect(find.byKey(discKey), findsOneWidget);
      expect(find.byType(PerchBird), findsOneWidget);
      expect(tester.widget<PerchBird>(find.byType(PerchBird)).ink, birdInk);

      for (final ms in <int>[0, 1250, 1750, 5000]) {
        await tester.pump(Duration(milliseconds: ms));
        expect(breathNow(tester).scale, 1.0);
        expect(tester.getSize(find.byKey(discKey)),
            const Size(discDiameter, discDiameter));
      }
    });

    testWidgets('the dots are a fixed ellipsis that never cycles', (
      tester,
    ) async {
      await start(tester, disableAnimations: true);
      expect(dotsNow(tester), reducedMotionDots);
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        expect(dotsNow(tester), reducedMotionDots);
      }
      expect(find.text('Waiting for connection'), findsOneWidget);
    });

    testWidgets('nothing keeps running: pumpAndSettle returns', (tester) async {
      await start(tester, disableAnimations: true);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('the semantics label is the same', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await start(tester, disableAnimations: true);
        expect(
          find.bySemanticsLabel('Perch on Android: waiting for connection'),
          findsOneWidget,
        );
      } finally {
        handle.dispose();
      }
    });

    testWidgets('it follows the flag when it changes', (tester) async {
      Future<void> build({required bool reduced}) => tester.pumpWidget(
            wrap(
              const WaitingScreen(platformLabel: 'Android'),
              disableAnimations: reduced,
            ),
          );

      await build(reduced: false);
      await tester.pump();
      expect(rippleCount(tester), 3);
      final rest = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(breathNow(tester).sameAs(rest), isFalse, reason: 'it breathes');

      await build(reduced: true);
      await tester.pump();
      expect(rippleCount(tester), 0);
      expect(find.byKey(discKey), findsOneWidget);
      expect(dotsNow(tester), reducedMotionDots);
      expect(breathNow(tester).scale, 1.0);
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);

      await build(reduced: false);
      await tester.pump();
      expect(rippleCount(tester), 3);
      final again = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 250));
      expect(dotsNow(tester), '.');
      await tester.pump(const Duration(milliseconds: 500));
      expect(dotsNow(tester), '..');
      await tester.pump(const Duration(milliseconds: 450));
      expect(breathNow(tester).sameAs(again), isFalse,
          reason: 'breathes again');
    });

    testWidgets('the system setting reaches the app root', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

      await tester.pumpWidget(const PerchApp(platformLabel: 'Android'));
      await tester.pump();

      expect(rippleCount(tester), 0);
      expect(find.byKey(discKey), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(breathNow(tester).scale, 1.0);
      expect(dotsNow(tester), reducedMotionDots);
      await tester.pumpAndSettle();
    });

    testWidgets('PerchApp with animations on ripples and breathes', (
      tester,
    ) async {
      await tester.pumpWidget(const PerchApp(platformLabel: 'Android'));
      await tester.pump();
      expect(rippleCount(tester), 3);
      final rest = breathNow(tester);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(breathNow(tester).sameAs(rest), isFalse);
      expect(find.byKey(dotsKey), findsOneWidget);
    });
  });

  group('S2 idle animation: no leaks', () {
    testWidgets('removing the screen stops the tickers and the timers', (
      tester,
    ) async {
      await start(tester);
      await tester.pump(const Duration(milliseconds: 700));

      await tester.pumpWidget(const SizedBox());
      expect(find.byKey(discKey), findsNothing);
      expect(rippleCount(tester), 0);
      expect(tester.binding.transientCallbackCount, 0);

      // Nothing may fire into the disposed screen.
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('removing a reduced-motion screen leaves nothing either', (
      tester,
    ) async {
      await start(tester, disableAnimations: true);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('the test ends with no pending timer or ticker', (
      tester,
    ) async {
      // flutter_test fails the test if the screen leaks one when the tree is
      // torn down.
      await start(tester);
      await tester.pump(const Duration(seconds: 3));
    });
  });

  group('S3 repaint isolation: the animation must not repaint the screen', () {
    // The texts the animation must never repaint.
    final texts = <String, Finder>{
      'the Perch label': find.text('Perch'),
      'the status': find.text('Waiting for connection'),
      'the platform label': find.text('Android'),
      'the dots': find.byKey(dotsKey),
    };

    /// Whether [boundary] has something matching [finder] below it.
    bool holds(Element boundary, Finder finder) => find
        .descendant(
          of: find.byElementPredicate((e) => identical(e, boundary)),
          matching: finder,
        )
        .evaluate()
        .isNotEmpty;

    /// The RepaintBoundary widgets above [finder].
    List<Element> boundariesAbove(Finder finder) => find
        .ancestor(of: finder, matching: find.byType(RepaintBoundary))
        .evaluate()
        .toList();

    testWidgets('the bird is cached under the disc breath', (tester) async {
      await start(tester);
      final cached = find.descendant(
        of: find.byKey(discBreathKey),
        matching: find.byType(RepaintBoundary),
      );
      expect(cached, findsWidgets, reason: 'a boundary below the breath');
      expect(
        find.descendant(of: cached, matching: find.byType(PerchBird)),
        findsOneWidget,
        reason: 'the bird must sit inside a RepaintBoundary that is below '
            'perch-disc-breath, so the breath only re-transforms a layer',
      );
    });

    testWidgets('the ripples and the breathing disc share one boundary', (
      tester,
    ) async {
      await start(tester);
      final candidates = boundariesAbove(find.byKey(discBreathKey));
      final hero = candidates.where(
        (b) => rippleKeys.every((k) => holds(b, find.byKey(k))),
      );
      expect(hero, isNotEmpty,
          reason: 'one RepaintBoundary must wrap every perch-ripple-* and '
              'perch-disc-breath');
    });

    testWidgets('the texts are outside the hero boundary', (tester) async {
      await start(tester);
      final hero = boundariesAbove(find.byKey(discBreathKey)).where(
        (b) => rippleKeys.every((k) => holds(b, find.byKey(k))),
      );
      expect(hero, isNotEmpty);
      // At least one hero boundary must leave every text outside, otherwise
      // the animation repaints the text with it.
      final isolated = hero.where(
        (b) => texts.values.every((text) => !holds(b, text)),
      );
      expect(isolated, isNotEmpty,
          reason: 'every boundary around the animation also holds a text');
      for (final entry in texts.entries) {
        expect(entry.value, findsOneWidget, reason: entry.key);
      }
    });

    testWidgets('no text shares a repaint boundary with a ripple', (
      tester,
    ) async {
      await start(tester);
      RenderObject? nearestBoundary(Object? start) {
        Object? node = start;
        while (node is RenderObject) {
          if (node.isRepaintBoundary) return node;
          node = node.parent;
        }
        return null;
      }

      bool isAbove(RenderObject boundary, RenderObject below) {
        Object? node = below;
        while (node is RenderObject) {
          if (identical(node, boundary)) return true;
          node = node.parent;
        }
        return false;
      }

      final ripple = tester.renderObject(find.byKey(rippleKeys[0]));
      final boundary = nearestBoundary(ripple.parent);
      expect(boundary, isNotNull);
      for (final entry in texts.entries) {
        final text = tester.renderObject(entry.value);
        expect(isAbove(boundary!, text), isFalse,
            reason: '${entry.key} is painted inside the animation\'s layer');
      }
      expect(
        isAbove(boundary!, tester.renderObject(find.byKey(discBreathKey))),
        isTrue,
      );
    });

    testWidgets('reduced motion needs no boundary and still renders', (
      tester,
    ) async {
      await start(tester, disableAnimations: true);
      for (final entry in texts.entries) {
        expect(entry.value, findsOneWidget, reason: entry.key);
      }
      expect(find.byKey(discKey), findsOneWidget);
    });
  });

  group('T-714 lifecycle: nothing runs while the app is in the background', () {
    // Contract: `AppLifecycleState.paused` and `detached` stop the dots timer
    // and every animation (ripples and breath), so no timer fires and no frame
    // is scheduled. `inactive` (a transition, split screen) does NOT pause.
    // `resumed` starts them again, one dots step per 500 ms, with no second
    // timer. Reduced motion never starts anything in any state.
    Future<void> lifecycle(WidgetTester tester, AppLifecycleState state) async {
      // The binding keeps its lifecycle state from one test to the next, and a
      // screen built while "paused" gets no first frame: always end resumed.
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }

    /// The dots step (0, 1, 2) of the current text.
    int dotStep(WidgetTester tester) => dotsNow(tester).length - 1;

    /// What moves: the dots and the three ripples and the breath.
    String snapshot(WidgetTester tester) => <Object>[
          dotsNow(tester),
          rippleNow(tester, 0),
          rippleNow(tester, 1),
          rippleNow(tester, 2),
          breathNow(tester),
        ].join('|');

    for (final state in <AppLifecycleState>[
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      testWidgets('$state freezes the dots and the animations', (
        tester,
      ) async {
        await start(tester);
        await tester.pump(const Duration(milliseconds: 700));
        await lifecycle(tester, state);

        final frozen = snapshot(tester);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 500));
          expect(snapshot(tester), frozen, reason: 'still frozen at $i');
        }
        expect(tester.binding.transientCallbackCount, 0,
            reason: 'no ticker is running');
        expect(find.text('Waiting for connection'), findsOneWidget);
      });
    }

    testWidgets('paused leaves no timer behind for the test to find', (
      tester,
    ) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 10));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('inactive does not pause anything', (tester) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.inactive);

      final seen = <String>{};
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        seen.add(snapshot(tester));
      }
      expect(seen.length, greaterThan(3), reason: 'still moving');
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      expect(dotsNow(tester), isNot(reducedMotionDots));
    });

    testWidgets('resumed starts the dots and the animations again', (
      tester,
    ) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 2));
      await lifecycle(tester, AppLifecycleState.resumed);

      final dots = <String>{dotsNow(tester)};
      final ripple = <String>{'${rippleNow(tester, 0)}'};
      final breath = <String>{'${breathNow(tester)}'};
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        dots.add(dotsNow(tester));
        ripple.add('${rippleNow(tester, 0)}');
        breath.add('${breathNow(tester)}');
      }
      expect(dots, <String>{'.', '..', '...'});
      expect(ripple.length, greaterThan(2));
      expect(breath.length, greaterThan(2));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
    });

    testWidgets('after resuming there is one timer: one step per 500 ms', (
      tester,
    ) async {
      await start(tester);
      for (var round = 0; round < 3; round++) {
        await lifecycle(tester, AppLifecycleState.paused);
        await tester.pump(const Duration(seconds: 1));
        await lifecycle(tester, AppLifecycleState.resumed);
      }
      await tester.pump(const Duration(milliseconds: 1));

      var previous = dotStep(tester);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        final now = dotStep(tester);
        expect(now, (previous + 1) % 3,
            reason: 'exactly one step per 500 ms (a second timer would '
                'step twice)');
        previous = now;
      }
    });

    testWidgets('pausing twice or resuming twice changes nothing more', (
      tester,
    ) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.paused);
      await lifecycle(tester, AppLifecycleState.paused);
      await lifecycle(tester, AppLifecycleState.detached);
      final frozen = snapshot(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(snapshot(tester), frozen);

      await lifecycle(tester, AppLifecycleState.resumed);
      await lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 1));
      var previous = dotStep(tester);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 500));
        expect(dotStep(tester), (previous + 1) % 3);
        previous = dotStep(tester);
      }
    });

    testWidgets('reduced motion starts nothing, in any state', (tester) async {
      await start(tester, disableAnimations: true);
      for (final state in <AppLifecycleState>[
        AppLifecycleState.paused,
        AppLifecycleState.resumed,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        await lifecycle(tester, state);
        await tester.pump(const Duration(seconds: 2));
        expect(rippleCount(tester), 0, reason: '$state');
        expect(dotsNow(tester), reducedMotionDots, reason: '$state');
        expect(breathNow(tester).scale, 1.0, reason: '$state');
        expect(tester.binding.transientCallbackCount, 0, reason: '$state');
      }
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('turning reduced motion on while paused stays still', (
      tester,
    ) async {
      Future<void> build({required bool reduced}) => tester.pumpWidget(
            wrap(
              const WaitingScreen(platformLabel: 'Android'),
              disableAnimations: reduced,
            ),
          );

      await build(reduced: false);
      await tester.pump();
      await lifecycle(tester, AppLifecycleState.paused);
      await build(reduced: true);
      await tester.pump();
      await lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 2));

      expect(rippleCount(tester), 0);
      expect(dotsNow(tester), reducedMotionDots);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('turning reduced motion off while paused waits for resume', (
      tester,
    ) async {
      Future<void> build({required bool reduced}) => tester.pumpWidget(
            wrap(
              const WaitingScreen(platformLabel: 'Android'),
              disableAnimations: reduced,
            ),
          );

      await build(reduced: true);
      await tester.pump();
      await lifecycle(tester, AppLifecycleState.paused);
      await build(reduced: false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 2));
      expect(tester.binding.transientCallbackCount, 0,
          reason: 'still in the background: nothing may run');

      await lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      expect(rippleCount(tester), 3);
    });

    testWidgets('removing the screen while paused leaves nothing', (
      tester,
    ) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.paused);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
      expect(tester.binding.hasScheduledFrame, isFalse);

      // The screen no longer listens: a late change must not reach it.
      await lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 2));
      expect(tester.takeException(), isNull);
    });

    testWidgets('removing the screen after resuming leaves nothing', (
      tester,
    ) async {
      await start(tester);
      await lifecycle(tester, AppLifecycleState.paused);
      await lifecycle(tester, AppLifecycleState.resumed);
      await tester.pump(const Duration(milliseconds: 700));
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('the semantics label does not change with the lifecycle', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await start(tester);
        const label = 'Perch on Android: waiting for connection';
        for (final state in <AppLifecycleState>[
          AppLifecycleState.paused,
          AppLifecycleState.resumed,
        ]) {
          await lifecycle(tester, state);
          await tester.pump(const Duration(seconds: 1));
          expect(find.bySemanticsLabel(label), findsOneWidget);
        }
      } finally {
        handle.dispose();
      }
    });

    testWidgets('PerchApp follows the lifecycle too', (tester) async {
      await tester.pumpWidget(const PerchApp(platformLabel: 'Android'));
      await tester.pump();
      // PerchApp hosts a Navigator, so the transitions must be valid ones.
      await pauseApp(tester);
      final frozen = snapshot(tester);
      await tester.pump(const Duration(seconds: 3));
      expect(snapshot(tester), frozen);
      expect(tester.binding.transientCallbackCount, 0);

      await resumeApp(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(snapshot(tester), isNot(frozen));
    });
  });
}
