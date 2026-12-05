import 'dart:async';

import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perch_shell/src/launcher.dart';
import 'package:perch_shell/src/perch_app.dart';

import 'support/fake_host.dart';
import 'support/lifecycle.dart';

/// The shell's home is a Launcher (`lib/src/launcher.dart`, hosted by
/// `PerchApp`, which gains `LauncherClient? client` and `DateTime Function()?
/// now`; the client defaults to the real one on the channel mocked by
/// support/fake_host.dart). Plain Flutter widgets, no packages.
///
/// What the screen shows (the keys and texts are the contract):
///
/// Header
/// - not paired: the idle visual of the waiting screen (`perch-disc`, the three
///   `perch-ripple-N`, `perch-dots`, the text `Waiting for connection`, the
///   platform label once: waiting_screen_test.dart still pins its animation);
///   reduced motion: no ripples, nothing scheduled;
/// - paired: `Key('launcher-status')` with `Connected to <server name>` and
///   `Key('launcher-server')` containing `<host>:<port>`; the disc stays, the
///   ripples and the `Waiting for connection` text are gone;
/// - `Key('settings-button')` opens the Settings screen.
///
/// Connect (only when not paired; `Key('launcher-connect')` is the section)
/// - fields `Key('launcher-code')`, `Key('launcher-host')`,
///   `Key('launcher-port')` (each key sits at or above an `EditableText`),
///   labelled `Code`, `Host`, `Port`; the code field shows the hint `ABC-234`
///   when empty and formats while typing (`formatCodeInput`);
/// - host and port start from the last server of the state (`server`), else
///   empty and `8787`; a later state never overwrites what the user typed;
/// - `Key('launcher-connect-button')`, labelled `Connect`, a semantics button
///   with an enabled state, enabled only with a complete code (six
///   characters), a non-empty host and a port of 1..65535;
/// - tapping it calls `pair {host (trimmed), port: int, code: normalized}`;
///   while it is pending the button is disabled and `Key('launcher-connecting')`
///   (text `Connecting`) shows; when it answers ok the UI refreshes with
///   `getState`; when not ok `Key('launcher-error')` shows the message below;
///   editing any field clears the error;
/// - errors: `wrong_code` -> `Wrong code`...; `expired` -> `...expired...`;
///   `locked` -> `Too many wrong tries...`; `unreachable` -> `Can't reach
///   <host>:<port>`, `Check that your phone is on the same Wi-Fi`, `Unlock
///   your phone and keep Perch in front`; any other text is shown as it is;
///   `lastError` of the state is shown the same way (null clears it).
///
/// Deep links (`perch://connect?...` or the landing URL, see pairing_test.dart)
/// - the state's `link` (once per distinct value) and every `onLink` event: the
///   fields are filled (the code formatted `K7M-Q3X`) and `pair` is called at
///   once; a link that does not parse calls nothing and shows an error that
///   contains `link`;
///
/// Recent projects
/// - the heading `Recent projects`, one `Key('recent-<id>')` row per entry in
///   the state's order: the name, and the server with the time of last use
///   (`formatLastUsed`); none: `No projects yet`;
/// - tap: `openProject {id}`; a failure shows its message in `launcher-error`;
/// - a recent with `compatible: false` (it needs another generic shell than the
///   installed one) shows the badge `Key('recent-incompatible-<id>')` with the
///   text `Needs a different shell` inside its row (a compatible one has none);
///   tapping it does NOT call `openProject`: the explanation, the recent's
///   `reason` (else a text that contains `flutter run -d perch`), is shown in
///   `launcher-error`; the long-press menu still forgets it;
/// - long press: `Key('recent-menu')` with `Key('recent-forget')` (`Forget
///   project`) and `Key('recent-menu-cancel')`; forgetting calls `forget {id}`
///   and refreshes with `getState`;
/// - when paired: `Key('launcher-disconnect')` (`Disconnect`) calls `disconnect`.
///
/// Settings (`Key('settings-screen')`, title `Settings`)
/// - `settings-server`: the server's name and `host:port`, or `Not connected`;
///   `settings-shell-version`, `settings-engine-rev`: the values of the state;
///   `settings-about`: text with `Perch`; `Key('settings-clear-cache')` asks
///   (`settings-clear-confirm` / `settings-clear-cancel`) and then calls
///   `clearCache` and refreshes with `getState`; `settings-back` and the system
///   back return to the launcher.
///
/// The whole screen is one scroll view whose children are all built (it holds
/// a handful of projects), so every key is findable even below the fold.
///
/// Elsewhere: the state is read with `getState` at start and when the app
/// resumes, and follows the `onState` events; a missing host (no plugin) leaves
/// the idle screen without an exception.
const Key codeKey = Key('launcher-code');
const Key hostKey = Key('launcher-host');
const Key portKey = Key('launcher-port');
const Key connectKey = Key('launcher-connect-button');
const Key connectSectionKey = Key('launcher-connect');
const Key connectingKey = Key('launcher-connecting');
const Key errorKey = Key('launcher-error');
const Key statusKey = Key('launcher-status');
const Key serverKey = Key('launcher-server');
const Key disconnectKey = Key('launcher-disconnect');
const Key settingsButtonKey = Key('settings-button');
const Key settingsScreenKey = Key('settings-screen');

final int nowMs = DateTime.utc(2026, 12, 5, 12).millisecondsSinceEpoch;
DateTime fixedNow() => DateTime.fromMillisecondsSinceEpoch(nowMs, isUtc: true);

const String link = 'perch://connect?host=10.0.0.7&port=9001&code=k7mq3x';
const String shellVersion = '3.50.0-perch-371f77202a73-t65d7b7ea';

late FakeHost host;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

/// Whether [node] has [flag]. `SemanticsNode.hasFlag` is deprecated on newer
/// Flutter versions and its replacement does not exist on older ones.
bool semanticsFlag(SemanticsNode node, SemanticsFlag flag) =>
    // ignore: deprecated_member_use
    node.hasFlag(flag);

/// The system back button: what the platform sends (`popRoute` on the
/// `flutter/navigation` channel), as `WidgetsBinding.handlePopRoute` is
/// protected.
Future<void> systemBack(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'flutter/navigation',
    const JSONMethodCodec().encodeMethodCall(const MethodCall('popRoute')),
    (ByteData? reply) {},
  );
  await tester.pump();
}

/// Starts the app with the fake host. Reduced motion by default, so that
/// `pumpAndSettle` can be used.
Future<void> launch(
  WidgetTester tester, {
  Map<String, Object?>? state,
  bool reduced = true,
  void Function(FakeHost host)? setUpHost,
  bool installHost = true,
}) async {
  host = FakeHost();
  if (state != null) host.state = state;
  setUpHost?.call(host);
  if (installHost) host.install();
  if (reduced) {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  }
  await tester
      .pumpWidget(const PerchApp(platformLabel: 'Android', now: fixedNow));
  await settle(tester);
}

Map<String, Object?> pairedState({List<Object?> recents = const <Object?>[]}) =>
    stateWith(<String, Object?>{
      'paired': true,
      'server': laptop,
      'recents': recents,
    });

Map<String, Object?> unpairedWithServer() =>
    stateWith(<String, Object?>{'server': laptop});

String fieldText(WidgetTester tester, Key key) => tester
    .widget<EditableText>(find.descendant(
      of: find.byKey(key),
      matching: find.byType(EditableText),
      matchRoot: true,
    ))
    .controller
    .text;

Future<void> typeIn(WidgetTester tester, Key key, String text) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.enterText(find.byKey(key), text);
  await tester.pump();
}

Future<void> fill(
  WidgetTester tester, {
  String code = 'k7mq3x',
  String hostText = '192.168.1.50',
  String port = '8787',
}) async {
  await typeIn(tester, hostKey, hostText);
  await typeIn(tester, portKey, port);
  await typeIn(tester, codeKey, code);
}

Future<void> press(WidgetTester tester, Key key) async {
  await tester.ensureVisible(find.byKey(key));
  await tester.pump();
  await tester.tap(find.byKey(key));
  await settle(tester);
}

String errorText(WidgetTester tester) {
  final texts = find.descendant(
    of: find.byKey(errorKey),
    matching: find.byType(Text),
    matchRoot: true,
  );
  return texts.evaluate().map((e) => (e.widget as Text).data ?? '').join(' ');
}

bool get hasError => find.byKey(errorKey).evaluate().isNotEmpty;

Finder inRow(String id, Finder matching) =>
    find.descendant(of: find.byKey(Key('recent-$id')), matching: matching);

int rippleCount(WidgetTester tester) => find
    .byWidgetPredicate((w) =>
        w.key is ValueKey<String> &&
        (w.key! as ValueKey<String>).value.startsWith('perch-ripple-'))
    .evaluate()
    .length;

void main() {
  group('the header, not paired', () {
    testWidgets('shows the idle visual and the waiting text', (tester) async {
      await launch(tester, reduced: false);
      expect(find.text('Waiting for connection'), findsOneWidget);
      expect(find.byKey(const Key('perch-disc')), findsOneWidget);
      expect(rippleCount(tester), 3);
      expect(find.byKey(const Key('perch-dots')), findsOneWidget);
      expect(find.text('Android'), findsOneWidget);
      expect(find.byKey(statusKey), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('with reduced motion there are no ripples and nothing runs',
        (tester) async {
      await launch(tester);
      expect(rippleCount(tester), 0);
      expect(find.byKey(const Key('perch-disc')), findsOneWidget);
      await tester.pumpAndSettle();
    });

    testWidgets('the idle visual breathes and cycles its dots', (tester) async {
      await launch(tester, reduced: false);
      String dots() =>
          tester.widget<Text>(find.byKey(const Key('perch-dots'))).data!;
      final first = dots();
      await tester.pump(const Duration(milliseconds: 500));
      expect(dots(), isNot(first));
    });
  });

  group('the header, paired', () {
    testWidgets('names the server', (tester) async {
      await launch(tester, state: pairedState());
      expect(
        find.descendant(
          of: find.byKey(statusKey),
          matching: find.text('Connected to dev-laptop'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(serverKey),
          matching: find.textContaining('192.168.1.50:8787'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
    });

    testWidgets('the ripples and the waiting text are gone, the disc stays',
        (tester) async {
      await launch(tester, state: pairedState(), reduced: false);
      expect(rippleCount(tester), 0);
      expect(find.text('Waiting for connection'), findsNothing);
      expect(find.byKey(const Key('perch-disc')), findsOneWidget);
    });

    testWidgets('an onState event flips the header live', (tester) async {
      await launch(tester);
      expect(find.byKey(statusKey), findsNothing);
      await host.pushState(pairedState());
      await settle(tester);
      expect(find.byKey(statusKey), findsOneWidget);
      expect(find.text('Waiting for connection'), findsNothing);
      await host.pushState(FakeHost.defaultState());
      await settle(tester);
      expect(find.byKey(statusKey), findsNothing);
      expect(find.text('Waiting for connection'), findsOneWidget);
    });

    testWidgets('Disconnect calls disconnect', (tester) async {
      await launch(tester, state: pairedState());
      expect(find.byKey(disconnectKey), findsOneWidget);
      await press(tester, disconnectKey);
      expect(host.callsOf('disconnect'), hasLength(1));
      expect(host.callsOf('disconnect').single.arguments, isNull);
    });

    testWidgets('Disconnect is only there when paired', (tester) async {
      await launch(tester);
      expect(find.byKey(disconnectKey), findsNothing);
    });
  });

  group('the Connect section', () {
    testWidgets('is there when not paired, with its fields and labels',
        (tester) async {
      await launch(tester);
      expect(find.byKey(connectSectionKey), findsOneWidget);
      for (final key in <Key>[codeKey, hostKey, portKey, connectKey]) {
        expect(find.byKey(key), findsOneWidget);
      }
      for (final label in <String>['Code', 'Host', 'Port']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      expect(
        find.descendant(
            of: find.byKey(connectKey), matching: find.text('Connect')),
        findsOneWidget,
      );
      expect(find.text('ABC-234'), findsOneWidget, reason: 'the hint');
    });

    testWidgets('is gone when paired', (tester) async {
      await launch(tester, state: pairedState());
      expect(find.byKey(connectSectionKey), findsNothing);
      expect(find.byKey(codeKey), findsNothing);
    });

    testWidgets('starts empty, with port 8787', (tester) async {
      await launch(tester);
      expect(fieldText(tester, codeKey), '');
      expect(fieldText(tester, hostKey), '');
      expect(fieldText(tester, portKey), '8787');
    });

    testWidgets('host and port start from the last server', (tester) async {
      await launch(tester, state: unpairedWithServer());
      expect(fieldText(tester, hostKey), '192.168.1.50');
      expect(fieldText(tester, portKey), '8787');
      expect(fieldText(tester, codeKey), '');
    });

    testWidgets('another port of the last server', (tester) async {
      await launch(
        tester,
        state: stateWith(<String, Object?>{
          'server': <String, Object?>{
            'host': 'dev.local',
            'port': 9000,
            'name': 'n'
          },
        }),
      );
      expect(fieldText(tester, hostKey), 'dev.local');
      expect(fieldText(tester, portKey), '9000');
    });

    testWidgets('a later state does not overwrite what the user typed',
        (tester) async {
      await launch(tester);
      await typeIn(tester, hostKey, '10.9.9.9');
      await host.pushState(unpairedWithServer());
      await settle(tester);
      expect(fieldText(tester, hostKey), '10.9.9.9');
    });

    testWidgets('a state that arrives before any typing fills the fields',
        (tester) async {
      await launch(tester);
      await host.pushState(unpairedWithServer());
      await settle(tester);
      expect(fieldText(tester, hostKey), '192.168.1.50');
    });

    group('the code field', () {
      for (final entry in <String, String>{
        'k7mq3x': 'K7M-Q3X',
        'k7m': 'K7M',
        'k7mq': 'K7M-Q',
        'o0l1i': '',
        'k7mq3xzzz': 'K7M-Q3X',
        'K7M-Q3X': 'K7M-Q3X',
      }.entries) {
        testWidgets('"${entry.key}" shows "${entry.value}"', (tester) async {
          await launch(tester);
          await typeIn(tester, codeKey, entry.key);
          expect(fieldText(tester, codeKey), entry.value);
        });
      }
    });

    group('Connect is enabled only when everything is valid', () {
      Future<void> tapAndCount(WidgetTester tester, int expected) async {
        await tester.ensureVisible(find.byKey(connectKey));
        await tester.pump();
        await tester.tap(find.byKey(connectKey), warnIfMissed: false);
        await settle(tester);
        expect(host.callsOf('pair'), hasLength(expected));
      }

      testWidgets('a complete code, host and port', (tester) async {
        await launch(tester);
        await fill(tester);
        await tapAndCount(tester, 1);
      });

      for (final bad in <String, List<String>>{
        'no code': ['', '192.168.1.50', '8787'],
        'a short code': ['k7mq3', '192.168.1.50', '8787'],
        'no host': ['k7mq3x', '', '8787'],
        'a blank host': ['k7mq3x', '   ', '8787'],
        'no port': ['k7mq3x', '192.168.1.50', ''],
        'port 0': ['k7mq3x', '192.168.1.50', '0'],
        'port 65536': ['k7mq3x', '192.168.1.50', '65536'],
        'a port that is not a number': ['k7mq3x', '192.168.1.50', 'abc'],
        'a negative port': ['k7mq3x', '192.168.1.50', '-1'],
      }.entries) {
        testWidgets('${bad.key}: not enabled', (tester) async {
          await launch(tester);
          await fill(
            tester,
            code: bad.value[0],
            hostText: bad.value[1],
            port: bad.value[2],
          );
          await tapAndCount(tester, 0);
        });
      }

      testWidgets('ports at the edges are fine', (tester) async {
        for (final port in <String>['1', '65535']) {
          await launch(tester);
          await fill(tester, port: port);
          await tapAndCount(tester, 1);
          await tester.pumpWidget(const SizedBox());
        }
      });

      testWidgets('it follows the typing, both ways', (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await launch(tester);
          bool enabled() => semanticsFlag(
              tester.getSemantics(find.byKey(connectKey)),
              SemanticsFlag.isEnabled);
          expect(enabled(), isFalse);
          await fill(tester);
          expect(enabled(), isTrue);
          await typeIn(tester, codeKey, 'k7mq');
          expect(enabled(), isFalse);
          await typeIn(tester, codeKey, 'k7mq3x');
          expect(enabled(), isTrue);
        } finally {
          handle.dispose();
        }
      });

      testWidgets('is a button with an enabled state for accessibility',
          (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await launch(tester);
          final SemanticsNode node =
              tester.getSemantics(find.byKey(connectKey));
          expect(semanticsFlag(node, SemanticsFlag.isButton), isTrue);
          expect(semanticsFlag(node, SemanticsFlag.hasEnabledState), isTrue);
          expect(node.label, contains('Connect'));
        } finally {
          handle.dispose();
        }
      });
    });

    group('pairing', () {
      testWidgets('sends the host, the port as an int and the plain code',
          (tester) async {
        await launch(tester);
        await fill(tester,
            hostText: '  192.168.1.50 ', port: '8787', code: 'k7m-q3x');
        await press(tester, connectKey);
        final call = host.callsOf('pair').single;
        expect(call.arguments, <String, Object?>{
          'host': '192.168.1.50',
          'port': 8787,
          'code': 'K7MQ3X',
        });
        expect((call.arguments as Map)['port'], isA<int>());
      });

      testWidgets('while pending: connecting, disabled, one call only',
          (tester) async {
        late Completer<Object?> gate;
        await launch(tester, setUpHost: (h) {
          gate = Completer<Object?>();
          h.overrides['pair'] = (_) => gate.future;
        });
        await fill(tester);
        await press(tester, connectKey);
        expect(find.byKey(connectingKey), findsOneWidget);
        expect(find.textContaining('Connecting'), findsWidgets);
        await tester.tap(find.byKey(connectKey), warnIfMissed: false);
        await settle(tester);
        expect(host.callsOf('pair'), hasLength(1));
        gate.complete(<String, Object?>{'ok': true});
        await settle(tester);
        expect(find.byKey(connectingKey), findsNothing);
      });

      testWidgets('ok: the UI refreshes and shows the connection',
          (tester) async {
        await launch(tester);
        await fill(tester);
        host.state = pairedState();
        final before = host.callsOf('getState').length;
        await press(tester, connectKey);
        expect(host.callsOf('getState').length, greaterThan(before));
        expect(find.byKey(statusKey), findsOneWidget);
        expect(find.byKey(connectSectionKey), findsNothing);
        expect(hasError, isFalse);
      });

      testWidgets('ok: also follows an onState event instead', (tester) async {
        await launch(tester);
        await fill(tester);
        await press(tester, connectKey);
        await host.pushState(pairedState());
        await settle(tester);
        expect(find.byKey(statusKey), findsOneWidget);
      });

      testWidgets('not ok: the button works again and the fields are kept',
          (tester) async {
        await launch(tester, setUpHost: (h) {
          h.pairResult = <String, Object?>{'ok': false, 'error': 'wrong_code'};
        });
        await fill(tester);
        await press(tester, connectKey);
        expect(hasError, isTrue);
        expect(find.byKey(connectingKey), findsNothing);
        expect(fieldText(tester, codeKey), 'K7M-Q3X');
        expect(fieldText(tester, hostKey), '192.168.1.50');
        expect(fieldText(tester, portKey), '8787');
        await press(tester, connectKey);
        expect(host.callsOf('pair'), hasLength(2));
      });
    });

    group('errors', () {
      Future<void> failWith(WidgetTester tester, String error) async {
        await launch(tester, setUpHost: (h) {
          h.pairResult = <String, Object?>{'ok': false, 'error': error};
        });
        await fill(tester);
        await press(tester, connectKey);
      }

      testWidgets('wrong_code', (tester) async {
        await failWith(tester, 'wrong_code');
        expect(errorText(tester), contains('Wrong code'));
      });

      testWidgets('expired', (tester) async {
        await failWith(tester, 'expired');
        expect(errorText(tester), contains('expired'));
      });

      testWidgets('locked', (tester) async {
        await failWith(tester, 'locked');
        expect(errorText(tester), contains('Too many wrong tries'));
      });

      testWidgets('unreachable names the server and gives the hints',
          (tester) async {
        await failWith(tester, 'unreachable');
        final text = errorText(tester);
        expect(text, contains("Can't reach 192.168.1.50:8787"));
        expect(text, contains('Check that your phone is on the same Wi-Fi'));
        expect(text, contains('Unlock your phone and keep Perch in front'));
      });

      testWidgets('any other message is shown as it is', (tester) async {
        await failWith(tester, 'The server said something odd');
        expect(errorText(tester), contains('The server said something odd'));
      });

      testWidgets('no error at all when nothing went wrong', (tester) async {
        await launch(tester);
        expect(hasError, isFalse);
      });

      testWidgets('editing a field clears the error', (tester) async {
        await failWith(tester, 'wrong_code');
        expect(hasError, isTrue);
        await typeIn(tester, codeKey, 'k7mq3');
        expect(hasError, isFalse);
      });

      testWidgets('the state\'s lastError is shown, and cleared with it',
          (tester) async {
        await launch(
          tester,
          state: stateWith(<String, Object?>{
            'lastError': 'Download failed: connection reset'
          }),
        );
        expect(
            errorText(tester), contains('Download failed: connection reset'));
        await host.pushState(FakeHost.defaultState());
        await settle(tester);
        expect(hasError, isFalse);
      });

      testWidgets('a lastError event while paired is shown too',
          (tester) async {
        await launch(tester, state: pairedState());
        await host.pushState(stateWith(<String, Object?>{
          'paired': true,
          'server': laptop,
          'lastError': 'Out of space',
        }));
        await settle(tester);
        expect(errorText(tester), contains('Out of space'));
      });

      testWidgets('a platform error from the host never crashes',
          (tester) async {
        await launch(tester, setUpHost: (h) {
          h.overrides['pair'] =
              (_) => throw PlatformException(code: 'unreachable', message: 'x');
        });
        await fill(tester);
        await press(tester, connectKey);
        expect(errorText(tester), contains("Can't reach"));
        expect(tester.takeException(), isNull);
      });
    });
  });

  group('deep links', () {
    testWidgets('the state\'s link fills the fields and pairs', (tester) async {
      await launch(tester, state: stateWith(<String, Object?>{'link': link}));
      expect(fieldText(tester, hostKey), '10.0.0.7');
      expect(fieldText(tester, portKey), '9001');
      expect(fieldText(tester, codeKey), 'K7M-Q3X');
      expect(host.callsOf('pair'), hasLength(1));
      expect(host.callsOf('pair').single.arguments, <String, Object?>{
        'host': '10.0.0.7',
        'port': 9001,
        'code': 'K7MQ3X',
      });
    });

    testWidgets('an onLink event does the same', (tester) async {
      await launch(tester);
      await host.pushLink(link);
      await settle(tester);
      expect(fieldText(tester, hostKey), '10.0.0.7');
      expect(fieldText(tester, codeKey), 'K7M-Q3X');
      expect(host.callsOf('pair'), hasLength(1));
      expect((host.callsOf('pair').single.arguments as Map)['port'], 9001);
    });

    testWidgets('the landing URL works too', (tester) async {
      await launch(tester);
      await host.pushLink('http://dev-laptop.local:8787/c/k7mq3x');
      await settle(tester);
      expect(host.callsOf('pair').single.arguments, <String, Object?>{
        'host': 'dev-laptop.local',
        'port': 8787,
        'code': 'K7MQ3X',
      });
    });

    testWidgets('a link that is not a Perch link: no pairing, an error',
        (tester) async {
      await launch(tester);
      for (final bad in <String>[
        'https://example.com/',
        'perch://connect?host=h',
        'garbage',
        'perch://connect?host=h&port=1&code=SHORT',
      ]) {
        await host.pushLink(bad);
        await settle(tester);
        expect(host.callsOf('pair'), isEmpty, reason: bad);
        expect(errorText(tester).toLowerCase(), contains('link'), reason: bad);
      }
    });

    testWidgets('a link of the state is handled once, however often it is read',
        (tester) async {
      await launch(tester, state: stateWith(<String, Object?>{'link': link}));
      expect(host.callsOf('pair'), hasLength(1));
      await host.pushState(stateWith(<String, Object?>{'link': link}));
      await settle(tester);
      await host.pushState(
          stateWith(<String, Object?>{'link': link, 'lastError': null}));
      await settle(tester);
      expect(host.callsOf('pair'), hasLength(1));
    });

    testWidgets('a new link in the state is handled', (tester) async {
      await launch(tester, state: stateWith(<String, Object?>{'link': link}));
      await host.pushState(stateWith(<String, Object?>{
        'link': 'perch://connect?host=10.0.0.8&port=1&code=K7MQ3X',
      }));
      await settle(tester);
      expect(host.callsOf('pair'), hasLength(2));
      expect((host.callsOf('pair').last.arguments as Map)['host'], '10.0.0.8');
    });

    testWidgets('an onLink event is handled every time, even a repeat',
        (tester) async {
      await launch(tester);
      await host.pushLink(link);
      await settle(tester);
      await host.pushLink(link);
      await settle(tester);
      expect(host.callsOf('pair'), hasLength(2));
    });

    testWidgets('a link while paired pairs again', (tester) async {
      await launch(tester, state: pairedState());
      await host.pushLink(link);
      await settle(tester);
      expect(host.callsOf('pair'), hasLength(1));
    });

    testWidgets('a failed link pairing shows the error and keeps the fields',
        (tester) async {
      await launch(tester, setUpHost: (h) {
        h.pairResult = <String, Object?>{'ok': false, 'error': 'expired'};
      });
      await host.pushLink(link);
      await settle(tester);
      expect(errorText(tester), contains('expired'));
      expect(fieldText(tester, codeKey), 'K7M-Q3X');
      expect(fieldText(tester, hostKey), '10.0.0.7');
    });
  });

  group('formatLastUsed', () {
    final now = DateTime.utc(2026, 12, 5, 12);
    int ago(Duration d) => now.subtract(d).millisecondsSinceEpoch;

    test('under a minute is just now', () {
      expect(formatLastUsed(now, ago(Duration.zero)), 'just now');
      expect(formatLastUsed(now, ago(const Duration(seconds: 59))), 'just now');
    });

    test('a time in the future is just now too', () {
      expect(
          formatLastUsed(now, now.millisecondsSinceEpoch + 60000), 'just now');
    });

    test('minutes', () {
      expect(formatLastUsed(now, ago(const Duration(minutes: 1))), '1 min ago');
      expect(formatLastUsed(now, ago(const Duration(minutes: 5, seconds: 40))),
          '5 min ago');
      expect(formatLastUsed(now, ago(const Duration(minutes: 59, seconds: 59))),
          '59 min ago');
    });

    test('hours', () {
      expect(formatLastUsed(now, ago(const Duration(hours: 1))), '1 h ago');
      expect(formatLastUsed(now, ago(const Duration(hours: 23, minutes: 59))),
          '23 h ago');
    });

    test('days', () {
      expect(formatLastUsed(now, ago(const Duration(days: 1))), '1 d ago');
      expect(formatLastUsed(now, ago(const Duration(days: 6, hours: 23))),
          '6 d ago');
    });

    test('a week or more is the date (UTC)', () {
      expect(
        formatLastUsed(
            now, DateTime.utc(2026, 11, 20, 8).millisecondsSinceEpoch),
        '2026-11-20',
      );
      expect(
        formatLastUsed(now, ago(const Duration(days: 7))),
        '2026-11-28',
      );
    });
  });

  group('recent projects', () {
    List<Object?> three() => <Object?>[
          recent('zeta',
              name: 'Zeta app',
              server: 'dev-laptop',
              lastUsed: nowMs - 5 * 60 * 1000),
          recent('alpha',
              name: 'Alpha app',
              server: 'office-pc',
              lastUsed: nowMs - 3 * 3600 * 1000),
          recent('mid',
              name: 'Mid app',
              server: 'dev-laptop',
              lastUsed: nowMs - 2 * 86400 * 1000),
        ];

    testWidgets('lists name, server and when, in the given order',
        (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      expect(find.text('Recent projects'), findsOneWidget);
      for (final id in <String>['zeta', 'alpha', 'mid']) {
        expect(find.byKey(Key('recent-$id')), findsOneWidget);
      }
      expect(inRow('zeta', find.text('Zeta app')), findsOneWidget);
      expect(inRow('zeta', find.textContaining('dev-laptop')), findsOneWidget);
      expect(inRow('zeta', find.textContaining('5 min ago')), findsOneWidget);
      expect(inRow('alpha', find.text('Alpha app')), findsOneWidget);
      expect(inRow('alpha', find.textContaining('office-pc')), findsOneWidget);
      expect(inRow('alpha', find.textContaining('3 h ago')), findsOneWidget);
      expect(inRow('mid', find.textContaining('2 d ago')), findsOneWidget);

      final tops = <String, double>{
        for (final id in <String>['zeta', 'alpha', 'mid'])
          id: tester.getTopLeft(find.byKey(Key('recent-$id'))).dy,
      };
      expect(tops['zeta']!, lessThan(tops['alpha']!));
      expect(tops['alpha']!, lessThan(tops['mid']!));
    });

    testWidgets('none: says so', (tester) async {
      await launch(tester);
      expect(find.text('Recent projects'), findsOneWidget);
      expect(find.textContaining('No projects yet'), findsOneWidget);
    });

    testWidgets('the empty message goes away with a project', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      expect(find.textContaining('No projects yet'), findsNothing);
    });

    testWidgets('are shown when paired too', (tester) async {
      await launch(tester, state: pairedState(recents: three()));
      expect(find.byKey(const Key('recent-zeta')), findsOneWidget);
    });

    testWidgets('a tap opens the project', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      await press(tester, const Key('recent-alpha'));
      expect(host.callsOf('openProject'), hasLength(1));
      expect(host.callsOf('openProject').single.arguments,
          <String, Object?>{'id': 'alpha'});
      expect(host.callsOf('forget'), isEmpty);
    });

    testWidgets('a failure to open shows its message', (tester) async {
      await launch(
        tester,
        state: stateWith(<String, Object?>{'recents': three()}),
        setUpHost: (h) {
          h.overrides['openProject'] = (_) => throw PlatformException(
              code: 'failed', message: 'Could not open the project');
        },
      );
      await press(tester, const Key('recent-alpha'));
      expect(errorText(tester), contains('Could not open the project'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long press offers Forget, which forgets that project',
        (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      await tester.ensureVisible(find.byKey(const Key('recent-alpha')));
      await tester.longPress(find.byKey(const Key('recent-alpha')));
      await settle(tester);
      expect(find.byKey(const Key('recent-menu')), findsOneWidget);
      expect(find.text('Forget project'), findsOneWidget);
      expect(host.callsOf('forget'), isEmpty);

      host.state = stateWith(<String, Object?>{
        'recents': <Object?>[three()[0], three()[2]],
      });
      await tester.tap(find.byKey(const Key('recent-forget')));
      await settle(tester);
      expect(host.callsOf('forget'), hasLength(1));
      expect(host.callsOf('forget').single.arguments,
          <String, Object?>{'id': 'alpha'});
      expect(host.callsOf('openProject'), isEmpty);
      expect(find.byKey(const Key('recent-menu')), findsNothing);
      expect(find.byKey(const Key('recent-alpha')), findsNothing,
          reason: 'refreshed');
      expect(find.byKey(const Key('recent-zeta')), findsOneWidget);
      expect(find.byKey(const Key('recent-mid')), findsOneWidget);
    });

    testWidgets('cancelling the menu forgets nothing', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      await tester.ensureVisible(find.byKey(const Key('recent-zeta')));
      await tester.longPress(find.byKey(const Key('recent-zeta')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('recent-menu-cancel')));
      await settle(tester);
      expect(find.byKey(const Key('recent-menu')), findsNothing);
      expect(host.callsOf('forget'), isEmpty);
      expect(find.byKey(const Key('recent-zeta')), findsOneWidget);
    });

    testWidgets('a long press is not a tap', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': three()}));
      await tester.ensureVisible(find.byKey(const Key('recent-mid')));
      await tester.longPress(find.byKey(const Key('recent-mid')));
      await settle(tester);
      expect(host.callsOf('openProject'), isEmpty);
    });

    testWidgets('a failure to forget shows its message', (tester) async {
      await launch(
        tester,
        state: stateWith(<String, Object?>{'recents': three()}),
        setUpHost: (h) {
          h.overrides['forget'] = (_) => throw PlatformException(
              code: 'failed', message: 'Could not forget it');
        },
      );
      await tester.ensureVisible(find.byKey(const Key('recent-zeta')));
      await tester.longPress(find.byKey(const Key('recent-zeta')));
      await settle(tester);
      await tester.tap(find.byKey(const Key('recent-forget')));
      await settle(tester);
      expect(errorText(tester), contains('Could not forget it'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the list follows onState events', (tester) async {
      await launch(tester);
      expect(find.byKey(const Key('recent-zeta')), findsNothing);
      await host.pushState(stateWith(<String, Object?>{'recents': three()}));
      await settle(tester);
      expect(find.byKey(const Key('recent-zeta')), findsOneWidget);
      await host
          .pushState(stateWith(<String, Object?>{'recents': <Object?>[]}));
      await settle(tester);
      expect(find.byKey(const Key('recent-zeta')), findsNothing);
      expect(find.textContaining('No projects yet'), findsOneWidget);
    });

    testWidgets('a row is a button for accessibility', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await launch(tester,
            state: stateWith(<String, Object?>{'recents': three()}));
        final node = tester.getSemantics(find.byKey(const Key('recent-zeta')));
        expect(semanticsFlag(node, SemanticsFlag.isButton), isTrue);
        expect(node.label, contains('Zeta app'));
      } finally {
        handle.dispose();
      }
    });
  });

  group('a project that needs another shell', () {
    const reason = 'This project needs a different Perch shell: its native '
        'plugins differ. Run `flutter run -d perch` once from that project.';
    const badgeKey = Key('recent-incompatible-old');
    const badgeText = 'Needs a different shell';

    List<Object?> mixed({String? why = reason}) => <Object?>[
          recent('old',
              name: 'Old app',
              compatible: false,
              reason: why,
              lastUsed: nowMs - 60 * 1000),
          recent('fine', name: 'Fine app', lastUsed: nowMs - 120 * 1000),
        ];

    testWidgets('only that row has the badge', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed()}));
      expect(find.byKey(badgeKey), findsOneWidget);
      expect(inRow('old', find.text(badgeText)), findsOneWidget);
      expect(find.byKey(const Key('recent-incompatible-fine')), findsNothing);
      expect(inRow('fine', find.text(badgeText)), findsNothing);
      expect(find.text(badgeText), findsOneWidget);
      expect(inRow('old', find.text('Old app')), findsOneWidget);
    });

    testWidgets('a tap shows the reason and opens nothing', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed()}));
      expect(hasError, isFalse);
      await press(tester, const Key('recent-old'));
      expect(host.callsOf('openProject'), isEmpty);
      expect(hasError, isTrue);
      expect(errorText(tester), contains(reason));
      expect(tester.takeException(), isNull);
    });

    testWidgets('without a reason the text says to run flutter run',
        (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed(why: null)}));
      await press(tester, const Key('recent-old'));
      expect(host.callsOf('openProject'), isEmpty);
      expect(errorText(tester), contains('flutter run -d perch'));
    });

    testWidgets('a compatible neighbour still opens', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed()}));
      await press(tester, const Key('recent-fine'));
      expect(host.callsOf('openProject').single.arguments,
          <String, Object?>{'id': 'fine'});
      expect(hasError, isFalse);
    });

    testWidgets('the badge goes when the host says it is compatible now',
        (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed()}));
      expect(find.byKey(badgeKey), findsOneWidget);
      await host.pushState(stateWith(<String, Object?>{
        'recents': <Object?>[recent('old', name: 'Old app')],
      }));
      await settle(tester);
      expect(find.byKey(badgeKey), findsNothing);
      await press(tester, const Key('recent-old'));
      expect(host.callsOf('openProject'), hasLength(1));
    });

    testWidgets('the long-press menu still forgets it', (tester) async {
      await launch(tester,
          state: stateWith(<String, Object?>{'recents': mixed()}));
      await tester.ensureVisible(find.byKey(const Key('recent-old')));
      await tester.longPress(find.byKey(const Key('recent-old')));
      await settle(tester);
      expect(find.byKey(const Key('recent-menu')), findsOneWidget);
      host.state = stateWith(<String, Object?>{
        'recents': <Object?>[mixed()[1]],
      });
      await tester.tap(find.byKey(const Key('recent-forget')));
      await settle(tester);
      expect(host.callsOf('forget').single.arguments,
          <String, Object?>{'id': 'old'});
      expect(host.callsOf('openProject'), isEmpty);
    });

    testWidgets('the row says so for accessibility, still a button',
        (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await launch(tester,
            state: stateWith(<String, Object?>{'recents': mixed()}));
        final node = tester.getSemantics(find.byKey(const Key('recent-old')));
        expect(semanticsFlag(node, SemanticsFlag.isButton), isTrue);
        expect(node.label, contains('Old app'));
        expect(node.label, contains(badgeText));
        final fine = tester.getSemantics(find.byKey(const Key('recent-fine')));
        expect(fine.label, isNot(contains(badgeText)));
      } finally {
        handle.dispose();
      }
    });
  });

  group('settings', () {
    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(find.byKey(settingsButtonKey));
      await tester.pumpAndSettle();
    }

    testWidgets('opens from the header and goes back', (tester) async {
      await launch(tester);
      expect(find.byKey(settingsScreenKey), findsNothing);
      await openSettings(tester);
      expect(find.byKey(settingsScreenKey), findsOneWidget);
      expect(find.text('Settings'), findsOneWidget);
      await tester.tap(find.byKey(const Key('settings-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(settingsScreenKey), findsNothing);
      expect(find.byKey(connectSectionKey), findsOneWidget);
    });

    testWidgets('the system back goes back too', (tester) async {
      await launch(tester);
      await openSettings(tester);
      await systemBack(tester);
      await tester.pumpAndSettle();
      expect(find.byKey(settingsScreenKey), findsNothing);
    });

    testWidgets('not connected', (tester) async {
      await launch(tester);
      await openSettings(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-server')),
          matching: find.textContaining('Not connected'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
    });

    testWidgets('connected: the server name and address', (tester) async {
      await launch(tester, state: pairedState());
      await openSettings(tester);
      final server = find.byKey(const Key('settings-server'));
      expect(
        find.descendant(
            of: server,
            matching: find.textContaining('dev-laptop'),
            matchRoot: true),
        findsOneWidget,
      );
      expect(
        find.descendant(
            of: server,
            matching: find.textContaining('192.168.1.50:8787'),
            matchRoot: true),
        findsOneWidget,
      );
    });

    testWidgets('the last server is shown when not paired', (tester) async {
      await launch(tester, state: unpairedWithServer());
      await openSettings(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-server')),
          matching: find.textContaining('192.168.1.50:8787'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
    });

    testWidgets('the shell version and the engine revision', (tester) async {
      await launch(tester);
      await openSettings(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-shell-version')),
          matching: find.textContaining(shellVersion),
          matchRoot: true,
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-engine-rev')),
          matching: find.textContaining('371f77202a73'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
    });

    testWidgets('about', (tester) async {
      await launch(tester);
      await openSettings(tester);
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-about')),
          matching: find.textContaining('Perch'),
          matchRoot: true,
        ),
        findsWidgets,
      );
    });

    testWidgets('clearing the cache asks first, then does it', (tester) async {
      await launch(tester);
      await openSettings(tester);
      await tester.ensureVisible(find.byKey(const Key('settings-clear-cache')));
      await tester.tap(find.byKey(const Key('settings-clear-cache')));
      await tester.pumpAndSettle();
      expect(host.callsOf('clearCache'), isEmpty);
      expect(find.byKey(const Key('settings-clear-confirm')), findsOneWidget);

      final before = host.callsOf('getState').length;
      await tester.tap(find.byKey(const Key('settings-clear-confirm')));
      await tester.pumpAndSettle();
      expect(host.callsOf('clearCache'), hasLength(1));
      expect(host.callsOf('clearCache').single.arguments, isNull);
      expect(host.callsOf('getState').length, greaterThan(before));
      expect(find.byKey(const Key('settings-clear-confirm')), findsNothing);
    });

    testWidgets('cancelling clears nothing', (tester) async {
      await launch(tester);
      await openSettings(tester);
      await tester.ensureVisible(find.byKey(const Key('settings-clear-cache')));
      await tester.tap(find.byKey(const Key('settings-clear-cache')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-clear-cancel')));
      await tester.pumpAndSettle();
      expect(host.callsOf('clearCache'), isEmpty);
      expect(find.byKey(const Key('settings-clear-confirm')), findsNothing);
    });

    testWidgets('settings follows the state while open', (tester) async {
      await launch(tester);
      await openSettings(tester);
      await host.pushState(pairedState());
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('settings-server')),
          matching: find.textContaining('dev-laptop'),
          matchRoot: true,
        ),
        findsOneWidget,
      );
    });
  });

  group('the state', () {
    testWidgets('is read at the start', (tester) async {
      await launch(tester);
      expect(host.names.first, 'getState');
      expect(host.callsOf('getState'), hasLength(1));
    });

    testWidgets('is read again when the app resumes', (tester) async {
      await launch(tester);
      final before = host.callsOf('getState').length;
      await pauseApp(tester);
      expect(host.callsOf('getState').length, before,
          reason: 'not while paused');
      await resumeApp(tester);
      expect(host.callsOf('getState').length, before + 1);
    });

    testWidgets('a resume brings in what happened meanwhile', (tester) async {
      await launch(tester);
      host.state = pairedState();
      await pauseApp(tester);
      await resumeApp(tester);
      expect(find.byKey(statusKey), findsOneWidget);
    });

    testWidgets('no host at all leaves the idle screen, without errors',
        (tester) async {
      await launch(tester, installHost: false);
      expect(find.text('Waiting for connection'), findsOneWidget);
      expect(find.byKey(connectSectionKey), findsOneWidget);
      expect(find.textContaining('No projects yet'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a getState that fails leaves the idle screen', (tester) async {
      await launch(tester, setUpHost: (h) {
        h.overrides['getState'] =
            (_) => throw PlatformException(code: 'boom', message: 'x');
      });
      expect(find.text('Waiting for connection'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('events after the app is gone are harmless', (tester) async {
      await launch(tester);
      await tester.pumpWidget(const SizedBox());
      await host.pushState(pairedState());
      await host.pushLink(link);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(host.callsOf('pair'), isEmpty);
    });
  });

  group('small screens', () {
    testWidgets(
        'no overflow at 320 x 480 with many projects, Connect reachable',
        (tester) async {
      tester.view.physicalSize = const Size(320, 480);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await launch(
        tester,
        state: stateWith(<String, Object?>{
          'recents': <Object?>[
            for (var i = 0; i < 8; i++)
              recent('p$i',
                  name: 'Project number $i with a long name', lastUsed: nowMs),
          ],
        }),
      );
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byKey(connectKey));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await fill(tester);
      await press(tester, connectKey);
      expect(host.callsOf('pair'), hasLength(1));
      await tester.ensureVisible(find.byKey(const Key('recent-p7')));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('the keyboard shrinking the screen overflows nothing',
        (tester) async {
      await launch(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pump();
      await typeIn(tester, codeKey, 'k7');
      expect(tester.takeException(), isNull);
    });
  });
}
